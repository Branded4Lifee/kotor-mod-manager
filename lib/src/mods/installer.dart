import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../games.dart';
import '../patcher/patch_runner.dart';
import '../patcher/base_files.dart';
import '../patcher/formats/erf.dart';
import '../patcher/formats/res_type.dart';
import '../shizuku_bridge.dart';
import 'layout.dart';
import 'menu_note.dart';
import 'mod_store.dart';
import 'main_obb_mods.dart';
import 'module_convert.dart';
import 'obb_mods.dart';
import 'sync_plan.dart';

/// What one apply did.
class ApplyResult {
  int copied = 0;
  int removed = 0;
  int restored = 0;
  final problems = <String>[];

  /// What happened to the mod line on the main menu.
  String? menuNote;

  /// One entry for each installer mod that ran.
  final patchRuns = <ModPatchRun>[];

  bool get ok => problems.isEmpty;
}

/// Makes the game's mod folder match the enabled mods.
///
/// Only files listed in the install record are ever deleted, so files the
/// user put there by hand are left alone. A game file the app replaces is
/// saved first and put back when the mod is removed.
class Installer {
  Installer(this.bridge, this.store);

  final ShizukuBridge bridge;
  final ModStore store;

  /// `/storage/emulated/0/Android/data/<package>/files/override` for KOTOR 1.
  static String modFolderPath(KotorGame game, String package) =>
      '${filesDir(storageRoots.first, package)}/${game.modFolder}';

  Future<ApplyResult> apply({
    required KotorGame game,
    required String package,
    required void Function(int done, int total, String message) onProgress,
  }) async {
    final result = ApplyResult();
    final folder = modFolderPath(game, package);
    final installed = await store.installed(game.id);
    final patched = <String, List<PatchedFile>>{};
    if (store.mods.any((m) => m.enabled && m.patcherDir != null)) {
      final base = BaseFiles(bridge, store.root, game, package);
      final runner = PatchRunner(store, game.id, baseModule: base.moduleArchive, baseResource: base.resource);
      if (!await runner.haveBase) {
        result.problems.add('Installer mods need the game\'s base files. Open Base game files in the menu and copy them in first.');
      } else {
        result.patchRuns.addAll(await runner.run(store.mods, onProgress: (m) => onProgress(0, 1, m)));
        for (final r in result.patchRuns) {
          patched[r.mod.id] = r.files;
          if (r.failed) result.problems.add('${r.mod.name}: its installer failed, so it was left out. See its details for the log.');
        }
      }
    }
    final files = filesDir(storageRoots.first, package);
    final parts = ModuleFiles(store, game.id);
    await parts.load();
    // Earlier builds put movies and lip-sync in the files folder, where the
    // game doesn't use them; they go into the patch OBB now.
    for (final key in installed.keys.where(isObbKey).toList()) {
      final path = '$files/$key';
      final st = await bridge.stat(path);
      if (st['exists'] == true && (st['size'] as num).toInt() == installed[key]!.size) await bridge.delete(path);
    }
    // Game areas from earlier builds (as .mod, as a .rim pair, or in an OBB)
    // go in again the current way.
    for (final key in installed.keys.where(isModuleModKey).toList()) {
      if (parts.of(key) != null) continue;
      for (final p in ['$files/$key', for (final k in rimKeysOf(key)) '$files/$k']) {
        if ((await bridge.stat(p))['exists'] == true) await bridge.delete(p);
      }
      installed[key] = installed[key]!.copyWith(sha1: SyncPlan.missing);
    }
    // The main OBB isn't changed any more; put back one an older build changed.
    final mainObb = MainObbMods(bridge, store, game, package);
    if (await mainObb.record() != null) {
      try {
        await mainObb.sync({}, (m) => onProgress(0, 1, m));
      } on FileSystemException catch (e) {
        result.problems.add('Main OBB: ${e.message}');
      }
    }
    Set<String>? gameAreas;
    Future<Set<String>> areas() async => gameAreas ??= await _gameAreas(package);
    final plan = SyncPlan.build(store.mods, installed, patched: patched);
    // A bare name goes to override; `modules/x.mod`, `streammusic/y.wav`
    // and so on go to that folder under the game's files folder.
    String pathOf(String key) => key.contains('/') ? '$files/$key' : '$folder/$key';
    // Music, sound and voice go into the patch OBB in one step at the end;
    // everything else is copied file by file.
    final fileCopies = [for (final w in plan.copies) if (!isObbKey(w.name)) w];
    final fileDeletes = [for (final n in plan.deletes) if (!isObbKey(n)) n];
    final obbWanted = {for (final w in plan.wanted.values) if (isObbKey(w.name)) w.name: w};
    final obb = ObbMods(bridge, store, game, package);
    final obbRecord = await obb.record();
    final obbStep = obbWanted.isNotEmpty || obbRecord != null || installed.keys.any(isObbKey);
    final total = fileDeletes.length + fileCopies.length + (obbStep ? 1 : 0) + 1;
    var done = 0;

    Future<void> step(String message, Future<void> Function() action) async {
      onProgress(done, total, message);
      try {
        await action();
      } on FsException catch (e) {
        result.problems.add('$message: $e');
      } on PlatformException catch (e) {
        result.problems.add('$message: ${e.message ?? e.code}');
      } on FileSystemException catch (e) {
        result.problems.add('$message: ${e.message}');
      }
      done++;
      await store.saveInstalled(game.id, installed);
    }

    final dirs = {
      if (fileCopies.isNotEmpty || fileDeletes.isNotEmpty) folder,
      for (final w in fileCopies)
        if (w.name.contains('/')) pathOf(w.name).substring(0, pathOf(w.name).lastIndexOf('/')),
    };
    for (final d in dirs) {
      if (!await bridge.mkdirs(d)) {
        result.problems.add('Could not create $d');
        return result;
      }
    }

    for (final name in fileDeletes) {
      await step('Removing $name', () async {
        final record = installed[name]!;
        if (isModuleModKey(name)) {
          for (final rel in parts.of(name) ?? const <String>[]) {
            final path = '$files/$rel';
            if ((await bridge.stat(path))['exists'] == true) await bridge.delete(path);
            final backup = File(store.backupPath(game.id, rel));
            if (await backup.exists()) {
              await bridge.copyIn(path, backup.path);
              await backup.delete();
              result.restored++;
            }
          }
          await parts.set(name, null);
          result.removed++;
          installed.remove(name);
          return;
        }
        final path = pathOf(name);
        final stat = await bridge.stat(path);
        if (stat['exists'] == true) {
          if ((stat['size'] as num).toInt() != record.size) {
            installed.remove(name);
            result.problems.add('Left $name in place: it changed after the app installed it');
            return;
          }
          await bridge.delete(path);
          result.removed++;
        }
        if (record.backedUp) {
          final backup = File(store.backupPath(game.id, name));
          if (await backup.exists()) {
            await bridge.copyIn(path, backup.path);
            await backup.delete();
            result.restored++;
          }
        }
        installed.remove(name);
      });
    }

    for (final w in fileCopies) {
      await step('Copying ${w.name}', () async {
        if (isModuleModKey(w.name)) {
          // See module_convert.dart for where each part of an area goes.
          final split = moduleParts(await File(w.source ?? store.filePath(w.mod, w.file)).readAsBytes());
          final base = w.name.substring('modules/'.length, w.name.length - '.mod'.length);
          final isGameArea = (await areas()).contains(base);
          final out = <String, Uint8List>{
            'modules/${base}_s.rim': split.rest,
            if (isGameArea) ...{
              for (final e in split.area.entries)
                if (e.key != 'module.ifo') '${game.modFolder}/${e.key}': e.value,
            } else
              'modules/$base.rim': Rim([
                for (final e in split.area.entries) ArchiveEntry(ResKey.fromFileName(e.key)!, e.value),
              ]).write(),
          };
          await bridge.mkdirs('$files/modules');
          for (final old in parts.of(w.name) ?? const <String>[]) {
            if (!out.containsKey(old) && (await bridge.stat('$files/$old'))['exists'] == true) {
              await bridge.delete('$files/$old');
            }
          }
          final temp = Directory('${store.root}/converted');
          await temp.create(recursive: true);
          var backedUp = installed[w.name]?.backedUp ?? false;
          for (final e in out.entries) {
            final path = '$files/${e.key}';
            final backup = File(store.backupPath(game.id, e.key));
            if (!(parts.of(w.name) ?? const []).contains(e.key) &&
                !await backup.exists() &&
                (await bridge.stat(path))['exists'] == true) {
              await backup.parent.create(recursive: true);
              await bridge.copyOut(path, backup.path);
              backedUp = true;
            }
            final tmp = File('${temp.path}/${e.key.split('/').last}');
            await tmp.writeAsBytes(e.value, flush: true);
            try {
              await bridge.copyIn(path, tmp.path);
            } finally {
              await tmp.delete();
            }
          }
          await parts.set(w.name, out.keys.toList());
          installed[w.name] = InstalledFile(modId: w.mod.id, sha1: w.file.sha1, size: w.file.size, backedUp: backedUp);
          result.copied++;
          return;
        }
        final path = pathOf(w.name);
        var backedUp = installed[w.name]?.backedUp ?? false;
        if (installed[w.name] == null) {
          final stat = await bridge.stat(path);
          if (stat['exists'] == true) {
            final backup = File(store.backupPath(game.id, w.name));
            await backup.parent.create(recursive: true);
            await bridge.copyOut(path, backup.path);
            backedUp = true;
          }
        }
        await bridge.copyIn(path, w.source ?? store.filePath(w.mod, w.file));
        installed[w.name] = InstalledFile(
          modId: w.mod.id,
          sha1: w.file.sha1,
          size: w.file.size,
          backedUp: backedUp,
        );
        result.copied++;
      });
    }

    if (obbStep) {
      await step('Updating the game\'s patch OBB', () async {
        ObbFile file(WantedFile w) => (source: w.source ?? store.filePath(w.mod, w.file), tag: '${w.mod.id}:${w.file.sha1}');
        await obb.sync({for (final w in obbWanted.values) w.name: file(w)}, (m) => onProgress(done, total, m));
        installed.removeWhere((name, _) => isObbKey(name));
        for (final w in obbWanted.values) {
          installed[w.name] = InstalledFile(modId: w.mod.id, sha1: w.file.sha1, size: w.file.size);
        }
        result.copied += plan.copies.where((w) => isObbKey(w.name)).length;
        result.removed += plan.deletes.where(isObbKey).length;
      });
    }

    await step('Updating the mod line on the main menu', () async {
      final note = await MenuNote(bridge, store, game, package)
          .sync(store.mods, {for (final k in plan.wanted.keys) if (!k.contains('/')) k}, folder);
      result.menuNote = note;
      if (note.startsWith('Couldn')) result.problems.add(note);
    });

    onProgress(total, total, 'Done');
    return result;
  }

  /// Names of the game's own areas (`end_m01aa` for modules/end_m01aa.rim),
  /// from the OBBs.
  Future<Set<String>> _gameAreas(String package) async {
    final out = <String>{};
    final dir = obbDir(storageRoots.first, package);
    for (final f in await bridge.list(dir)) {
      if (f.isDir || !f.name.endsWith('.obb')) continue;
      try {
        for (final e in await bridge.zipList('$dir/${f.name}')) {
          final n = e.name.toLowerCase();
          if (n.startsWith('modules/') && n.endsWith('.rim') && !n.endsWith('_s.rim')) {
            out.add(n.substring('modules/'.length, n.length - '.rim'.length));
          }
        }
      } on Exception {
        // An OBB that can't be read adds nothing.
      }
    }
    return out;
  }
}

/// The files (under the game's files folder) each installed game area was
/// written as, so they can be removed and checked.
class ModuleFiles {
  ModuleFiles(this.store, this.gameId);

  final ModStore store;
  final String gameId;
  Map<String, List<String>> _parts = {};

  File get _file => File('${store.root}/installed/$gameId.parts.json');

  Future<void> load() async {
    if (!await _file.exists()) return;
    _parts = {
      for (final e in (jsonDecode(await _file.readAsString()) as Map<String, dynamic>).entries)
        e.key: (e.value as List).cast<String>(),
    };
  }

  List<String>? of(String key) => _parts[key];

  Future<void> set(String key, List<String>? files) async {
    if (files == null) {
      _parts.remove(key);
    } else {
      _parts[key] = files;
    }
    await _file.parent.create(recursive: true);
    await _file.writeAsString(jsonEncode(_parts));
  }
}

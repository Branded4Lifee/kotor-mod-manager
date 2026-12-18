import 'dart:io';

import 'package:flutter/services.dart';

import '../games.dart';
import '../patcher/patch_runner.dart';
import '../patcher/base_files.dart';
import '../shizuku_bridge.dart';
import 'layout.dart';
import 'mod_store.dart';
import 'sync_plan.dart';

/// What one apply did.
class ApplyResult {
  int copied = 0;
  int removed = 0;
  int restored = 0;
  final problems = <String>[];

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
    final plan = SyncPlan.build(store.mods, installed, patched: patched);
    final files = filesDir(storageRoots.first, package);
    // A bare name goes to override; `modules/x.mod`, `streammusic/y.wav`
    // and so on go to that folder under the game's files folder.
    String pathOf(String key) => key.contains('/') ? '$files/${gamePathOf(key)}' : '$folder/$key';
    final total = plan.deletes.length + plan.copies.length;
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
      if (total > 0) folder,
      for (final w in plan.copies)
        if (w.name.contains('/')) pathOf(w.name).substring(0, pathOf(w.name).lastIndexOf('/')),
    };
    for (final d in dirs) {
      if (!await bridge.mkdirs(d)) {
        result.problems.add('Could not create $d');
        return result;
      }
    }

    for (final name in plan.deletes) {
      await step('Removing $name', () async {
        final record = installed[name]!;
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

    for (final w in plan.copies) {
      await step('Copying ${w.name}', () async {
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

    onProgress(total, total, 'Done');
    return result;
  }
}

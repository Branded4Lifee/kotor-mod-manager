import 'dart:io';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'installer.dart';
import 'mod_store.dart';
import 'layout.dart';
import 'main_obb_mods.dart';
import 'module_convert.dart';
import 'obb_mods.dart';
import 'sync_plan.dart';

/// What [GameTools.check] found in the game's mod folder.
class CheckResult {
  int ok = 0;

  /// Files the app installed that are gone, e.g. after a game update.
  /// They are marked so the next apply copies them again.
  final missing = <String>[];

  /// Files the app installed that someone changed since. Left alone.
  final changed = <String>[];

  /// Files in the folder that the app didn't put there.
  int other = 0;
}

/// A copy of the game's saves folder in app storage.
class SaveBackup {
  const SaveBackup(this.dir, this.time, this.files, this.bytes);

  final Directory dir;
  final DateTime time;
  final int files;
  final int bytes;
}

/// Checks, save backups and restores. All game access goes through Shizuku.
class GameTools {
  GameTools(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  String get _savesPath => '${filesDir(storageRoots.first, package)}/saves';

  /// Compares the install record with what's really in the mod folder.
  Future<CheckResult> check() async {
    final result = CheckResult();
    final folder = Installer.modFolderPath(game, package);
    final installed = await store.installed(game.id);
    final stat = await bridge.stat(folder);
    final onDisk = <String, int>{};
    if (stat['exists'] == true) {
      for (final e in await bridge.list(folder)) {
        if (!e.isDir) onDisk[e.name.toLowerCase()] = e.size;
      }
    }
    final files = filesDir(storageRoots.first, package);
    final obbKeys = installed.keys.where((k) => isObbKey(k) && !isMainObbKey(k)).toList();
    final mainKeys = installed.keys.where(isMainObbKey).toList();
    final obbOk = obbKeys.isEmpty || await ObbMods(bridge, store, game, package).holds(obbKeys);
    final mainOk = mainKeys.isEmpty || await MainObbMods(bridge, store, game, package).holds(mainKeys);
    for (final entry in installed.entries.toList()) {
      // Files in modules, movies and the other folders are looked up one by
      // one; override is listed once. Music, sound and voice are in the
      // patch OBB, which is checked as a whole.
      int? size = onDisk[entry.key];
      if (isMainObbKey(entry.key)) {
        size = mainOk ? entry.value.size : null;
      } else if (isObbKey(entry.key)) {
        size = obbOk ? entry.value.size : null;
      } else if (isModuleModKey(entry.key)) {
        // Installed as several files; all must be there.
        final parts = ModuleFiles(store, game.id);
        await parts.load();
        final files = parts.of(entry.key);
        var all = files != null;
        for (final k in files ?? const <String>[]) {
          if ((await bridge.stat('${filesDir(storageRoots.first, package)}/$k'))['exists'] != true) all = false;
        }
        size = all ? entry.value.size : null;
      } else if (entry.key.contains('/')) {
        final st = await bridge.stat('$files/${entry.key}');
        size = st['exists'] == true ? (st['size'] as num).toInt() : null;
      }
      if (size == null) {
        result.missing.add(entry.key);
        installed[entry.key] = entry.value.copyWith(sha1: SyncPlan.missing);
      } else if (size != entry.value.size) {
        result.changed.add(entry.key);
      } else {
        result.ok++;
      }
    }
    result.other = onDisk.keys.where((n) => !installed.containsKey(n) && !n.startsWith('.')).length;
    await store.saveInstalled(game.id, installed);
    return result;
  }

  /// Copies every file under the game's `saves` folder into app storage.
  Future<SaveBackup> backupSaves(void Function(String message) onProgress) async {
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    final dir = Directory('${store.saveBackupsDir(game.id)}/$stamp');
    final files = await _walk(_savesPath);
    if (files.isEmpty) throw const FsException('No saves found');
    var bytes = 0;
    try {
      for (final (rel, size) in files) {
        onProgress('Copying $rel');
        await bridge.copyOut('$_savesPath/$rel', '${dir.path}/$rel');
        bytes += size;
      }
    } catch (_) {
      if (await dir.exists()) await dir.delete(recursive: true);
      rethrow;
    }
    return SaveBackup(dir, DateTime.now(), files.length, bytes);
  }

  Future<List<SaveBackup>> saveBackups() async {
    final root = Directory(store.saveBackupsDir(game.id));
    if (!await root.exists()) return [];
    final out = <SaveBackup>[];
    await for (final d in root.list()) {
      if (d is! Directory) continue;
      var files = 0;
      var bytes = 0;
      await for (final f in d.list(recursive: true)) {
        if (f is File) {
          files++;
          bytes += await f.length();
        }
      }
      out.add(SaveBackup(d, (await d.stat()).modified, files, bytes));
    }
    out.sort((a, b) => b.dir.path.compareTo(a.dir.path));
    return out;
  }

  /// Copies a backup back into the saves folder. Saves with the same slot
  /// names are replaced; newer slots that aren't in the backup stay.
  Future<int> restoreSaves(SaveBackup backup, void Function(String message) onProgress) async {
    var count = 0;
    await for (final f in backup.dir.list(recursive: true)) {
      if (f is! File) continue;
      final rel = f.path.substring(backup.dir.path.length + 1);
      onProgress('Restoring $rel');
      await bridge.copyIn('$_savesPath/$rel', f.path);
      count++;
    }
    return count;
  }

  /// Lists files under [root] as (relative path, size), depth first.
  Future<List<(String, int)>> _walk(String root, [String prefix = '']) async {
    final out = <(String, int)>[];
    final path = prefix.isEmpty ? root : '$root/$prefix';
    for (final e in await bridge.list(path)) {
      final rel = prefix.isEmpty ? e.name : '$prefix/${e.name}';
      if (e.isDir) {
        out.addAll(await _walk(root, rel));
      } else {
        out.add((rel, e.size));
      }
    }
    return out;
  }
}

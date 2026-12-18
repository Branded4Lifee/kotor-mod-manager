import 'dart:convert';
import 'dart:io';

import 'mod.dart';
import 'profile.dart';
import 'sync_plan.dart';

/// Keeps the mod list, the extracted mods and the install records in the
/// app's own storage:
///
/// ```
/// <app files>/mods.json                   mod list, in load order
/// <app files>/mods/<id>/files/...         extracted archive
/// <app files>/installed/<game>.json       files the app put in the game
/// <app files>/backups/<game>/<name>       game files the app replaced
/// <app files>/profiles.json               saved mod setups
/// <app files>/save-backups/<game>/<stamp>/ copies of the game's saves
/// ```
class ModStore {
  ModStore(this.root);

  final String root;
  final mods = <Mod>[];
  final profiles = <Profile>[];

  File get _index => File('$root/mods.json');

  File get _profiles => File('$root/profiles.json');

  String saveBackupsDir(String gameId) => '$root/save-backups/$gameId';

  String modDir(String id) => '$root/mods/$id';

  String filePath(Mod mod, ModFile file) => '${modDir(mod.id)}/files/${file.path}';

  String backupPath(String gameId, String name) => '$root/backups/$gameId/$name';

  File _installedFile(String gameId) => File('$root/installed/$gameId.json');

  Future<void> load() async {
    mods.clear();
    profiles.clear();
    if (await _index.exists()) {
      final json = jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
      mods.addAll([
        for (final m in (json['mods'] as List).cast<Map<String, dynamic>>()) Mod.fromJson(m),
      ]);
    }
    if (await _profiles.exists()) {
      final json = jsonDecode(await _profiles.readAsString()) as Map<String, dynamic>;
      profiles.addAll([
        for (final p in (json['profiles'] as List).cast<Map<String, dynamic>>()) Profile.fromJson(p),
      ]);
    }
  }

  Future<void> saveProfiles() => _writeJson(_profiles, {
        'version': 1,
        'profiles': [for (final p in profiles) p.toJson()],
      });

  /// Saves the current setup under [name], replacing a profile of that name.
  Future<void> saveProfile(String name) async {
    profiles
      ..removeWhere((p) => p.name == name)
      ..add(Profile.capture(name, mods))
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    await saveProfiles();
  }

  Future<void> useProfile(Profile profile) async {
    profile.applyTo(mods);
    await save();
  }

  Future<void> deleteProfile(Profile profile) async {
    profiles.remove(profile);
    await saveProfiles();
  }

  /// Moves the mod at [oldIndex] so it ends up at [newIndex].
  Future<void> reorder(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex || newIndex < 0 || newIndex >= mods.length) return;
    mods.insert(newIndex, mods.removeAt(oldIndex));
    await save();
  }

  Future<void> save() => _writeJson(_index, {
        'version': 1,
        'mods': [for (final m in mods) m.toJson()],
      });

  Future<void> add(Mod mod) async {
    mods.add(mod);
    await save();
  }

  /// Puts [next] where [old] was in the load order, then deletes the old
  /// mod's extracted files. Used when a newer version is downloaded.
  Future<void> replace(Mod old, Mod next) async {
    final i = mods.indexWhere((m) => m.id == old.id);
    if (i < 0) {
      mods.add(next);
    } else {
      mods[i] = next;
    }
    await save();
    final dir = Directory(modDir(old.id));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// Forgets the mod and deletes its extracted files. Files it put in the
  /// game stay until the next apply removes them.
  Future<void> remove(Mod mod) async {
    mods.removeWhere((m) => m.id == mod.id);
    await save();
    final dir = Directory(modDir(mod.id));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> move(Mod mod, int offset) async {
    final from = mods.indexWhere((m) => m.id == mod.id);
    final to = from + offset;
    if (from < 0 || to < 0 || to >= mods.length) return;
    mods.insert(to, mods.removeAt(from));
    await save();
  }

  Future<Map<String, InstalledFile>> installed(String gameId) async {
    final file = _installedFile(gameId);
    if (!await file.exists()) return {};
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return (json['files'] as Map<String, dynamic>)
        .map((name, v) => MapEntry(name, InstalledFile.fromJson(v as Map<String, dynamic>)));
  }

  Future<void> saveInstalled(String gameId, Map<String, InstalledFile> files) =>
      _writeJson(_installedFile(gameId), {
        'version': 1,
        'files': files.map((name, f) => MapEntry(name, f.toJson())),
      });

  /// Writes to a temporary file first so a crash never leaves half a file.
  Future<void> _writeJson(File file, Object json) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent(' ').convert(json), flush: true);
    await tmp.rename(file.path);
  }
}

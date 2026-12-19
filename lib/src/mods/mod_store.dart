import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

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

  /// Mods removed or replaced in this run, so a merge never brings them back.
  final _removed = <String>{};

  /// The list file's size and time as this store last read or wrote it.
  String? _stamp;

  Future<String?> _diskStamp() async {
    if (!await _index.exists()) return null;
    final st = await _index.stat();
    return '${st.size}:${st.modified.microsecondsSinceEpoch}';
  }

  Future<List<Mod>> _readList() async {
    final json = jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
    return [for (final m in (json['mods'] as List).cast<Map<String, dynamic>>()) Mod.fromJson(m)];
  }

  /// Adds mods another copy of the app saved to the list file since this
  /// store read it. Returns true when any came in.
  Future<bool> _mergeFromDisk() async {
    final disk = await _diskStamp();
    if (disk == null || disk == _stamp) return false;
    var added = false;
    try {
      for (final m in await _readList()) {
        if (mods.any((x) => x.id == m.id) || _removed.contains(m.id)) continue;
        if (!await Directory(modDir(m.id)).exists()) continue;
        mods.add(m);
        added = true;
      }
    } on FormatException {
      return false;
    }
    _stamp = disk;
    return added;
  }

  /// Picks up mods another copy of the app added. Returns true when the
  /// list changed.
  Future<bool> reloadIfChanged() async {
    final added = await _mergeFromDisk();
    if (added) await save();
    return added;
  }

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
      mods.addAll(await _readList());
      _stamp = await _diskStamp();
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

  /// Saves the list, first taking in any mod another copy of the app
  /// added, so one copy never writes over another's new mods.
  Future<void> save() async {
    await _mergeFromDisk();
    await _writeJson(_index, {
      'version': 1,
      'mods': [for (final m in mods) m.toJson()],
    });
    _stamp = await _diskStamp();
  }

  Future<void> add(Mod mod) async {
    final i = mods.indexWhere((m) => m.id == mod.id);
    if (i >= 0) {
      mods[i] = mod;
    } else {
      mods.add(mod);
    }
    await save();
  }

  /// Mods whose files are in app storage but that dropped off the list (an
  /// older build could lose them). They come back switched off. Folders
  /// still being filled by an import are left alone. Returns their names.
  Future<List<String>> recoverOrphans() async {
    final all = Directory('$root/mods');
    if (!await all.exists()) return const [];
    final back = <Mod>[];
    await for (final d in all.list()) {
      if (d is! Directory) continue;
      final id = d.path.substring(d.path.lastIndexOf('/') + 1);
      if (mods.any((m) => m.id == id) || _removed.contains(id)) continue;
      if (await File('${d.path}/.importing').exists()) continue;
      final files = Directory('${d.path}/files');
      if (!await files.exists()) continue;
      final changed = (await files.stat()).modified;
      if (DateTime.now().difference(changed) < const Duration(minutes: 15)) continue;
      final list = await Isolate.run(() => _listFiles(files.path));
      if (list.isEmpty) continue;
      var name = '';
      var source = '';
      final info = File('${d.path}/info.json');
      if (await info.exists()) {
        try {
          final j = jsonDecode(await info.readAsString()) as Map<String, dynamic>;
          name = (j['name'] as String?) ?? '';
          source = (j['source'] as String?) ?? '';
        } on FormatException {
          // Named from its folders below.
        }
      }
      if (name.isEmpty) {
        final tops = {for (final f in list) f.path.split('/').first};
        name = tops.length == 1 && list.any((f) => f.path.contains('/')) ? tops.first : 'Recovered mod';
      }
      back.add(Mod(
        id: id,
        name: name,
        source: source,
        addedAt: changed.millisecondsSinceEpoch,
        files: list,
      ));
    }
    if (back.isEmpty) return const [];
    back.sort((a, b) => a.addedAt.compareTo(b.addedAt));
    mods.addAll(back);
    await save();
    return [for (final m in back) m.name];
  }

  static List<ModFile> _listFiles(String dir) {
    final out = <ModFile>[];
    for (final f in Directory(dir).listSync(recursive: true).whereType<File>()) {
      final rel = f.path.substring(dir.length + 1).replaceAll('\\', '/');
      out.add(ModFile(rel, f.lengthSync(), sha1.convert(f.readAsBytesSync()).toString()));
    }
    out.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    return out;
  }

  /// Puts [next] where [old] was in the load order, then deletes the old
  /// mod's extracted files. Used when a newer version is downloaded.
  Future<void> replace(Mod old, Mod next) async {
    _removed.add(old.id);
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
    _removed.add(mod.id);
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

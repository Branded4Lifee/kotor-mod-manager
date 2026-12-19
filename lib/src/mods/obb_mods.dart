import 'dart:convert';
import 'dart:io';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'audio_fix.dart';
import '../patcher/patch_runner.dart';
import 'mod.dart';
import 'mod_store.dart';
import 'module_convert.dart';
import 'zip_rebuild.dart';

/// What the patch OBB holds now, as the app last wrote it.
class ObbRecord {
  ObbRecord({
    required this.patchName,
    required this.originalSize,
    required this.writtenSize,
    required this.entries,
  });

  factory ObbRecord.fromJson(Map<String, dynamic> j) => ObbRecord(
        patchName: j['patchName'] as String,
        originalSize: (j['originalSize'] as num).toInt(),
        writtenSize: (j['writtenSize'] as num).toInt(),
        entries: (j['entries'] as Map).cast<String, String>(),
      );

  /// File name of the patch OBB, such as patch.53.com.aspyr.swkotor.obb.
  final String patchName;
  final int originalSize;

  /// Size of the patch OBB the app put in place.
  int writtenSize;

  /// Files the app added, by name in the OBB, with the mod and hash they
  /// came from.
  Map<String, String> entries;

  Map<String, dynamic> toJson() => {
        'patchName': patchName,
        'originalSize': originalSize,
        'writtenSize': writtenSize,
        'entries': entries,
      };
}

/// A file for the patch OBB: where it is in app storage, and a tag (mod and
/// hash) that changes when the file does.
typedef ObbFile = ({String source, String tag});

/// Puts mod music, sound, voice and movies into the game's patch OBB, the
/// only place the Android game reads them from. Game areas, lip-sync and
/// dialog.tlk go into the main OBB instead (main_obb_mods.dart); this still
/// handles them if asked.
///
/// The first time, the original patch OBB is copied into the app and kept.
/// Every change after that builds a new patch OBB from the kept original
/// plus the files the enabled mods want, so removing a mod never leaves
/// anything behind. When no mod wants anything in the OBB, the original goes
/// back and the kept copy is deleted.
///
/// If the game replaces its patch OBB (an update), the app notices that the
/// file isn't the one it wrote, takes the new file as the original, and
/// builds again from that.
class ObbMods {
  ObbMods(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  Directory get _dir => Directory('${store.root}/obb_mods/${game.id}');
  File get _recordFile => File('${_dir.path}/record.json');

  Future<ObbRecord?> record() async {
    if (!await _recordFile.exists()) return null;
    return ObbRecord.fromJson(jsonDecode(await _recordFile.readAsString()) as Map<String, dynamic>);
  }

  Future<void> _save(ObbRecord? r) async {
    if (r == null) {
      if (await _recordFile.exists()) await _recordFile.delete();
      return;
    }
    await _dir.create(recursive: true);
    await _recordFile.writeAsString(jsonEncode(r.toJson()));
  }

  Future<String?> _patchName() async {
    final dir = obbDir(storageRoots.first, package);
    for (final f in await bridge.list(dir)) {
      if (!f.isDir && f.name.startsWith('patch.') && f.name.endsWith('.obb')) return f.name;
    }
    return null;
  }

  /// Every file name in the game's main and patch OBBs, by lower-case name,
  /// so mod files go in spelled the way the game spells its own. Empty if
  /// the OBBs can't be read.
  Future<Map<String, String>> _gameNames(String dir) async {
    final out = <String, String>{};
    try {
      for (final f in await bridge.list(dir)) {
        if (f.isDir || !f.name.endsWith('.obb')) continue;
        for (final e in await bridge.zipList('$dir/${f.name}')) {
          out.putIfAbsent(e.name.toLowerCase(), () => e.name);
        }
      }
    } catch (_) {
      // Names then go in as the mod spells them, in lower case.
    }
    return out;
  }

  /// The name in the OBB for install key [key]: .mp3 becomes .wav, because
  /// the game keeps its MP3 audio under .wav names, and the spelling follows
  /// the game's own file, or its folder for a new file.
  ///
  /// KOTOR 1 keeps voice lines in streamwaves, in one folder per area and
  /// conversation (`streamwaves/m33ab/acad01/nm33abacad01011_.wav`), while
  /// many PC voice mods ship them loose or under a KOTOR 2 style
  /// `streamvoice` folder. A voice or sound file whose path doesn't match the
  /// game's goes where the game keeps the file of the same name.
  static String obbNameOf(String key, Map<String, String> gameNames) {
    var name = key.toLowerCase();
    if (name.endsWith('.mp3')) name = '${name.substring(0, name.length - 4)}.wav';
    if (name.startsWith('streamvoice/')) name = 'streamwaves/${name.substring(12)}';
    final same = gameNames[name];
    if (same != null) return same;
    final slash = name.indexOf('/');
    if (slash > 0) {
      final folder = name.substring(0, slash + 1);
      if (folder == 'streamwaves/' || folder == 'streamsounds/') {
        final base = name.substring(name.lastIndexOf('/') + 1);
        for (final e in gameNames.entries) {
          if (e.key.startsWith(folder) && e.key.endsWith('/$base')) return e.value;
        }
      }
      for (final n in gameNames.values) {
        if (n.toLowerCase().startsWith(folder)) return '${n.substring(0, slash + 1)}${name.substring(slash + 1)}';
      }
    }
    return name;
  }

  File get _namesFile => File('${_dir.path}/override_names.json');

  /// Lower-case names of the files in the patch OBB's own override folder
  /// (menu layouts, menu pictures, a few dialogs), from the original patch
  /// OBB. The game uses those over a file of the same name in its override
  /// folder, so a mod's copy has to go into the patch OBB. Saved for
  /// [savedOverrideNames].
  Future<Set<String>> overrideNames() async {
    // The app only ever replaces these files, never adds new names under
    // override/, so the patch OBB in place has the same names as the original.
    final dir = obbDir(storageRoots.first, package);
    final name = await _patchName();
    if (name == null) return {};
    final entries = await bridge.zipList('$dir/$name');
    final out = {
      for (final e in entries)
        if (e.name.toLowerCase().startsWith('override/') && !e.name.endsWith('/'))
          e.name.substring(9).toLowerCase(),
    };
    await _dir.create(recursive: true);
    await _namesFile.writeAsString(jsonEncode(out.toList()));
    return out;
  }

  /// What [overrideNames] found last time, for the mod list.
  static Future<Set<String>> savedOverrideNames(ModStore store, String gameId) async {
    final f = File('${store.root}/obb_mods/$gameId/override_names.json');
    if (!await f.exists()) return {};
    try {
      return (jsonDecode(await f.readAsString()) as List).cast<String>().toSet();
    } on FormatException {
      return {};
    }
  }

  /// Sends each enabled mod's override file whose name is in [names] to the
  /// patch OBB's override folder (install key `override/<name>`) in place
  /// of the game's override folder.
  static void routeOverride(ModStore store, List<Mod> mods, Map<String, List<PatchedFile>> patched,
      Map<String, Set<String>> dropped, Set<String> names) {
    if (names.isEmpty) return;
    for (final mod in mods) {
      if (!mod.enabled || !mod.installable) continue;
      final skip = dropped[mod.id] ?? <String>{};
      final have = <String, PatchedFile>{
        for (final e in mod.installFiles.entries)
          if (!e.key.contains('/') && !skip.contains(e.key))
            e.key: PatchedFile(e.key, store.filePath(mod, e.value), e.value.size, e.value.sha1),
        for (final p in patched[mod.id] ?? const <PatchedFile>[])
          if (!p.name.contains('/') && !skip.contains(p.name)) p.name: p,
      };
      final moved = [for (final e in have.entries) if (names.contains(e.key)) e.value];
      if (moved.isEmpty) continue;
      dropped[mod.id] = {...skip, for (final p in moved) p.name};
      patched[mod.id] = [
        ...?patched[mod.id],
        for (final p in moved) PatchedFile('override/${p.name}', p.path, p.size, p.sha1),
      ];
    }
  }

  /// True when the patch OBB is still the one the app wrote, holding
  /// [names].
  Future<bool> holds(Iterable<String> names) async {
    final r = await record();
    if (r == null) return names.isEmpty;
    final name = await _patchName();
    if (name != r.patchName) return false;
    final st = await bridge.stat('${obbDir(storageRoots.first, package)}/$name');
    return st['size'] == r.writtenSize && names.every(r.entries.containsKey);
  }

  /// Makes the patch OBB hold exactly [wanted] (name in the OBB to file),
  /// on top of the original.
  Future<void> sync(Map<String, ObbFile> wanted, void Function(String) progress) async {
    if (await File('${store.root}/obb_test/${game.id}/record.json').exists()) {
      throw const FileSystemException(
          'The OBB test is still in. Open Game folder test and tap Put the original OBB back first.');
    }
    final dir = obbDir(storageRoots.first, package);
    final name = await _patchName();
    if (name == null) throw const FileSystemException('Couldn\'t find the game\'s patch OBB');
    final patch = '$dir/$name';
    var r = await record();
    final size = ((await bridge.stat(patch))['size'] as num).toInt();

    if (r != null && (r.patchName != name || size != r.writtenSize)) {
      // The game put a new patch OBB in place. That one is the original now.
      progress('The game\'s patch OBB changed, probably in an update; starting again from the new one');
      final old = File('${_dir.path}/${r.patchName}');
      if (await old.exists()) await old.delete();
      r = null;
      await _save(null);
    }

    if (wanted.isEmpty) {
      if (r == null) return;
      await _putBack(r, patch, progress);
      return;
    }
    final tags = {for (final e in wanted.entries) e.key: e.value.tag};
    if (r != null && _same(r.entries, tags)) return;

    await _dir.create(recursive: true);
    final kept = File('${_dir.path}/$name');
    if (r == null) {
      progress('Keeping a copy of the original patch OBB (${(size / 1048576).round()} MB)');
      await bridge.copyOut(patch, kept.path);
      if (await kept.length() != size) {
        await kept.delete();
        throw const FileSystemException('The copy of the patch OBB came out the wrong size, so nothing was changed');
      }
      r = ObbRecord(patchName: name, originalSize: size, writtenSize: size, entries: {});
      await _save(r);
    } else if (!await kept.exists() || await kept.length() != r.originalSize) {
      throw const FileSystemException('The kept copy of the original patch OBB is missing, so the OBB wasn\'t changed');
    }

    final work = File('${_dir.path}/work.obb');
    try {
      progress('Getting ${wanted.length} mod files ready for the game');
      final names = await _gameNames(dir);
      final cache = Directory('${_dir.path}/audio');
      final files = <String, Object>{};
      final used = <String>{};
      for (final e in wanted.entries) {
        if (isModuleModKey(e.key)) {
          final split = splitModule(await File(e.value.source).readAsBytes());
          final keys = rimKeysOf(e.key);
          files[obbNameOf(keys[0], names)] = split.main;
          files[obbNameOf(keys[1], names)] = split.s;
          continue;
        }
        final name = obbNameOf(e.key, names);
        if (!name.toLowerCase().startsWith('stream')) {
          files[name] = File(e.value.source);
          continue;
        }
        final ready = await AudioFix.prepare(File(e.value.source), cache, e.value.tag.replaceAll(':', '_'));
        used.add(ready.path);
        files[name] = ready;
      }
      progress('Building the patch OBB with ${files.length} mod files');
      await ZipRebuilder.rebuild(kept.path, work.path, files);
      if (await cache.exists()) {
        await for (final f in cache.list()) {
          if (f is File && !used.contains(f.path)) await f.delete();
        }
      }
      final workSize = await work.length();
      progress('Putting the new patch OBB in place');
      await bridge.copyIn(patch, work.path);
      final now = ((await bridge.stat(patch))['size'] as num).toInt();
      if (now != workSize) {
        await _putBack(r, patch, progress);
        throw const FileSystemException('The new patch OBB didn\'t go in properly, so the original was put back');
      }
      r
        ..writtenSize = now
        ..entries = tags;
      await _save(r);
    } finally {
      if (await work.exists()) await work.delete();
    }
  }

  Future<void> _putBack(ObbRecord r, String patch, void Function(String) progress) async {
    final kept = File('${_dir.path}/${r.patchName}');
    if (!await kept.exists() || await kept.length() != r.originalSize) {
      throw const FileSystemException('The kept copy of the original patch OBB is missing, so it can\'t go back');
    }
    progress('Putting the original patch OBB back');
    await bridge.copyIn(patch, kept.path);
    final now = ((await bridge.stat(patch))['size'] as num).toInt();
    if (now != r.originalSize) {
      r.writtenSize = now;
      await _save(r);
      throw const FileSystemException('The original patch OBB didn\'t go back properly; the kept copy is still in the app');
    }
    await kept.delete();
    final cache = Directory('${_dir.path}/audio');
    if (await cache.exists()) await cache.delete(recursive: true);
    await _save(null);
  }

  static bool _same(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'mod_store.dart';
import 'module_convert.dart';
import 'obb_mods.dart';
import 'zip_rebuild.dart';

/// Puts mod game areas, lip-sync and dialog.tlk into the game's main OBB.
///
/// The phone showed the game loads an area's main files only from the main
/// OBB, even when the patch OBB holds a copy (Dec 18 area check). The main
/// OBB is well over a gigabyte, so it isn't copied: the app keeps the OBB's
/// original file list (its last few MB), adds the mod files after the
/// original data, and writes a new file list that points the changed names
/// at them. Putting the kept file list back gives the original OBB again,
/// byte for byte.
class MainObbMods {
  MainObbMods(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  Directory get _dir => Directory('${store.root}/main_obb/${game.id}');
  File get _recordFile => File('${_dir.path}/record.json');
  File get _tailFile => File('${_dir.path}/original_list.bin');

  Future<Map<String, dynamic>?> record() async {
    if (!await _recordFile.exists()) return null;
    return jsonDecode(await _recordFile.readAsString()) as Map<String, dynamic>;
  }

  Future<void> _save(Map<String, dynamic>? r) async {
    if (r == null) {
      if (await _recordFile.exists()) await _recordFile.delete();
      if (await _tailFile.exists()) await _tailFile.delete();
      return;
    }
    await _dir.create(recursive: true);
    await _recordFile.writeAsString(jsonEncode(r));
  }

  Future<String?> _mainName() async {
    for (final f in await bridge.list(obbDir(storageRoots.first, package))) {
      if (!f.isDir && f.name.startsWith('main.') && f.name.endsWith('.obb')) return f.name;
    }
    return null;
  }

  Future<int> _size(String path) async => ((await bridge.stat(path))['size'] as num).toInt();

  /// True when the main OBB is still the one the app wrote, holding [keys].
  Future<bool> holds(Iterable<String> keys) async {
    final r = await record();
    if (r == null) return keys.isEmpty;
    final name = await _mainName();
    if (name != r['mainName']) return false;
    final entries = (r['entries'] as Map).cast<String, String>();
    return await _size('${obbDir(storageRoots.first, package)}/$name') == r['writtenSize'] &&
        keys.every(entries.containsKey);
  }

  /// Makes the main OBB hold exactly [wanted] (install key to file) on top
  /// of the original.
  Future<void> sync(Map<String, ObbFile> wanted, void Function(String) progress) async {
    final dir = obbDir(storageRoots.first, package);
    final name = await _mainName();
    if (name == null) throw const FileSystemException('Couldn\'t find the game\'s main OBB');
    final path = '$dir/$name';
    final size = await _size(path);
    var r = await record();
    if (r != null && (r['mainName'] != name || size != r['writtenSize'])) {
      // The game put a new main OBB in place, so the mod files are gone and
      // that file is the original now.
      progress('The game\'s main OBB changed, probably in an update; starting again from the new one');
      await _save(null);
      r = null;
    }
    if (wanted.isEmpty) {
      if (r != null) await _putBack(r, path, progress);
      return;
    }
    final tags = {for (final e in wanted.entries) e.key: e.value.tag};
    if (r != null && _same((r['entries'] as Map).cast<String, String>(), tags)) return;

    await _dir.create(recursive: true);
    if (r == null) {
      progress('Keeping the main OBB\'s original file list');
      final endFile = File('${_dir.path}/end.tmp');
      final endLength = size < 65557 ? size : 65557;
      await bridge.readRange(path, size - endLength, endLength, endFile.path);
      final end = ZipRebuilder.endRecord(await endFile.readAsBytes(), size);
      await endFile.delete();
      await bridge.readRange(path, end.cdOffset, size - end.cdOffset, _tailFile.path);
      if (await _tailFile.length() != size - end.cdOffset) {
        await _tailFile.delete();
        throw const FileSystemException('The main OBB\'s file list came out the wrong size, so nothing was changed');
      }
      r = {'mainName': name, 'originalSize': size, 'cdOffset': end.cdOffset, 'writtenSize': size, 'entries': <String, String>{}};
      await _save(r);
    }
    final cdOffset = r['cdOffset'] as int;
    final originalSize = r['originalSize'] as int;
    if (!await _tailFile.exists() || await _tailFile.length() != originalSize - cdOffset) {
      throw const FileSystemException('The kept file list of the main OBB is missing, so the OBB wasn\'t changed');
    }

    progress('Getting ${wanted.length} mod files ready for the main OBB');
    final names = <String, String>{
      for (final e in await bridge.zipList(path)) e.name.toLowerCase(): e.name,
    };
    final files = <String, Object>{};
    for (final e in wanted.entries) {
      if (isModuleModKey(e.key)) {
        final split = splitModule(await File(e.value.source).readAsBytes());
        final keys = rimKeysOf(e.key);
        files[ObbMods.obbNameOf(keys[0], names)] = split.main;
        files[ObbMods.obbNameOf(keys[1], names)] = split.s;
      } else {
        files[ObbMods.obbNameOf(e.key, names)] = File(e.value.source);
      }
    }
    final work = File('${_dir.path}/work.bin');
    try {
      progress('Adding ${files.length} files to the main OBB');
      final tail = await _tailFile.readAsBytes();
      await ZipRebuilder.appendFiles(Uint8List.fromList(tail), cdOffset, files, work.path);
      final expected = cdOffset + await work.length();
      await bridge.writeAt(path, cdOffset, work.path);
      final now = await _size(path);
      if (now != expected) {
        await _putBack(r, path, progress);
        throw const FileSystemException('The main OBB didn\'t change properly, so its original file list was put back');
      }
      r['writtenSize'] = now;
      r['entries'] = tags;
      await _save(r);
    } finally {
      if (await work.exists()) await work.delete();
    }
  }

  Future<void> _putBack(Map<String, dynamic> r, String path, void Function(String) progress) async {
    final cdOffset = r['cdOffset'] as int;
    final originalSize = r['originalSize'] as int;
    if (!await _tailFile.exists() || await _tailFile.length() != originalSize - cdOffset) {
      throw const FileSystemException('The kept file list of the main OBB is missing, so it can\'t go back');
    }
    progress('Putting the main OBB back the way it was');
    await bridge.writeAt(path, cdOffset, _tailFile.path);
    final now = await _size(path);
    if (now != originalSize) {
      r['writtenSize'] = now;
      await _save(r);
      throw const FileSystemException('The main OBB didn\'t go back properly; its original file list is still in the app');
    }
    await _save(null);
  }

  static bool _same(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

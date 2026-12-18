import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'mod_store.dart';
import 'module_convert.dart';
import 'obb_mods.dart';
import 'zip_rebuild.dart';

/// True for a file in the main OBB that only matters when the game runs in
/// another language: the German, Spanish, French and Italian dialog files
/// and movie subtitles. Their space holds mod files.
bool spareInMainObb(String name) {
  final n = name.toLowerCase();
  return RegExp(r'^dialog(de|es|fr|it)\.tlk$').hasMatch(n) || RegExp(r'\.(de|es|fr|it)sub\.txt$').hasMatch(n);
}

/// Puts mod game areas, lip-sync and dialog.tlk into the game's main OBB.
///
/// The phone showed the game loads an area's main files only from the main
/// OBB (Dec 18 area check), and that it downloads a fresh main OBB when the
/// file's size changes. So the size never changes: mod files go over the
/// space of the files they replace and of the other languages' dialog files
/// and subtitles, and the new file list goes where the old one was. The app
/// keeps every byte it writes over, so uninstall puts the original back
/// exactly.
class MainObbMods {
  MainObbMods(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  Directory get _dir => Directory('${store.root}/main_obb/${game.id}');
  File get _recordFile => File('${_dir.path}/record.json');
  File get _tailFile => File('${_dir.path}/original_list.bin');
  File _saved(int offset) => File('${_dir.path}/saved_$offset.bin');

  Future<Map<String, dynamic>?> record() async {
    if (!await _recordFile.exists()) return null;
    return jsonDecode(await _recordFile.readAsString()) as Map<String, dynamic>;
  }

  Future<void> _save(Map<String, dynamic>? r) async {
    if (r == null) {
      if (await _dir.exists()) await _dir.delete(recursive: true);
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

  static String _hash(List<int> bytes) => sha1.convert(bytes).toString();

  Future<Uint8List> _read(String path, int offset, int length) async {
    final tmp = File('${_dir.path}/read.tmp');
    await _dir.create(recursive: true);
    await bridge.readRange(path, offset, length, tmp.path);
    final bytes = await tmp.readAsBytes();
    await tmp.delete();
    if (bytes.length != length) throw const FileSystemException('Couldn\'t read the main OBB');
    return bytes;
  }

  Future<void> _write(String path, int offset, Uint8List bytes) async {
    final tmp = File('${_dir.path}/write.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      await bridge.writeRange(path, offset, tmp.path);
    } finally {
      await tmp.delete();
    }
  }

  /// Where the main OBB stands: 'mods' when it holds what the app wrote,
  /// 'original' when it's the game's own file, 'other' when neither.
  Future<String> _state(Map<String, dynamic> r, String path) async {
    final cdOffset = r['cdOffset'] as int;
    final size = await _size(path);
    if (size != r['originalSize']) return 'other';
    final now = _hash(await _read(path, cdOffset, size - cdOffset));
    if (now == r['writtenHash']) return 'mods';
    if (now == r['originalHash']) return 'original';
    return 'other';
  }

  /// True when the main OBB still holds what the app wrote, with [keys].
  Future<bool> holds(Iterable<String> keys) async {
    final r = await record();
    if (r == null) return keys.isEmpty;
    final name = await _mainName();
    if (name != r['mainName'] || r['writtenHash'] == null) return false;
    final entries = (r['entries'] as Map).cast<String, String>();
    return keys.every(entries.containsKey) && await _state(r, '${obbDir(storageRoots.first, package)}/$name') == 'mods';
  }

  /// Makes the main OBB hold exactly [wanted] (install key to file) on top
  /// of the original, at the same size.
  Future<void> sync(Map<String, ObbFile> wanted, void Function(String) progress) async {
    final dir = obbDir(storageRoots.first, package);
    final name = await _mainName();
    if (name == null) throw const FileSystemException('Couldn\'t find the game\'s main OBB');
    final path = '$dir/$name';
    var r = await record();
    if (r != null && (r['mainName'] != name || r['writtenHash'] == null)) {
      // From an older build, or another file: the game's file is the original.
      await _save(null);
      r = null;
    }
    if (r != null) {
      final state = await _state(r, path);
      if (state != 'mods') {
        // The game put its own main OBB back (a fresh download or an update).
        progress('The game\'s main OBB was replaced; starting again from the game\'s copy');
        await _save(null);
        r = null;
      }
    }
    final tags = {for (final e in wanted.entries) e.key: e.value.tag};
    if (r != null && _same((r['entries'] as Map).cast<String, String>(), tags)) return;
    if (r != null) {
      await _putBack(r, path, progress);
      r = null;
    }
    if (wanted.isEmpty) return;

    final size = await _size(path);
    progress('Reading the main OBB\'s file list');
    final endLength = size < 65557 ? size : 65557;
    final end = ZipRebuilder.endRecord(await _read(path, size - endLength, endLength), size);
    final tail = await _read(path, end.cdOffset, size - end.cdOffset);

    progress('Getting ${wanted.length} mod files ready for the main OBB');
    final names = {for (final e in ZipRebuilder.listIn(tail, end.cdOffset)) e.name.toLowerCase(): e.name};
    final files = <String, Uint8List>{};
    for (final e in wanted.entries) {
      if (isModuleModKey(e.key)) {
        final split = splitModule(await File(e.value.source).readAsBytes());
        final keys = rimKeysOf(e.key);
        files[ObbMods.obbNameOf(keys[0], names)] = split.main;
        files[ObbMods.obbNameOf(keys[1], names)] = split.s;
      } else {
        files[ObbMods.obbNameOf(e.key, names)] = await File(e.value.source).readAsBytes();
      }
    }
    final plan = ZipRebuilder.sameSizePlan(tail, end.cdOffset, files, spareInMainObb);

    // Keep everything that gets written over, then write the data, then the
    // new file list last, so the game never sees a list pointing at
    // half-written files.
    await _save(null);
    await _dir.create(recursive: true);
    await _tailFile.writeAsBytes(tail, flush: true);
    final saved = <Map<String, int>>[];
    for (final w in plan.writes) {
      progress('Keeping the part of the main OBB the mod files go over');
      await _saved(w.offset).writeAsBytes(await _read(path, w.offset, w.bytes.length), flush: true);
      saved.add({'offset': w.offset, 'length': w.bytes.length});
    }
    r = {
      'mainName': name,
      'originalSize': size,
      'cdOffset': end.cdOffset,
      'originalHash': _hash(tail),
      'writtenHash': _hash(plan.tail),
      'saved': saved,
      'entries': tags,
    };
    await _save(r);
    try {
      for (final w in plan.writes) {
        progress('Writing mod files into the main OBB');
        await _write(path, w.offset, w.bytes);
      }
      progress('Writing the main OBB\'s new file list');
      await _write(path, end.cdOffset, plan.tail);
      if (await _size(path) != size || await _state(r, path) != 'mods') {
        throw const FileSystemException('The main OBB didn\'t change properly');
      }
    } catch (_) {
      await _putBack(r, path, progress);
      rethrow;
    }
  }

  Future<void> _putBack(Map<String, dynamic> r, String path, void Function(String) progress) async {
    progress('Putting the main OBB back the way it was');
    final cdOffset = r['cdOffset'] as int;
    if (!await _tailFile.exists()) {
      throw const FileSystemException('The kept file list of the main OBB is missing, so it can\'t go back');
    }
    // The original list first, so the game never sees a list pointing at
    // half-restored files.
    await _write(path, cdOffset, await _tailFile.readAsBytes());
    for (final s in (r['saved'] as List).cast<Map<String, dynamic>>()) {
      final f = _saved(s['offset'] as int);
      if (!await f.exists() || await f.length() != s['length']) {
        throw const FileSystemException('A kept part of the main OBB is missing, so it can\'t go back fully');
      }
      await _write(path, s['offset'] as int, await f.readAsBytes());
    }
    if (await _state(r, path) != 'original') {
      throw const FileSystemException('The main OBB didn\'t go back properly; the kept parts are still in the app');
    }
    await _save(null);
  }

  static bool _same(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

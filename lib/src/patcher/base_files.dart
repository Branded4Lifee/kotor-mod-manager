import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'formats/key_bif.dart';
import 'formats/res_type.dart';
import 'formats/tlk.dart';

/// Where a base file was found: a plain file, or an entry inside a zip
/// (the game's OBB may be a zip).
class FileSpot {
  const FileSpot(this.path, {this.zipEntry, this.size = 0});

  final String path;
  final String? zipEntry;
  final int size;

  String get name => (zipEntry ?? path).split('/').last.toLowerCase();

  @override
  String toString() => zipEntry == null ? path : '$path → $zipEntry';
}

/// What [BaseFiles.scan] found on the phone.
class BaseScan {
  final notes = <String>[];
  FileSpot? key;
  FileSpot? dialogTlk;

  /// BIF files by lower-case file name.
  final bifs = <String, FileSpot>{};

  bool get usable => key != null && bifs.isNotEmpty;
}

/// What's already copied into the app.
class BaseInfo {
  const BaseInfo({required this.twoDas, required this.tlkLines, required this.source, required this.time, this.scripts = 0});

  final int twoDas;

  /// Script source files (.nss), such as nwscript.nss and include files.
  final int scripts;
  final int tlkLines;
  final String source;
  final DateTime time;
}

/// Finds the game's untouched base files (chitin.key, the BIFs that hold
/// 2DA tables, dialog.tlk) and keeps copies in app storage. The patcher
/// starts from these copies, never from files in override.
class BaseFiles {
  BaseFiles(this.bridge, this.appRoot, this.game, this.package);

  final ShizukuBridge bridge;
  final String appRoot;
  final KotorGame game;
  final String package;

  String get dir => '$appRoot/base/${game.id}';
  String get twoDaDir => '$dir/2da';
  File get _manifest => File('$dir/manifest.json');
  File get tlkFile => File('$dir/dialog.tlk');

  static const _zipMagic = '504b0304';

  Future<BaseInfo?> info() async {
    if (!await _manifest.exists()) return null;
    final m = jsonDecode(await _manifest.readAsString()) as Map<String, dynamic>;
    return BaseInfo(
      twoDas: m['twoDas'] as int,
      tlkLines: m['tlkLines'] as int,
      scripts: (m['scripts'] as int?) ?? 0,
      source: m['source'] as String,
      time: DateTime.parse(m['time'] as String),
    );
  }

  /// Names of the base 2DA tables in app storage, sorted.
  Future<List<String>> twoDaNames() async {
    final d = Directory(twoDaDir);
    if (!await d.exists()) return const [];
    final names = [
      await for (final f in d.list())
        if (f is File) f.uri.pathSegments.last,
    ]..sort();
    return names;
  }

  /// Looks in the game's files folder and its OBB folder.
  Future<BaseScan> scan() async {
    final scan = BaseScan();
    final root = storageRoots.first;
    await _scanFolder(scan, filesDir(root, package), depth: 2);
    final obb = obbDir(root, package);
    List<FsEntry> obbFiles;
    try {
      obbFiles = await bridge.list(obb);
    } on FsException catch (e) {
      scan.notes.add('OBB folder: $e');
      obbFiles = const [];
    }
    for (final f in obbFiles.where((f) => !f.isDir)) {
      final path = '$obb/${f.name}';
      final head = await bridge.head(path, count: 8);
      if (!head.hex.startsWith(_zipMagic)) {
        scan.notes.add('${f.name} (${formatBytes(f.size)}) isn\'t a zip; it starts with ${head.hex}.');
        continue;
      }
      final List<({String name, int size})> entries;
      try {
        entries = await bridge.zipList(path);
      } on Exception catch (e) {
        scan.notes.add('Couldn\'t read the file list inside ${f.name}: $e');
        continue;
      }
      scan.notes.add('${f.name} is a zip with ${entries.length} files.');
      for (final e in entries) {
        _note(scan, FileSpot(path, zipEntry: e.name, size: e.size));
      }
    }
    if (scan.key == null) scan.notes.add('No chitin.key found.');
    if (scan.dialogTlk == null) scan.notes.add('No dialog.tlk found.');
    scan.notes.add('${scan.bifs.length} BIF files found.');
    return scan;
  }

  Future<void> _scanFolder(BaseScan scan, String path, {required int depth}) async {
    List<FsEntry> entries;
    try {
      entries = await bridge.list(path);
    } on FsException {
      return;
    }
    for (final e in entries) {
      final full = '$path/${e.name}';
      if (e.isDir) {
        // Saves and mods can be large and never hold base files.
        final skip = {'saves', 'override', 'dlc'}.contains(e.name.toLowerCase());
        if (depth > 0 && !skip) await _scanFolder(scan, full, depth: depth - 1);
      } else {
        _note(scan, FileSpot(full, size: e.size));
      }
    }
  }

  void _note(BaseScan scan, FileSpot spot) {
    final name = spot.name;
    if (name == 'chitin.key') {
      scan.key ??= spot;
    } else if (name == 'dialog.tlk') {
      scan.dialogTlk ??= spot;
    } else if (name.endsWith('.bif')) {
      scan.bifs.putIfAbsent(name, () => spot);
    }
  }

  Future<void> _fetch(FileSpot spot, String dest) async {
    if (spot.zipEntry != null) {
      await bridge.zipExtract(spot.path, spot.zipEntry!, dest);
    } else {
      await bridge.copyOut(spot.path, dest);
    }
  }

  /// Copies dialog.tlk, every base 2DA and the script sources (nwscript.nss
  /// and include files) into app storage. [progress]
  /// gets short status lines.
  Future<BaseInfo> copyIn(BaseScan scan, void Function(String) progress) async {
    final key = scan.key;
    if (key == null) throw StateError('No chitin.key found');
    final work = Directory('$dir.tmp');
    if (await work.exists()) await work.delete(recursive: true);
    await Directory('${work.path}/2da').create(recursive: true);
    await Directory('${work.path}/nss').create(recursive: true);

    progress('Reading chitin.key…');
    await _fetch(key, '${work.path}/chitin.key');
    final index = KeyFile.read(await File('${work.path}/chitin.key').readAsBytes());
    final nssType = ResType.fromExtension('nss')!;
    final wanted = [...index.ofType(ResType.fromExtension('2da')!), ...index.ofType(nssType)];
    final byBif = <int, List<KeyEntry>>{};
    for (final e in wanted) {
      byBif.putIfAbsent(e.bifIndex, () => []).add(e);
    }

    var count = 0;
    var scripts = 0;
    for (final MapEntry(key: bifIndex, value: entries) in byBif.entries) {
      if (bifIndex >= index.bifs.length) continue;
      final bifName = index.bifs[bifIndex].split('/').last.toLowerCase();
      final spot = scan.bifs[bifName];
      if (spot == null) {
        progress('$bifName isn\'t on the phone; skipping ${entries.length} tables.');
        continue;
      }
      progress('Reading $bifName…');
      final tmp = '${work.path}/$bifName';
      await _fetch(spot, tmp);
      final bif = BifFile.read(await File(tmp).readAsBytes());
      for (final e in entries) {
        final data = bif.resource(e.resIndex);
        if (data == null) continue;
        final isScript = e.key.type == nssType;
        await File('${work.path}/${isScript ? 'nss' : '2da'}/${e.key.fileName.toLowerCase()}').writeAsBytes(data);
        isScript ? scripts++ : count++;
      }
      await File(tmp).delete();
    }
    await File('${work.path}/chitin.key').delete();

    var tlkLines = 0;
    final tlk = scan.dialogTlk;
    if (tlk != null) {
      progress('Reading dialog.tlk…');
      await _fetch(tlk, '${work.path}/dialog.tlk');
      tlkLines = Tlk.read(Uint8List.fromList(await File('${work.path}/dialog.tlk').readAsBytes())).entries.length;
    }

    final info = BaseInfo(twoDas: count, tlkLines: tlkLines, source: key.toString(), time: DateTime.now(), scripts: scripts);
    await File('${work.path}/manifest.json').writeAsString(jsonEncode({
      'twoDas': info.twoDas,
      'tlkLines': info.tlkLines,
      'scripts': info.scripts,
      'source': info.source,
      'time': info.time.toIso8601String(),
    }));
    final old = Directory(dir);
    if (await old.exists()) await old.delete(recursive: true);
    await work.rename(dir);
    return info;
  }
}

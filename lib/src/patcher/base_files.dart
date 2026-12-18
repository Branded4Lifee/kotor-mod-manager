import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'formats/binary.dart';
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

  /// Loose 2DA and script files (the Android port may keep these outside
  /// BIFs), by lower-case file name. A later OBB (the patch file) wins.
  final loose = <String, FileSpot>{};

  /// The game's module archives (.rim, .mod, .erf in a modules folder), by
  /// lower-case file name. Mods that patch a file inside one read it here.
  final modules = <String, FileSpot>{};

  int get looseTables => loose.keys.where((n) => n.endsWith('.2da')).length;
  int get looseScripts => loose.keys.where((n) => n.endsWith('.nss')).length;

  bool get usable => (key != null && bifs.isNotEmpty) || looseTables > 0;
}

/// What's already copied into the app.
class BaseInfo {
  const BaseInfo(
      {required this.twoDas, required this.tlkLines, required this.source, required this.time, this.scripts = 0, this.warnings = const []});

  /// Archives or files that couldn't be read during the copy.
  final List<String> warnings;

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
      warnings: [for (final w in (m['warnings'] as List?) ?? const []) '$w'],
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
      scan.notes.add('${f.name} is a zip with ${entries.length} files. ${_layout(entries)}');
      for (final e in entries) {
        _note(scan, FileSpot(path, zipEntry: e.name, size: e.size), later: true);
      }
    }
    if (scan.key == null) scan.notes.add('No chitin.key found.');
    if (scan.dialogTlk == null) scan.notes.add('No dialog.tlk found.');
    final packed = scan.bifs.values.where((s) => s.name.endsWith('.bzf')).length;
    scan.notes.add('${scan.bifs.length} BIF files found${packed > 0 ? ' ($packed of them compressed .bzf files)' : ''}.');
    scan.notes.add('${scan.modules.length} module files found.');
    scan.notes.add('${scan.looseTables} loose 2DA tables and ${scan.looseScripts} loose scripts found.');
    if (scan.key != null) await _describeKey(scan);
    return scan;
  }

  /// A short summary of what a zip holds: the most common file types and
  /// top-level folders, so an unknown layout can be read from the notes.
  static String _layout(List<({String name, int size})> entries) {
    final exts = <String, int>{};
    final tops = <String, int>{};
    for (final e in entries) {
      final name = e.name.toLowerCase();
      final base = name.split('/').last;
      final dot = base.lastIndexOf('.');
      final ext = dot < 0 ? '(none)' : base.substring(dot + 1);
      exts[ext] = (exts[ext] ?? 0) + 1;
      final slash = name.indexOf('/');
      final top = slash < 0 ? '(top level)' : '${name.substring(0, slash)}/';
      tops[top] = (tops[top] ?? 0) + 1;
    }
    String most(Map<String, int> m, int n) {
      final list = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      return list.take(n).map((e) => '${e.key} ${e.value}').join(', ');
    }

    return 'Types: ${most(exts, 8)}. Folders: ${most(tops, 6)}.';
  }

  /// Reads chitin.key to say which BIFs it expects and how many of them
  /// are on the phone.
  Future<void> _describeKey(BaseScan scan) async {
    final tmp = File('$appRoot/tmp/scan-chitin.key');
    try {
      await tmp.parent.create(recursive: true);
      await _fetch(scan.key!, tmp.path);
      final key = KeyFile.read(await tmp.readAsBytes());
      final names = [for (final b in key.bifs) b.split(RegExp(r'[\\/]')).last.toLowerCase()];
      final present = names.where(scan.bifs.containsKey).length;
      final tables = key.ofType(ResType.fromExtension('2da')!).length;
      scan.notes.add('chitin.key lists ${names.length} BIFs (for example ${key.bifs.take(3).join(', ')}) '
          'and $tables 2DA tables; $present of those BIFs are on the phone.');
    } on Exception catch (e) {
      scan.notes.add('Couldn\'t read chitin.key: $e');
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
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

  void _note(BaseScan scan, FileSpot spot, {bool later = false}) {
    final name = spot.name;
    if (name == 'chitin.key') {
      scan.key ??= spot;
    } else if (name == 'dialog.tlk') {
      scan.dialogTlk ??= spot;
    } else if (name.endsWith('.bif')) {
      scan.bifs.putIfAbsent(name, () => spot);
    } else if (RegExp(r'\.(rim|mod|erf)$').hasMatch(name) && _inModules(spot)) {
      if (later) {
        scan.modules[name] = spot;
      } else {
        scan.modules.putIfAbsent(name, () => spot);
      }
    } else if (name.endsWith('.bzf')) {
      // The mobile ports' compressed BIFs; chitin.key still names them .bif.
      final bif = '${name.substring(0, name.length - 4)}.bif';
      if (later) {
        scan.bifs[bif] = spot;
      } else {
        scan.bifs.putIfAbsent(bif, () => spot);
      }
    } else if (name.endsWith('.2da') || name.endsWith('.nss')) {
      // Skip anything in a save or override folder: those aren't base files.
      final path = (spot.zipEntry ?? spot.path).toLowerCase();
      if (path.contains('/override/') || path.startsWith('override/') || path.contains('saves/')) return;
      if (later) {
        scan.loose[name] = spot;
      } else {
        scan.loose.putIfAbsent(name, () => spot);
      }
    }
  }

  static bool _inModules(FileSpot spot) {
    final parts = (spot.zipEntry ?? spot.path).toLowerCase().split('/');
    return parts.length >= 2 && parts[parts.length - 2] == 'modules';
  }

  /// The game's own copy of a module archive, such as end_m01aa_s.rim. It is
  /// fetched from the game's files (or its OBB) the first time and kept.
  Future<Uint8List?> moduleArchive(String name) async {
    final cached = File('$dir/modules/${name.toLowerCase()}');
    if (await cached.exists()) return cached.readAsBytes();
    if (!await _manifest.exists()) return null;
    final m = jsonDecode(await _manifest.readAsString()) as Map<String, dynamic>;
    final spot = (m['modules'] as Map<String, dynamic>?)?[name.toLowerCase()] as Map<String, dynamic>?;
    if (spot == null) return null;
    await cached.parent.create(recursive: true);
    await _fetch(FileSpot(spot['path'] as String, zipEntry: spot['zipEntry'] as String?), '${cached.path}.part');
    await File('${cached.path}.part').rename(cached.path);
    return cached.readAsBytes();
  }

  KeyFile? _key;
  Map<ResKey, KeyEntry>? _keyIndex;
  final _openBifs = <String, BifFile?>{};

  /// The game's untouched copy of any base resource (a .utc, .uti, .ncs,
  /// .dlg and so on) by file name, read from its BIF on demand. The BIF is
  /// fetched from the game's files or OBB the first time and kept.
  Future<Uint8List?> resource(String name) async {
    final rk = ResKey.fromFileName(name.toLowerCase());
    if (rk == null) return null;
    final keyFile = File('$dir/chitin.key');
    if (_keyIndex == null) {
      if (!await keyFile.exists()) return null;
      _key = KeyFile.read(await keyFile.readAsBytes());
      _keyIndex = {for (final e in _key!.entries) e.key: e};
    }
    final entry = _keyIndex![rk];
    if (entry == null || entry.bifIndex >= _key!.bifs.length) return null;
    final bifName = _key!.bifs[entry.bifIndex].split('/').last.toLowerCase();
    if (!_openBifs.containsKey(bifName)) _openBifs[bifName] = await _openBif(bifName);
    return _openBifs[bifName]?.resource(entry.resIndex);
  }

  Future<BifFile?> _openBif(String bifName) async {
    final m = jsonDecode(await _manifest.readAsString()) as Map<String, dynamic>;
    final spot = (m['bifs'] as Map<String, dynamic>?)?[bifName] as Map<String, dynamic>?;
    if (spot == null) return null;
    final from = FileSpot(spot['path'] as String, zipEntry: spot['zipEntry'] as String?);
    final cached = File('$dir/bif/${from.name}');
    if (!await cached.exists()) {
      await cached.parent.create(recursive: true);
      await _fetch(from, '${cached.path}.part');
      await File('${cached.path}.part').rename(cached.path);
    }
    return BifFile.read(await cached.readAsBytes(), compressed: from.name.endsWith('.bzf'));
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
    if (!scan.usable) throw StateError('No base tables found');
    final work = Directory('$dir.tmp');
    if (await work.exists()) await work.delete(recursive: true);
    await Directory('${work.path}/2da').create(recursive: true);
    await Directory('${work.path}/nss').create(recursive: true);

    var count = 0;
    var scripts = 0;
    final warnings = <String>[];
    final nssType = ResType.fromExtension('nss')!;
    if (key != null && scan.bifs.isNotEmpty) {
      progress('Reading chitin.key…');
      await _fetch(key, '${work.path}/chitin.key');
      final index = KeyFile.read(await File('${work.path}/chitin.key').readAsBytes());
      final wanted = [...index.ofType(ResType.fromExtension('2da')!), ...index.ofType(nssType)];
      final byBif = <int, List<KeyEntry>>{};
      for (final e in wanted) {
        byBif.putIfAbsent(e.bifIndex, () => []).add(e);
      }

      for (final MapEntry(key: bifIndex, value: entries) in byBif.entries) {
        if (bifIndex >= index.bifs.length) continue;
        final bifName = index.bifs[bifIndex].split(RegExp(r'[\\/]')).last.toLowerCase();
        final spot = scan.bifs[bifName];
        if (spot == null) {
          progress('$bifName isn\'t on the phone; skipping ${entries.length} tables.');
          continue;
        }
        progress('Reading ${spot.name}…');
        final tmp = '${work.path}/${spot.name}';
        await _fetch(spot, tmp);
        var failed = 0;
        String? firstProblem;
        try {
          final bif = BifFile.read(await File(tmp).readAsBytes(), compressed: spot.name.endsWith('.bzf'));
          for (final e in entries) {
            final isScript = e.key.type == nssType;
            try {
              final data = bif.resource(e.resIndex);
              if (data == null) continue;
              if (!isScript && !(data.length >= 3 && data[0] == 0x32 && data[1] == 0x44 && data[2] == 0x41)) {
                throw FormatException2('${e.key.fileName} doesn\'t look like a 2DA table; it starts with ${hexHead(data)}');
              }
              await File('${work.path}/${isScript ? 'nss' : '2da'}/${e.key.fileName.toLowerCase()}').writeAsBytes(data);
              isScript ? scripts++ : count++;
            } on Exception catch (err) {
              failed++;
              firstProblem ??= '$err';
            }
          }
        } on Exception catch (err) {
          failed = entries.length;
          firstProblem = '$err';
        }
        if (failed > 0) warnings.add('${spot.name}: $failed of ${entries.length} files couldn\'t be read. First problem: $firstProblem');
        await File(tmp).delete();
      }
      // chitin.key stays: other base files are read from the BIFs on demand.
    }

    // Loose tables and scripts (how the Android port may ship them). They
    // fill in whatever the BIFs didn't give.
    var done = 0;
    for (final MapEntry(key: name, value: spot) in scan.loose.entries) {
      final isScript = name.endsWith('.nss');
      final dest = File('${work.path}/${isScript ? 'nss' : '2da'}/$name');
      if (await dest.exists()) continue;
      if (done % 50 == 0) progress('Copying loose files ($done of ${scan.loose.length})…');
      await _fetch(spot, dest.path);
      done++;
      isScript ? scripts++ : count++;
    }

    var tlkLines = 0;
    final tlk = scan.dialogTlk;
    if (tlk != null) {
      progress('Reading dialog.tlk…');
      await _fetch(tlk, '${work.path}/dialog.tlk');
      tlkLines = Tlk.read(Uint8List.fromList(await File('${work.path}/dialog.tlk').readAsBytes())).entries.length;
    }

    if (count == 0) {
      await work.delete(recursive: true);
      throw StateError(['No tables could be copied.', ...warnings].join('\n'));
    }
    final info = BaseInfo(
        twoDas: count,
        tlkLines: tlkLines,
        source: (key ?? scan.loose.values.first).toString(),
        time: DateTime.now(),
        scripts: scripts,
        warnings: warnings);
    await File('${work.path}/manifest.json').writeAsString(jsonEncode({
      'twoDas': info.twoDas,
      'tlkLines': info.tlkLines,
      'scripts': info.scripts,
      'source': info.source,
      'time': info.time.toIso8601String(),
      'warnings': info.warnings,
      'bifs': {
        for (final MapEntry(key: name, value: spot) in scan.bifs.entries)
          name: {'path': spot.path, if (spot.zipEntry != null) 'zipEntry': spot.zipEntry},
      },
      'modules': {
        for (final MapEntry(key: name, value: spot) in scan.modules.entries)
          name: {'path': spot.path, if (spot.zipEntry != null) 'zipEntry': spot.zipEntry},
      },
    }));
    final old = Directory(dir);
    if (await old.exists()) await old.delete(recursive: true);
    await work.rename(dir);
    return info;
  }
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/games.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';
import 'package:kotor_mod_manager/src/mods/main_obb_mods.dart';
import 'package:kotor_mod_manager/src/mods/obb_mods.dart';
import 'package:kotor_mod_manager/src/mods/zip_rebuild.dart';
import 'package:kotor_mod_manager/src/patcher/formats/erf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/res_type.dart';
import 'package:kotor_mod_manager/src/shizuku_bridge.dart';

/// Device storage kept in a temp folder.
class FakeBridge extends ShizukuBridge {
  FakeBridge(this.root);
  final String root;
  String _local(String path) => '$root${path.replaceFirst(storageRoots.first, '')}';

  @override
  Future<List<FsEntry>> list(String path) async => [
        for (final e in Directory(_local(path)).listSync())
          FsEntry(e.uri.pathSegments.where((s) => s.isNotEmpty).last, e is Directory, e is File ? e.lengthSync() : 0),
      ];

  @override
  Future<Map<String, dynamic>> stat(String path) async {
    final f = File(_local(path));
    return {'exists': f.existsSync(), 'size': f.existsSync() ? f.lengthSync() : 0};
  }

  @override
  Future<List<({String name, int size})>> zipList(String path) async => [
        for (final e in await ZipRebuilder.entries(_local(path))) (name: e.name, size: e.size),
      ];

  @override
  Future<void> copyOut(String src, String dest) async => File(_local(src)).copySync(dest);

  @override
  Future<void> copyIn(String dest, String src) async => File(src).copySync(_local(dest));

  @override
  Future<void> readRange(String path, int offset, int length, String dest) async {
    final raf = File(_local(path)).openSync();
    raf.setPositionSync(offset);
    File(dest).writeAsBytesSync(raf.readSync(length));
    raf.closeSync();
  }

  @override
  Future<void> writeRange(String path, int offset, String src) async {
    final data = File(src).readAsBytesSync();
    final raf = File(_local(path)).openSync(mode: FileMode.append);
    if (offset + data.length > raf.lengthSync()) throw StateError('would grow');
    raf.setPositionSync(offset);
    raf.writeFromSync(data);
    raf.closeSync();
  }
}

/// The bytes of [name] in the zip at [path], read the way a zip reader does.
Future<List<int>> readEntry(String path, String name) async {
  final e = (await ZipRebuilder.entries(path)).firstWhere((e) => e.name == name);
  final raf = File(path).openSync()..setPositionSync(e.localOffset);
  final head = ByteData.sublistView(raf.readSync(30));
  raf.setPositionSync(e.localOffset + 30 + head.getUint16(26, Endian.little) + head.getUint16(28, Endian.little));
  final data = raf.readSync(e.compressedSize);
  raf.closeSync();
  return data;
}

void main() {
  const pkg = 'com.aspyr.swkotor';
  final game = kotorGames.first;
  late Directory tmp;
  late FakeBridge bridge;
  late ModStore store;
  late String patchLocal;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('obbmods');
    bridge = FakeBridge('${tmp.path}/device');
    store = ModStore('${tmp.path}/app');
    final obb = Directory(bridge._local(obbDir(storageRoots.first, pkg)))..createSync(recursive: true);
    patchLocal = '${obb.path}/patch.53.$pkg.obb';
    final empty = File('${tmp.path}/empty.zip')
      ..writeAsBytesSync([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]);
    await ZipRebuilder.rebuild(empty.path, patchLocal, {'movies/legal.bik': Uint8List.fromList([1, 2, 3])});
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<List<String>> names() async => [for (final e in await ZipRebuilder.entries(patchLocal)) e.name];

  test('adds mod audio, changes it, and puts the original back', () async {
    final original = File(patchLocal).readAsBytesSync();
    final song = File('${tmp.path}/song.wav')..writeAsBytesSync(List.filled(500, 7));
    final mods = ObbMods(bridge, store, game, pkg);

    await mods.sync({'streammusic/04.wav': (source: song.path, tag: 'a:1')}, (_) {});
    expect(await names(), ['movies/legal.bik', 'streammusic/04.wav']);
    expect(await mods.holds(['streammusic/04.wav']), isTrue);

    final voice = File('${tmp.path}/v.wav')..writeAsBytesSync(List.filled(40, 1));
    await mods.sync({'streamwaves/ba02cs001.wav': (source: voice.path, tag: 'b:1')}, (_) {});
    expect(await names(), ['movies/legal.bik', 'streamwaves/ba02cs001.wav']);

    await mods.sync({}, (_) {});
    expect(File(patchLocal).readAsBytesSync(), original);
    expect(await mods.record(), isNull);
  });

  test('game areas go in as their .rim pair, other files as they are', () async {
    final mod = File('${tmp.path}/end_m01aa.mod')
      ..writeAsBytesSync(Erf(entries: [ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([9]))]).write());
    final tlk = File('${tmp.path}/dialog.tlk')..writeAsBytesSync([1, 2]);
    final mods = ObbMods(bridge, store, game, pkg);
    await mods.sync({
      'modules/end_m01aa.mod': (source: mod.path, tag: 'a:1'),
      'dialog.tlk': (source: tlk.path, tag: 'a:2'),
    }, (_) {});
    expect((await names())..sort(), ['dialog.tlk', 'modules/end_m01aa.rim', 'modules/end_m01aa_s.rim', 'movies/legal.bik']);
    expect(await mods.holds(['modules/end_m01aa.mod', 'dialog.tlk']), isTrue);
  });

  test('main OBB: mod areas go over spare space at the same size, and the original comes back byte for byte', () async {
    final mainLocal = '${File(patchLocal).parent.path}/main.53.$pkg.obb';
    final empty = File('${tmp.path}/empty2.zip')
      ..writeAsBytesSync([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]);
    await ZipRebuilder.rebuild(empty.path, mainLocal, {
      'chitin.key': Uint8List.fromList(List.filled(50, 5)),
      'modules/end_m01aa.rim': Uint8List.fromList([1, 1, 1]),
      'dialogde.tlk': Uint8List.fromList(List.filled(2000, 4)),
      'modules/end_m01aa_s.rim': Uint8List.fromList([2, 2]),
      'dialog.tlk': Uint8List.fromList([3]),
    });
    final original = File(mainLocal).readAsBytesSync();
    final mod = File('${tmp.path}/end_m01aa.mod')
      ..writeAsBytesSync(Erf(entries: [
        ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([9])),
        ArchiveEntry(ResKey.fromFileName('end_trask01.dlg')!, Uint8List.fromList([8, 8])),
      ]).write());
    final tlk = File('${tmp.path}/dialog.tlk')..writeAsBytesSync([7, 7, 7, 7]);
    final main = MainObbMods(bridge, store, game, pkg);

    await main.sync({
      'modules/end_m01aa.mod': (source: mod.path, tag: 'a:1'),
      'dialog.tlk': (source: tlk.path, tag: 'a:2'),
    }, (_) {});
    expect(File(mainLocal).lengthSync(), original.length, reason: 'the game checks the size');
    final names = [for (final e in await ZipRebuilder.entries(mainLocal)) e.name]..sort();
    expect(names, ['chitin.key', 'dialog.tlk', 'modules/end_m01aa.rim', 'modules/end_m01aa_s.rim']);
    expect(await readEntry(mainLocal, 'dialog.tlk'), [7, 7, 7, 7]);
    expect(await readEntry(mainLocal, 'chitin.key'), List.filled(50, 5));
    expect(Rim.read(Uint8List.fromList(await readEntry(mainLocal, 'modules/end_m01aa.rim'))).entries.single.data, [9]);
    expect(Rim.read(Uint8List.fromList(await readEntry(mainLocal, 'modules/end_m01aa_s.rim'))).entries.single.data, [8, 8]);
    expect(await main.holds(['modules/end_m01aa.mod', 'dialog.tlk']), isTrue);

    await main.sync({'dialog.tlk': (source: tlk.path, tag: 'a:2')}, (_) {});
    expect(File(mainLocal).lengthSync(), original.length);
    expect(await readEntry(mainLocal, 'modules/end_m01aa.rim'), [1, 1, 1]);

    await main.sync({}, (_) {});
    expect(File(mainLocal).readAsBytesSync(), original);
    expect(await main.record(), isNull);
  });

  test('main OBB: a fresh download from the game is taken as the original', () async {
    final mainLocal = '${File(patchLocal).parent.path}/main.53.$pkg.obb';
    final empty = File('${tmp.path}/empty3.zip')
      ..writeAsBytesSync([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]);
    await ZipRebuilder.rebuild(empty.path, mainLocal, {
      'dialog.tlk': Uint8List.fromList([3]),
      'dialogfr.tlk': Uint8List.fromList(List.filled(500, 4)),
    });
    final original = File(mainLocal).readAsBytesSync();
    final tlk = File('${tmp.path}/dialog.tlk')..writeAsBytesSync([7, 7]);
    final main = MainObbMods(bridge, store, game, pkg);
    await main.sync({'dialog.tlk': (source: tlk.path, tag: 'a:1')}, (_) {});
    File(mainLocal).writeAsBytesSync(original); // the game downloads it again
    expect(await main.holds(['dialog.tlk']), isFalse);
    await main.sync({'dialog.tlk': (source: tlk.path, tag: 'a:1')}, (_) {});
    expect(await readEntry(mainLocal, 'dialog.tlk'), [7, 7]);
    expect(File(mainLocal).lengthSync(), original.length);
  });

  test('main OBB: too little spare room leaves the file alone', () async {
    final mainLocal = '${File(patchLocal).parent.path}/main.53.$pkg.obb';
    final empty = File('${tmp.path}/empty4.zip')
      ..writeAsBytesSync([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]);
    await ZipRebuilder.rebuild(empty.path, mainLocal, {'dialog.tlk': Uint8List.fromList([3])});
    final original = File(mainLocal).readAsBytesSync();
    final tlk = File('${tmp.path}/dialog.tlk')..writeAsBytesSync(List.filled(5000, 7));
    final main = MainObbMods(bridge, store, game, pkg);
    await expectLater(main.sync({'dialog.tlk': (source: tlk.path, tag: 'a:1')}, (_) {}), throwsA(isA<FileSystemException>()));
    expect(File(mainLocal).readAsBytesSync(), original);
  });

  test('a game update becomes the new original', () async {
    final song = File('${tmp.path}/song.wav')..writeAsBytesSync(List.filled(500, 7));
    final mods = ObbMods(bridge, store, game, pkg);
    await mods.sync({'streammusic/04.wav': (source: song.path, tag: 'a:1')}, (_) {});

    // The game puts a new patch OBB in place.
    final empty = File('${tmp.path}/empty.zip');
    await ZipRebuilder.rebuild(empty.path, patchLocal, {'movies/new.bik': Uint8List.fromList([5, 5, 5, 5, 5])});
    final updated = File(patchLocal).readAsBytesSync();
    expect(await mods.holds(['streammusic/04.wav']), isFalse);

    await mods.sync({'streammusic/04.wav': (source: song.path, tag: 'a:1')}, (_) {});
    expect(await names(), ['movies/new.bik', 'streammusic/04.wav']);
    await mods.sync({}, (_) {});
    expect(File(patchLocal).readAsBytesSync(), updated);
  });
}

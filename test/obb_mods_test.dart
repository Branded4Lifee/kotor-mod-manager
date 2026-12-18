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
  Future<void> writeAt(String path, int offset, String src) async {
    final raf = File(_local(path)).openSync(mode: FileMode.append);
    raf.truncateSync(offset);
    raf.setPositionSync(offset);
    raf.writeFromSync(File(src).readAsBytesSync());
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

  test('main OBB: mod areas are added after the original data, and the original comes back byte for byte', () async {
    final mainLocal = '${File(patchLocal).parent.path}/main.53.$pkg.obb';
    final empty = File('${tmp.path}/empty2.zip')
      ..writeAsBytesSync([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]);
    await ZipRebuilder.rebuild(empty.path, mainLocal, {
      'modules/end_m01aa.rim': Uint8List.fromList([1, 1, 1]),
      'modules/end_m01aa_s.rim': Uint8List.fromList([2, 2]),
      'dialog.tlk': Uint8List.fromList([3]),
    });
    final original = File(mainLocal).readAsBytesSync();
    final mod = File('${tmp.path}/end_m01aa.mod')
      ..writeAsBytesSync(Erf(entries: [ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([9]))]).write());
    final tlk = File('${tmp.path}/dialog.tlk')..writeAsBytesSync([7, 7, 7, 7]);
    final main = MainObbMods(bridge, store, game, pkg);

    await main.sync({
      'modules/end_m01aa.mod': (source: mod.path, tag: 'a:1'),
      'dialog.tlk': (source: tlk.path, tag: 'a:2'),
    }, (_) {});
    final names = [for (final e in await ZipRebuilder.entries(mainLocal)) e.name]..sort();
    expect(names, ['dialog.tlk', 'modules/end_m01aa.rim', 'modules/end_m01aa_s.rim']);
    expect(await readEntry(mainLocal, 'dialog.tlk'), [7, 7, 7, 7]);
    expect(Rim.read(Uint8List.fromList(await readEntry(mainLocal, 'modules/end_m01aa.rim'))).entries.single.data, [9]);
    expect(File(mainLocal).readAsBytesSync().sublist(0, 20), original.sublist(0, 20), reason: 'the original data stays');
    expect(await main.holds(['modules/end_m01aa.mod', 'dialog.tlk']), isTrue);

    await main.sync({'dialog.tlk': (source: tlk.path, tag: 'a:2')}, (_) {});
    expect(await readEntry(mainLocal, 'modules/end_m01aa.rim'), [1, 1, 1]);

    await main.sync({}, (_) {});
    expect(File(mainLocal).readAsBytesSync(), original);
    expect(await main.record(), isNull);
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

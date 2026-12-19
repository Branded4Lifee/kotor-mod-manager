import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/android_convert.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';
import 'package:kotor_mod_manager/src/mods/sync_plan.dart';
import 'package:kotor_mod_manager/src/nwscript/compile_source.dart';
import 'package:kotor_mod_manager/src/patcher/formats/tpc.dart';

import 'nwscript_vm.dart';

Uint8List tpc({required int dataSize, required int w, required int h, required int type, int mips = 1, List<int> data = const [], String txi = ''}) {
  final b = BytesBuilder();
  final head = ByteData(128)
    ..setUint32(0, dataSize, Endian.little)
    ..setUint16(8, w, Endian.little)
    ..setUint16(10, h, Endian.little)
    ..setUint8(12, type)
    ..setUint8(13, mips);
  b.add(head.buffer.asUint8List());
  b.add(data);
  b.add(latin1.encode(txi));
  return b.toBytes();
}

// red, blue; pixels 0..3 use colours 0..3, the rest colour 0
const colorBlock = [0x00, 0xF8, 0x1F, 0x00, 228, 0, 0, 0];

void main() {
  group('TPC', () {
    test('DXT1 decodes to a 24-bit TGA, first row kept first', () {
      final img = TpcImage.read(tpc(dataSize: 8, w: 4, h: 4, type: 2, data: colorBlock));
      expect(img.hasAlpha, isFalse);
      expect(img.pixels.sublist(0, 16), [255, 0, 0, 255, 0, 0, 255, 255, 170, 0, 85, 255, 85, 0, 170, 255]);
      final tga = img.toTga();
      expect(tga[2], 2);
      expect(tga[16], 24);
      expect(tga[17] & 0x20, 0); // first row is the bottom one
      expect(tga.sublist(18, 21), [0, 0, 255]);
      expect(tga.length, 18 + 4 * 4 * 3);
    });

    test('DXT5 alpha and colour', () {
      final img = TpcImage.read(tpc(dataSize: 16, w: 4, h: 4, type: 4, data: [255, 0, 1, 0, 0, 0, 0, 0, ...colorBlock]));
      expect(img.hasAlpha, isTrue);
      expect(img.pixels[3], 0); // alpha index 1 = second value (0)
      expect(img.pixels[7], 255); // alpha index 0 = 255
      expect(img.pixels.sublist(4, 7), [0, 0, 255]);
      expect(img.toTga()[16], 32);
    });

    test('uncompressed RGB with mip levels and TXI after the image', () {
      final img = TpcImage.read(tpc(
          dataSize: 0, w: 2, h: 2, type: 2, mips: 2,
          data: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 99, 99, 99],
          txi: 'envmaptexture CM_Baremetal\r\n\x00'));
      expect(img.pixels.sublist(0, 8), [1, 2, 3, 255, 4, 5, 6, 255]);
      expect(img.txi, 'envmaptexture CM_Baremetal');
    });

    test('cube map keeps all six faces, each after its own mip levels', () {
      // 2x2 grey faces with 2 mip levels: 4 + 1 bytes per face.
      final data = [for (var f = 0; f < 6; f++) ...[f, f, f, f, 200]];
      final img = TpcImage.read(tpc(dataSize: 0, w: 2, h: 12, type: 1, mips: 2, data: data, txi: 'cube 1'));
      expect(img.height, 12);
      for (var f = 0; f < 6; f++) {
        expect(img.pixels[f * 16], f);
      }
      expect(img.txi, 'cube 1');
    });

    test('a cut-short file is refused', () {
      expect(() => TpcImage.read(tpc(dataSize: 8, w: 8, h: 8, type: 2, data: colorBlock)), throwsFormatException);
    });
  });

  test('run-length TGA unpacks to the plain type', () {
    final head = Uint8List(18)
      ..[2] = 10
      ..[12] = 3
      ..[14] = 1
      ..[16] = 24;
    final rle = Uint8List.fromList([...head, 0x81, 1, 2, 3, 0x00, 9, 8, 7]);
    final flat = Tga.unpackRle(rle)!;
    expect(flat[2], 2);
    expect(flat.sublist(18), [1, 2, 3, 1, 2, 3, 9, 8, 7]);
    expect(Tga.unpackRle(flat), isNull);
  });

  test('entry points', () {
    expect(hasEntryPoint('void main() {}'), isTrue);
    expect(hasEntryPoint('int StartingConditional(){return 1;}'), isTrue);
    expect(hasEntryPoint('// void main()\nint Helper() { return 1; }'), isFalse);
  });

  group('AndroidConvert', () {
    late Directory tmp;
    late ModStore store;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('convert');
      store = ModStore('${tmp.path}/app');
    });
    tearDown(() => tmp.delete(recursive: true));

    Future<Mod> mod(Map<String, List<int>> files) async {
      final list = <ModFile>[];
      for (final e in files.entries) {
        list.add(ModFile(e.key, e.value.length, 'sha-${e.key}'));
      }
      final m = Mod(id: 'm1', name: 'Test mod', source: 't.zip', addedAt: 0, files: list, enabled: true);
      for (final e in files.entries) {
        final f = File(store.filePath(m, list.firstWhere((x) => x.path == e.key)));
        await f.parent.create(recursive: true);
        await f.writeAsBytes(e.value);
      }
      return m;
    }

    Map<String, String> sources(Mod m) => {for (final e in m.installFiles.entries) e.key: store.filePath(m, e.value)};

    test('tpc becomes tga + txi, scripts with no ncs get compiled', () async {
      final nss = Directory('${store.root}/base/kotor1/nss');
      await nss.create(recursive: true);
      await File('${nss.path}/nwscript.nss').writeAsString(TestVm.testNwscript);
      final m = await mod({
        'Override/blade.tpc': tpc(dataSize: 8, w: 4, h: 4, type: 2, data: colorBlock, txi: 'blending additive'),
        'Override/k_hello.nss': utf8.encode('#include "k_inc"\nvoid main() { PrintInteger(Two()); }'),
        'Override/k_inc.nss': utf8.encode('int Two() { return 2; }'),
        'Override/k_done.nss': utf8.encode('void main() { }'),
        'Override/k_done.ncs': [1, 2, 3],
      });
      final c = await AndroidConvert(store, 'kotor1').run(m, sources(m));
      expect(c.dropped, {'blade.tpc'});
      expect(c.files.map((f) => f.name).toSet(), {'blade.tga', 'blade.txi', 'k_hello.ncs'});
      expect(await File(c.files.firstWhere((f) => f.name == 'blade.txi').path).readAsString(), 'blending additive\r\n');
      expect(c.notes.first, '1 PC texture (.tpc) turned into .tga');
      expect(c.notes, contains('1 script (.nss) compiled to .ncs'));
      expect(plannedConversions(m), (textures: 1, scripts: 2));

      final plan = SyncPlan.build([m], const {}, patched: {'m1': c.files}, dropped: {'m1': c.dropped});
      expect(plan.wanted.keys.toSet(), {'blade.tga', 'blade.txi', 'k_hello.ncs', 'k_done.ncs'});

      // The mod list counts with what the last Apply converted.
      final conv = AndroidConvert(store, 'kotor1');
      await conv.saveLast([c]);
      final last = await conv.loadLast();
      expect(last.dropped['m1'], {'blade.tpc'});
      expect(last.files['m1']!.map((f) => f.name).toSet(), {'blade.tga', 'blade.txi', 'k_hello.ncs'});

      // Second run reuses the converted texture.
      final again = await AndroidConvert(store, 'kotor1').run(m, sources(m));
      expect(again.files.firstWhere((f) => f.name == 'blade.tga').sha1, c.files.firstWhere((f) => f.name == 'blade.tga').sha1);
    });

    test('a mod with both tpc and tga keeps the tga; scripts need the base files', () async {
      final m = await mod({
        'Override/a.tpc': tpc(dataSize: 8, w: 4, h: 4, type: 2, data: colorBlock),
        'Override/a.tga': Uint8List(30),
        'Override/s.nss': utf8.encode('void main() {}'),
      });
      final c = await AndroidConvert(store, 'kotor1').run(m, sources(m));
      expect(c.dropped, {'a.tpc'});
      expect(c.files, isEmpty);
      expect(c.notes.last, contains('copy the base game files first'));
    });

    test('a broken tpc goes in as it is', () async {
      final m = await mod({'Override/bad.tpc': [1, 2, 3]});
      final c = await AndroidConvert(store, 'kotor1').run(m, sources(m));
      expect(c.dropped, isEmpty);
      expect(c.notes.single, contains('couldn\'t be converted'));
    });
  });
}

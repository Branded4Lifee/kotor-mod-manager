import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/obb_test.dart';
import 'package:kotor_mod_manager/src/mods/zip_rebuild.dart';

void main() {
  test('rebuilds a zip with files replaced and added', () async {
    final dir = await Directory.systemTemp.createTemp('ziprebuild');
    final empty = File('${dir.path}/empty.zip');
    // An empty zip is just its end record.
    await empty.writeAsBytes(Uint8List.fromList([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]));
    final first = '${dir.path}/first.zip';
    await ZipRebuilder.rebuild(empty.path, first, {
      'movies/aspyr.bik': Uint8List.fromList([1, 2, 3]),
      'override/x.2da': Uint8List.fromList([4, 5]),
    });
    final second = Platform.environment['ZIP_KEEP'] ?? '${dir.path}/second.zip';
    final replaced = await ZipRebuilder.rebuild(first, second, {
      'MOVIES/ASPYR.BIK': Uint8List.fromList([9, 9, 9, 9]),
      'streammusic/04.wav': Uint8List.fromList([7]),
    });
    expect(replaced, ['movies/aspyr.bik']);
    final entries = await ZipRebuilder.entries(second);
    expect(entries.map((e) => e.name), ['override/x.2da', 'MOVIES/ASPYR.BIK', 'streammusic/04.wav']);
    expect(entries.map((e) => e.size), [2, 4, 1]);
    expect(entries.every((e) => e.method == 0), isTrue);
    // The kept file's data moved to the front and still sits after its header.
    final bytes = await File(second).readAsBytes();
    expect(bytes.sublist(30 + 'override/x.2da'.length, 32 + 'override/x.2da'.length), [4, 5]);
    expect(entries.first.localOffset, 0);
    await dir.delete(recursive: true);
  });

  test('reads added files from disk', () async {
    final dir = await Directory.systemTemp.createTemp('ziprebuild');
    final empty = File('${dir.path}/empty.zip');
    await empty.writeAsBytes(Uint8List.fromList([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]));
    final song = File('${dir.path}/song.wav');
    await song.writeAsBytes(List.generate(300000, (i) => i % 251));
    final out = '${dir.path}/out.zip';
    await ZipRebuilder.rebuild(empty.path, out, {'streammusic/mus_a.wav': song});
    final e = (await ZipRebuilder.entries(out)).single;
    expect(e.size, 300000);
    final bytes = await File(out).readAsBytes();
    final start = 30 + 'streammusic/mus_a.wav'.length;
    expect(bytes.sublist(start, start + 300000), await song.readAsBytes());
    // The CRC in the header matches the data, also when read in parts.
    final crc = ByteData.sublistView(bytes).getUint32(14, Endian.little);
    expect(crc, ZipRebuilder.crc32(await song.readAsBytes()));
    await dir.delete(recursive: true);
  });

  test('crc32 matches the standard value', () {
    expect(ZipRebuilder.crc32('123456789'.codeUnits), 0xCBF43926);
  });

  test('test tone matches the game music format', () {
    final w = ObbTest.toneWav8(seconds: 1);
    final d = ByteData.sublistView(w);
    expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
    expect(d.getUint32(16, Endian.little), 18);
    expect(d.getUint16(22, Endian.little), 1);
    expect(d.getUint32(24, Endian.little), 22050);
    expect(d.getUint16(34, Endian.little), 8);
    expect(String.fromCharCodes(w.sublist(38, 42)), 'fact');
    expect(String.fromCharCodes(w.sublist(50, 54)), 'data');
    expect(d.getUint32(54, Endian.little), 22050);
    expect(w.length, 58 + 22050);
    expect(d.getUint32(4, Endian.little), w.length - 8);
  });

  test('describeWavHeader reads the tone format', () {
    final t = ObbTest.toneWav8(seconds: 1);
    final d = ObbTest.describeWavHeader(t.sublist(0, 512), t.length);
    expect(d, contains('PCM mono 22050 Hz 8-bit'));
    expect(d, contains('fact(4)'));
    expect(ObbTest.describeWavHeader(Uint8List.fromList([0x49, 0x44, 0x33, 3]), 2048), startsWith('MP3'));
  });
}

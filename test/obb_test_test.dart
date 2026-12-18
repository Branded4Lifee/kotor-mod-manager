import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/obb_test.dart';
import 'package:kotor_mod_manager/src/mods/zip_append.dart';

void main() {
  test('adds stored files to a zip and skips names it already holds', () async {
    final dir = await Directory.systemTemp.createTemp('zipappend');
    final f = File('${dir.path}/t.zip');
    // An empty zip is just its end record.
    await f.writeAsBytes(Uint8List.fromList([0x50, 0x4b, 0x05, 0x06, ...List.filled(18, 0)]));
    final zip = ZipAppender(f.path);
    expect(await zip.add({'streammusic/04.wav': Uint8List.fromList([1, 2, 3])}), ['streammusic/04.wav']);
    expect(await zip.add({'STREAMMUSIC/04.WAV': Uint8List(1), 'movies/01a.bik': Uint8List.fromList([9, 9])}),
        ['movies/01a.bik']);
    final entries = await zip.entries();
    expect(entries.map((e) => e.name), ['streammusic/04.wav', 'movies/01a.bik']);
    expect(entries.every((e) => e.method == 0), isTrue);
    expect(entries.map((e) => e.size), [3, 2]);
    // Data sits right after each local header.
    final bytes = await f.readAsBytes();
    final nameLen = 'streammusic/04.wav'.length;
    expect(bytes.sublist(30 + nameLen, 33 + nameLen), [1, 2, 3]);
    if (Platform.environment['ZIP_KEEP'] != null) await f.copy(Platform.environment['ZIP_KEEP']!);
    await dir.delete(recursive: true);
  });

  test('crc32 matches the standard value', () {
    expect(ZipAppender.crc32('123456789'.codeUnits), 0xCBF43926);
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
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/patcher/formats/key_bif.dart';
import 'package:kotor_mod_manager/src/patcher/formats/lzma.dart';

Uint8List _f(String name) => File('test/fixtures/lzma/$name').readAsBytesSync();

void main() {
  final plain = _f('plain.bin');

  test('raw LZMA1 stream with a known size', () {
    expect(Lzma.decode(_f('raw.bin'), outSize: plain.length), plain);
  });

  test('raw LZMA1 stream up to its end marker', () {
    expect(Lzma.decode(_f('raw.bin')), plain);
  });

  test('.lzma layout with properties and size header', () {
    expect(Lzma.decodeWithHeader(_f('alone.bin'), sizeField: true), plain);
  });

  test('bad data is refused', () {
    expect(() => Lzma.decode(Uint8List.fromList(List.filled(64, 0x5a)), outSize: 100), throwsA(anything));
  });

  test('compressed BIF (.bzf) resources unpack, with or without a properties header', () {
    final bif = BifFile.read(_f('sample.bzf'), compressed: true);
    expect(bif.count, 2);
    expect(bif.resource(0), _f('sample_a.bin'));
    expect(bif.resource(1), _f('sample_b.bin'));
    expect(bif.resource(5), isNull);
  });
}

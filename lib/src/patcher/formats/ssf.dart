import 'dart:typed_data';

import 'binary.dart';

/// A creature sound set: a fixed list of StrRefs, one per sound slot.
/// -1 (0xFFFFFFFF) means the slot is empty.
class Ssf {
  Ssf(List<int> slots) : slots = List.of(slots);

  final List<int> slots;

  static Ssf read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.type != 'SSF ') throw FormatException2('Not an SSF file');
    final r = ByteReader(bytes)..pos = 8;
    final tableStart = r.u32();
    r.pos = tableStart;
    final slots = <int>[];
    while (r.pos + 4 <= r.length) {
      slots.add(r.i32());
    }
    return Ssf(slots)..version = sig.version;
  }

  String version = 'V1.1';

  Uint8List write() {
    final w = ByteWriter()
      ..fixed('SSF ', 4)
      ..fixed(version, 4)
      ..u32(12);
    for (final s in slots) {
      w.i32(s);
    }
    return w.toBytes();
  }
}

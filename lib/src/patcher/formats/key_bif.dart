import 'dart:typed_data';

import 'binary.dart';
import 'res_type.dart';

/// Where one base-game resource lives: which BIF file, and its slot there.
class KeyEntry {
  KeyEntry(this.key, this.resId);
  final ResKey key;
  final int resId;
  int get bifIndex => resId >> 20;
  int get resIndex => resId & 0xfffff;
}

/// chitin.key: the index of the game's base resources and the BIF files
/// that hold them.
class KeyFile {
  KeyFile(this.bifs, this.entries);

  /// BIF file paths, relative to the game folder (backslashes turned into /).
  final List<String> bifs;
  final List<KeyEntry> entries;

  Iterable<KeyEntry> ofType(int type) => entries.where((e) => e.key.type == type);

  KeyEntry? find(ResKey key) {
    for (final e in entries) {
      if (e.key == key) return e;
    }
    return null;
  }

  static KeyFile read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.type != 'KEY ') throw FormatException2('Not a KEY file');
    final r = ByteReader(bytes)..pos = 8;
    final bifCount = r.u32(), keyCount = r.u32();
    final fileOff = r.u32(), keyOff = r.u32();
    final bifs = <String>[];
    for (var i = 0; i < bifCount; i++) {
      final f = ByteReader(bytes)..pos = fileOff + i * 12;
      f.u32(); // file size
      final nameOff = f.u32(), nameSize = f.u16();
      final raw = (ByteReader(bytes)..pos = nameOff).take(nameSize);
      final end = raw.indexOf(0);
      bifs.add(decodeText(end < 0 ? raw : raw.sublist(0, end)).replaceAll('\\', '/'));
    }
    final entries = <KeyEntry>[];
    for (var i = 0; i < keyCount; i++) {
      final k = ByteReader(bytes)..pos = keyOff + i * 22;
      final resref = k.fixed(16);
      final type = k.u16();
      entries.add(KeyEntry(ResKey(resref, type), k.u32()));
    }
    return KeyFile(bifs, entries);
  }
}

/// A BIF file: base-game resources packed by index.
class BifFile {
  BifFile(this._bytes, this._table);

  final Uint8List _bytes;
  final Map<int, ({int offset, int size, int type})> _table;

  int get count => _table.length;

  static BifFile read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.type != 'BIFF') throw FormatException2('Not a BIF file');
    final r = ByteReader(bytes)..pos = 8;
    final varCount = r.u32();
    r.u32(); // fixed resources, unused by the game
    final tableOff = r.u32();
    final table = <int, ({int offset, int size, int type})>{};
    for (var i = 0; i < varCount; i++) {
      final e = ByteReader(bytes)..pos = tableOff + i * 16;
      final id = e.u32();
      table[id & 0xfffff] = (offset: e.u32(), size: e.u32(), type: e.u32());
    }
    return BifFile(bytes, table);
  }

  /// The bytes of the resource at [resIndex], or null.
  Uint8List? resource(int resIndex) {
    final e = _table[resIndex];
    if (e == null) return null;
    return (ByteReader(_bytes)..pos = e.offset).take(e.size);
  }
}

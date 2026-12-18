import 'dart:typed_data';

import 'binary.dart';
import 'lzma.dart';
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

/// A BIF file: base-game resources packed by index. The Android and iOS
/// ports ship them as .bzf files: the same layout, but each resource's
/// bytes are an LZMA stream ([compressed]).
class BifFile {
  BifFile(this._bytes, this._table, {this.compressed = false});

  final Uint8List _bytes;
  final Map<int, ({int offset, int size, int type, int end})> _table;
  final bool compressed;

  int get count => _table.length;

  static BifFile read(Uint8List bytes, {bool compressed = false}) {
    final sig = readSignature(bytes);
    if (sig.type != 'BIFF' && sig.type != 'BZF ') {
      throw FormatException2('Not a BIF file; it starts with ${hexHead(bytes)}');
    }
    final r = ByteReader(bytes)..pos = 8;
    final varCount = r.u32();
    r.u32(); // fixed resources, unused by the game
    final tableOff = r.u32();
    final rows = <({int id, int offset, int size, int type})>[];
    for (var i = 0; i < varCount; i++) {
      final e = ByteReader(bytes)..pos = tableOff + i * 16;
      rows.add((id: e.u32() & 0xfffff, offset: e.u32(), size: e.u32(), type: e.u32()));
    }
    // In a compressed BIF each resource runs up to the next one's start.
    final starts = {for (final row in rows) row.offset, tableOff, bytes.length}.toList()..sort();
    int endOf(int offset) => starts.firstWhere((s) => s > offset, orElse: () => bytes.length);
    final table = {
      for (final row in rows)
        row.id: (offset: row.offset, size: row.size, type: row.type, end: compressed ? endOf(row.offset) : row.offset + row.size),
    };
    return BifFile(bytes, table, compressed: compressed);
  }

  /// The bytes of the resource at [resIndex], or null.
  Uint8List? resource(int resIndex) {
    final e = _table[resIndex];
    if (e == null) return null;
    if (!compressed) return (ByteReader(_bytes)..pos = e.offset).take(e.size);
    if (e.end > _bytes.length || e.end <= e.offset) throw FormatException2('Resource $resIndex is outside the file');
    return unpack(Uint8List.sublistView(_bytes, e.offset, e.end), e.size);
  }

  /// Unpacks one compressed resource. The LZMA layout isn't documented by
  /// the port, so this tries the usual ones and keeps the first that gives
  /// exactly [size] bytes.
  static Uint8List unpack(Uint8List data, int size) {
    final tries = <Uint8List Function()>[
      () => Lzma.decodeWithHeader(data, outSize: size),
      () => Lzma.decodeWithHeader(data, outSize: size, sizeField: true),
      () => Lzma.decode(data, outSize: size),
      () => Lzma.decodeWithHeader(data),
      () => Lzma.decode(data),
    ];
    for (final t in tries) {
      try {
        final out = t();
        if (out.length == size || (out.isNotEmpty && size == data.length)) return out;
      } on Object {
        // try the next layout
      }
    }
    if (data.length == size) return data; // stored as is
    throw FormatException2('Couldn\'t unpack a ${data.length}-byte resource (expected $size bytes); it starts with ${hexHead(data)}');
  }
}

/// The first bytes of [bytes] as hex, for error notes.
String hexHead(Uint8List bytes, [int count = 16]) =>
    bytes.take(count).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');

import 'dart:typed_data';

import 'binary.dart';
import 'res_type.dart';

/// A resource stored in an archive.
class ArchiveEntry {
  ArchiveEntry(this.key, this.data);
  final ResKey key;
  Uint8List data;
}

/// ERF V1.0 archives: .mod modules, .erf, .sav and .hak files.
class Erf {
  Erf({this.fileType = 'MOD ', List<ArchiveEntry>? entries, Map<int, String>? descriptions})
      : entries = entries ?? [],
        descriptions = descriptions ?? {};

  /// `MOD `, `ERF `, `SAV ` or `HAK `.
  String fileType;
  final List<ArchiveEntry> entries;

  /// Localized descriptions by language id.
  final Map<int, String> descriptions;
  int descriptionStrRef = -1;
  int buildYear = 0;
  int buildDay = 0;

  static const _headerSize = 160;

  ArchiveEntry? find(ResKey key) {
    for (final e in entries) {
      if (e.key == key) return e;
    }
    return null;
  }

  /// Adds or replaces a resource.
  void put(ResKey key, Uint8List data) {
    final e = find(key);
    if (e == null) {
      entries.add(ArchiveEntry(key, data));
    } else {
      e.data = data;
    }
  }

  bool remove(ResKey key) {
    final before = entries.length;
    entries.removeWhere((e) => e.key == key);
    return entries.length != before;
  }

  static Erf read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.version != 'V1.0') throw FormatException2('Not an ERF V1.0 file');
    final r = ByteReader(bytes)..pos = 8;
    final langCount = r.u32();
    r.u32(); // size of the localized strings
    final count = r.u32();
    final locOff = r.u32();
    final keyOff = r.u32();
    final resOff = r.u32();
    final out = Erf(fileType: sig.type)
      ..buildYear = r.u32()
      ..buildDay = r.u32()
      ..descriptionStrRef = r.i32();
    r.pos = locOff;
    for (var i = 0; i < langCount; i++) {
      final id = r.u32();
      out.descriptions[id] = decodeText(r.take(r.u32()));
    }
    for (var i = 0; i < count; i++) {
      final k = ByteReader(bytes)..pos = keyOff + i * 24;
      final resref = k.fixed(16);
      k.u32(); // resource id
      final type = k.u16();
      final v = ByteReader(bytes)..pos = resOff + i * 8;
      final off = v.u32(), size = v.u32();
      out.entries.add(ArchiveEntry(ResKey(resref, type), (ByteReader(bytes)..pos = off).take(size)));
    }
    return out;
  }

  Uint8List write() {
    final loc = ByteWriter();
    for (final e in descriptions.entries) {
      final raw = encodeText(e.value);
      loc
        ..u32(e.key)
        ..u32(raw.length)
        ..bytes(raw);
    }
    final locOff = _headerSize;
    final keyOff = locOff + loc.length;
    final resOff = keyOff + entries.length * 24;
    var dataOff = resOff + entries.length * 8;
    final w = ByteWriter()
      ..fixed(fileType, 4)
      ..text('V1.0')
      ..u32(descriptions.length)
      ..u32(loc.length)
      ..u32(entries.length)
      ..u32(locOff)
      ..u32(keyOff)
      ..u32(resOff)
      ..u32(buildYear)
      ..u32(buildDay)
      ..i32(descriptionStrRef)
      ..zeros(116)
      ..bytes(loc.toBytes());
    for (var i = 0; i < entries.length; i++) {
      w
        ..fixed(entries[i].key.resref, 16)
        ..u32(i)
        ..u16(entries[i].key.type)
        ..u16(0);
    }
    for (final e in entries) {
      w
        ..u32(dataOff)
        ..u32(e.data.length);
      dataOff += e.data.length;
    }
    for (final e in entries) {
      w.bytes(e.data);
    }
    return w.toBytes();
  }
}

/// RIM V1.0 archives (module .rim files).
class Rim {
  Rim([List<ArchiveEntry>? entries]) : entries = entries ?? [];

  final List<ArchiveEntry> entries;

  static const _headerSize = 120;

  ArchiveEntry? find(ResKey key) {
    for (final e in entries) {
      if (e.key == key) return e;
    }
    return null;
  }

  static Rim read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.type != 'RIM ' || sig.version != 'V1.0') throw FormatException2('Not a RIM V1.0 file');
    final r = ByteReader(bytes)..pos = 12;
    final count = r.u32();
    var keyOff = r.u32();
    if (keyOff == 0) keyOff = _headerSize;
    final out = Rim();
    for (var i = 0; i < count; i++) {
      final k = ByteReader(bytes)..pos = keyOff + i * 32;
      final resref = k.fixed(16);
      final type = k.u32();
      k.u32(); // resource id
      final off = k.u32(), size = k.u32();
      out.entries.add(ArchiveEntry(ResKey(resref, type), (ByteReader(bytes)..pos = off).take(size)));
    }
    return out;
  }

  Uint8List write() {
    var dataOff = _headerSize + entries.length * 32;
    final w = ByteWriter()
      ..text('RIM V1.0')
      ..u32(0)
      ..u32(entries.length)
      ..u32(_headerSize)
      ..zeros(_headerSize - 20);
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      w
        ..fixed(e.key.resref, 16)
        ..u32(e.key.type)
        ..u32(i)
        ..u32(dataOff)
        ..u32(e.data.length);
      dataOff += e.data.length;
    }
    for (final e in entries) {
      w.bytes(e.data);
    }
    return w.toBytes();
  }
}

/// The resources of a module archive, either a RIM or an ERF/MOD.
Map<ResKey, Uint8List> readModuleArchive(Uint8List bytes) {
  final sig = readSignature(bytes);
  final entries = sig.type == 'RIM ' ? Rim.read(bytes).entries : Erf.read(bytes).entries;
  return {for (final e in entries) e.key: e.data};
}

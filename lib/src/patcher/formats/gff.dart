import 'dart:typed_data';

import 'binary.dart';

/// Field types in a GFF V3.2 file.
enum GffType {
  byte(0),
  char(1),
  word(2),
  short(3),
  dword(4),
  int32(5),
  dword64(6),
  int64(7),
  float(8),
  double_(9),
  string(10),
  resref(11),
  locString(12),
  binary(13),
  struct(14),
  list(15),
  orientation(16),
  vector(17),
  strRef(18);

  const GffType(this.id);
  final int id;

  static GffType byId(int id) {
    for (final t in values) {
      if (t.id == id) return t;
    }
    throw FormatException2('Unknown GFF field type $id');
  }

  /// Types whose value fits in the field's own four bytes.
  bool get inline => id <= 5 || id == 8;
}

/// Text in several languages plus an optional StrRef into dialog.tlk.
/// Keys of [strings] are language * 2 + gender (0 male, 1 female).
class LocString {
  LocString({this.strRef = -1, Map<int, String>? strings}) : strings = strings ?? {};

  int strRef;
  final Map<int, String> strings;

  LocString copy() => LocString(strRef: strRef, strings: Map.of(strings));

  @override
  bool operator ==(Object other) =>
      other is LocString &&
      other.strRef == strRef &&
      other.strings.length == strings.length &&
      strings.entries.every((e) => other.strings[e.key] == e.value);

  @override
  int get hashCode => Object.hash(strRef, strings.length);
}

class GffField {
  GffField(this.label, this.type, this.value);

  String label;
  GffType type;

  /// int for whole-number types and StrRef, double for float/double,
  /// String for string and resref, [LocString], [Uint8List] for binary,
  /// [GffStruct] for struct, a list of [GffStruct] for list, a list of doubles for
  /// orientation (4) and vector (3).
  Object value;
}

class GffStruct {
  GffStruct([this.type = 0, List<GffField>? fields]) : fields = fields ?? [];

  int type;
  final List<GffField> fields;

  GffField? field(String label) {
    for (final f in fields) {
      if (f.label == label) return f;
    }
    return null;
  }

  Object? operator [](String label) => field(label)?.value;

  /// Sets a field, adding it when missing.
  void set(String label, GffType type, Object value) {
    final f = field(label);
    if (f == null) {
      fields.add(GffField(label, type, value));
    } else {
      f
        ..type = type
        ..value = value;
    }
  }

  /// Follows a backslash path such as `ItemList\0\InventoryRes`, where a
  /// number picks an entry of a list. Returns the field at the end.
  GffField? resolve(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).toList();
    GffStruct cur = this;
    for (var i = 0; i < parts.length; i++) {
      final f = cur.field(parts[i]);
      if (f == null) return null;
      if (i == parts.length - 1) return f;
      if (f.type == GffType.struct) {
        cur = f.value as GffStruct;
      } else if (f.type == GffType.list) {
        final idx = int.tryParse(parts[++i]);
        final list = f.value as List<GffStruct>;
        if (idx == null || idx < 0 || idx >= list.length) return null;
        if (i == parts.length - 1) return null;
        cur = list[idx];
      } else {
        return null;
      }
    }
    return null;
  }
}

/// A GFF V3.2 file: the generic format behind .uti, .utc, .dlg, .are, .git,
/// .ifo, .jrl and other game data.
class Gff {
  Gff(this.fileType, this.root);

  /// Four-character file type, such as `UTI `.
  String fileType;
  GffStruct root;

  static const _headerSize = 56;

  static Gff read(Uint8List bytes) {
    final sig = readSignature(bytes);
    if (sig.version != 'V3.2') throw FormatException2('Not a GFF V3.2 file');
    final r = ByteReader(bytes)..pos = 8;
    final structOff = r.u32(), structCount = r.u32();
    final fieldOff = r.u32(), fieldCount = r.u32();
    final labelOff = r.u32(), labelCount = r.u32();
    final dataOff = r.u32();
    r.u32();
    final fieldIdxOff = r.u32();
    r.u32();
    final listIdxOff = r.u32();
    r.u32();

    final labels = [for (var i = 0; i < labelCount; i++) (ByteReader(bytes)..pos = labelOff + i * 16).fixed(16)];

    late GffField Function(int index, int depth) readField;

    GffStruct readStruct(int index, int depth) {
      if (index >= structCount) throw FormatException2('Bad struct index $index');
      if (depth > 64) throw FormatException2('GFF nests too deeply');
      final s = ByteReader(bytes)..pos = structOff + index * 12;
      final type = s.u32(), data = s.u32(), count = s.u32();
      final indices = count == 1
          ? [data]
          : [for (var i = 0; i < count; i++) (ByteReader(bytes)..pos = fieldIdxOff + data + i * 4).u32()];
      return GffStruct(type, [for (final fi in indices) readField(fi, depth)]);
    }

    readField = (int index, int depth) {
      if (index >= fieldCount) throw FormatException2('Bad field index $index');
      final f = ByteReader(bytes)..pos = fieldOff + index * 12;
      final type = GffType.byId(f.u32());
      final labelIndex = f.u32();
      final rawPos = f.pos;
      final data = f.u32();
      final label = labelIndex < labels.length ? labels[labelIndex] : '';
      final d = ByteReader(bytes)..pos = dataOff + data;
      final inl = ByteReader(bytes)..pos = rawPos;
      final Object value = switch (type) {
        GffType.byte => data & 0xff,
        GffType.char => (data & 0xff) >= 0x80 ? (data & 0xff) - 0x100 : data & 0xff,
        GffType.word => data & 0xffff,
        GffType.short => (data & 0xffff) >= 0x8000 ? (data & 0xffff) - 0x10000 : data & 0xffff,
        GffType.dword => data,
        GffType.int32 => inl.i32(),
        GffType.float => inl.f32(),
        GffType.dword64 || GffType.int64 => _read64(d, type == GffType.int64),
        GffType.double_ => ByteData.sublistView(d.take(8)).getFloat64(0, Endian.little),
        GffType.string => decodeText(d.take(d.u32())),
        GffType.resref => decodeText(d.take(d.u8())),
        GffType.locString => _readLoc(d),
        GffType.binary => d.take(d.u32()),
        GffType.struct => readStruct(data, depth + 1),
        GffType.list => _readList(bytes, listIdxOff + data, (i) => readStruct(i, depth + 1)),
        GffType.orientation => [d.f32(), d.f32(), d.f32(), d.f32()],
        GffType.vector => [d.f32(), d.f32(), d.f32()],
        GffType.strRef => _readStrRef(d),
      };
      return GffField(label, type, value);
    };

    if (structCount == 0) throw FormatException2('GFF has no root struct');
    return Gff(sig.type, readStruct(0, 0));
  }

  static int _read64(ByteReader d, bool signed) {
    final lo = d.u32(), hi = d.u32();
    final v = (hi << 32) | lo;
    return signed ? v.toSigned(64) : v;
  }

  static LocString _readLoc(ByteReader d) {
    d.u32(); // total size
    final strRef = d.i32();
    final count = d.u32();
    final out = LocString(strRef: strRef);
    for (var i = 0; i < count; i++) {
      final id = d.u32();
      out.strings[id] = decodeText(d.take(d.u32()));
    }
    return out;
  }

  static int _readStrRef(ByteReader d) {
    final size = d.u32();
    final v = d.i32();
    if (size > 4) d.take(size - 4);
    return v;
  }

  static List<GffStruct> _readList(Uint8List bytes, int at, GffStruct Function(int) read) {
    final r = ByteReader(bytes)..pos = at;
    final count = r.u32();
    final idx = [for (var i = 0; i < count; i++) r.u32()];
    return [for (final i in idx) read(i)];
  }

  // ---- writing ----

  Uint8List write() => _GffWriter().write(this);
}

class _GffWriter {
  final structs = <List<int>>[];
  final fields = <List<int>>[];
  final labels = <String>[];
  final labelIndex = <String, int>{};
  final data = ByteWriter();
  final fieldIdx = ByteWriter();
  final listIdx = ByteWriter();

  Uint8List write(Gff gff) {
    _struct(gff.root);
    final w = ByteWriter()
      ..fixed(gff.fileType, 4)
      ..text('V3.2');
    var off = Gff._headerSize;
    void section(int start, int count) => w
      ..u32(start)
      ..u32(count);
    final structBytes = structs.length * 12;
    final fieldBytes = fields.length * 12;
    final labelBytes = labels.length * 16;
    section(off, structs.length);
    off += structBytes;
    section(off, fields.length);
    off += fieldBytes;
    section(off, labels.length);
    off += labelBytes;
    section(off, data.length);
    off += data.length;
    section(off, fieldIdx.length);
    off += fieldIdx.length;
    section(off, listIdx.length);
    for (final s in structs) {
      s.forEach(w.u32);
    }
    for (final f in fields) {
      f.forEach(w.u32);
    }
    for (final l in labels) {
      w.fixed(l, 16);
    }
    w
      ..bytes(data.toBytes())
      ..bytes(fieldIdx.toBytes())
      ..bytes(listIdx.toBytes());
    return w.toBytes();
  }

  int _struct(GffStruct s) {
    final index = structs.length;
    structs.add(const []);
    final ids = [for (final f in s.fields) _field(f)];
    int value;
    if (ids.length == 1) {
      value = ids.first;
    } else if (ids.isEmpty) {
      value = 0xffffffff;
    } else {
      value = fieldIdx.length;
      ids.forEach(fieldIdx.u32);
    }
    structs[index] = [s.type, value, ids.length];
    return index;
  }

  int _label(String l) {
    if (l.length > 16) throw FormatException2('GFF label "$l" is longer than 16 characters');
    return labelIndex.putIfAbsent(l, () {
      labels.add(l);
      return labels.length - 1;
    });
  }

  int _field(GffField f) {
    final index = fields.length;
    fields.add(const []);
    final label = _label(f.label);
    final v = f.value;
    int value;
    switch (f.type) {
      case GffType.byte || GffType.char:
        value = (v as int) & 0xff;
      case GffType.word || GffType.short:
        value = (v as int) & 0xffff;
      case GffType.dword || GffType.int32:
        value = (v as int) & 0xffffffff;
      case GffType.float:
        final b = ByteData(4)..setFloat32(0, (v as num).toDouble(), Endian.little);
        value = b.getUint32(0, Endian.little);
      case GffType.struct:
        value = _struct(v as GffStruct);
      case GffType.list:
        final ids = [for (final s in v as List<GffStruct>) _struct(s)];
        value = listIdx.length;
        listIdx.u32(ids.length);
        ids.forEach(listIdx.u32);
      default:
        value = data.length;
        _complex(f.type, v);
    }
    fields[index] = [f.type.id, label, value];
    return index;
  }

  void _complex(GffType type, Object v) {
    switch (type) {
      case GffType.dword64 || GffType.int64:
        final n = v as int;
        data
          ..u32(n & 0xffffffff)
          ..u32((n >> 32) & 0xffffffff);
      case GffType.double_:
        data.bytes((ByteData(8)..setFloat64(0, (v as num).toDouble(), Endian.little)).buffer.asUint8List());
      case GffType.string:
        final raw = encodeText(v as String);
        data
          ..u32(raw.length)
          ..bytes(raw);
      case GffType.resref:
        final raw = encodeText(v as String);
        if (raw.length > 16) throw FormatException2('ResRef "$v" is longer than 16 characters');
        data
          ..u8(raw.length)
          ..bytes(raw);
      case GffType.locString:
        final loc = v as LocString;
        final body = ByteWriter()
          ..i32(loc.strRef)
          ..u32(loc.strings.length);
        for (final e in loc.strings.entries) {
          final raw = encodeText(e.value);
          body
            ..u32(e.key)
            ..u32(raw.length)
            ..bytes(raw);
        }
        data
          ..u32(body.length)
          ..bytes(body.toBytes());
      case GffType.binary:
        final raw = v as Uint8List;
        data
          ..u32(raw.length)
          ..bytes(raw);
      case GffType.orientation || GffType.vector:
        for (final x in v as List<double>) {
          data.f32(x);
        }
      case GffType.strRef:
        data
          ..u32(4)
          ..i32(v as int);
      default:
        throw StateError('Not a complex type: $type');
    }
  }
}

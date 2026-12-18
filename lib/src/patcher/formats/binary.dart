import 'dart:convert';
import 'dart:typed_data';

/// Thrown when a game file doesn't match the format it claims to be.
class FormatException2 implements Exception {
  FormatException2(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Text in KOTOR files is single-byte (Windows-1252). Latin-1 covers it for
/// reading; characters outside it are written as '?'.
String decodeText(List<int> bytes) => latin1.decode(bytes, allowInvalid: true);

Uint8List encodeText(String text) =>
    Uint8List.fromList([for (final c in text.codeUnits) c <= 0xff ? c : 0x3f]);

/// Little-endian reader over a byte buffer.
class ByteReader {
  ByteReader(Uint8List bytes)
      : _bytes = bytes,
        _data = ByteData.sublistView(bytes);

  final Uint8List _bytes;
  final ByteData _data;
  int pos = 0;

  int get length => _bytes.length;
  Uint8List get bytes => _bytes;

  void _need(int n) {
    if (pos < 0 || pos + n > _bytes.length) {
      throw FormatException2('File ends early (wanted $n bytes at $pos of ${_bytes.length})');
    }
  }

  int u8() {
    _need(1);
    return _bytes[pos++];
  }

  int u16() {
    _need(2);
    final v = _data.getUint16(pos, Endian.little);
    pos += 2;
    return v;
  }

  int u32() {
    _need(4);
    final v = _data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i32() {
    _need(4);
    final v = _data.getInt32(pos, Endian.little);
    pos += 4;
    return v;
  }

  double f32() {
    _need(4);
    final v = _data.getFloat32(pos, Endian.little);
    pos += 4;
    return v;
  }

  Uint8List take(int n) {
    _need(n);
    final out = Uint8List.fromList(_bytes.sublist(pos, pos + n));
    pos += n;
    return out;
  }

  /// A fixed-width text field, cut at the first zero byte.
  String fixed(int n) {
    final raw = take(n);
    final end = raw.indexOf(0);
    return decodeText(end < 0 ? raw : raw.sublist(0, end));
  }

  /// Text up to (not including) [terminator]; the terminator is consumed.
  String until(int terminator) {
    final start = pos;
    while (pos < _bytes.length && _bytes[pos] != terminator) {
      pos++;
    }
    if (pos >= _bytes.length) throw FormatException2('Missing text terminator');
    final s = decodeText(_bytes.sublist(start, pos));
    pos++;
    return s;
  }

  ByteReader at(int offset) => this..pos = offset;
}

/// Little-endian writer that grows as needed.
class ByteWriter {
  final BytesBuilder _b = BytesBuilder(copy: false);
  final ByteData _scratch = ByteData(8);

  int get length => _b.length;

  void u8(int v) => _b.addByte(v & 0xff);

  void u16(int v) {
    _scratch.setUint16(0, v, Endian.little);
    _b.add(_scratch.buffer.asUint8List(0, 2).toList());
  }

  void u32(int v) {
    _scratch.setUint32(0, v & 0xffffffff, Endian.little);
    _b.add(_scratch.buffer.asUint8List(0, 4).toList());
  }

  void i32(int v) {
    _scratch.setInt32(0, v, Endian.little);
    _b.add(_scratch.buffer.asUint8List(0, 4).toList());
  }

  void f32(double v) {
    _scratch.setFloat32(0, v, Endian.little);
    _b.add(_scratch.buffer.asUint8List(0, 4).toList());
  }

  void bytes(List<int> v) => _b.add(v);

  void text(String s) => _b.add(encodeText(s));

  /// Text padded with zeros (or cut) to exactly [n] bytes.
  void fixed(String s, int n) {
    final raw = encodeText(s);
    final out = Uint8List(n)..setRange(0, raw.length < n ? raw.length : n, raw);
    _b.add(out);
  }

  void zeros(int n) => _b.add(Uint8List(n));

  Uint8List toBytes() => _b.toBytes();
}

/// The four-byte type and version at the start of most KOTOR files.
({String type, String version}) readSignature(Uint8List bytes) {
  if (bytes.length < 8) throw FormatException2('File is too small');
  return (type: decodeText(bytes.sublist(0, 4)), version: decodeText(bytes.sublist(4, 8)));
}

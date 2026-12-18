import 'dart:io';
import 'dart:typed_data';

/// One file already in a zip, as its central directory lists it.
class ZipEntryInfo {
  ZipEntryInfo(this.name, this.method, this.size);
  final String name;

  /// 0 means stored (not compressed), 8 means deflated.
  final int method;
  final int size;
}

/// Adds stored (uncompressed) files to the end of an existing zip, such as a
/// copy of the game's OBB, without rewriting what's already there. The new
/// files' data goes where the old central directory was, then the old
/// directory is written again with the new entries after it.
///
/// Files whose name the zip already holds are left out, so the zip never
/// lists one name twice.
class ZipAppender {
  ZipAppender(this.path);

  final String path;

  static const _eocdSig = 0x06054b50;
  static const _cdSig = 0x02014b50;
  static const _localSig = 0x04034b50;

  /// The files the zip holds now.
  Future<List<ZipEntryInfo>> entries() async {
    final raf = await File(path).open();
    try {
      final end = await _readEnd(raf);
      await raf.setPosition(end.cdOffset);
      return _parseDirectory(await raf.read(end.cdSize), end.count);
    } finally {
      await raf.close();
    }
  }

  /// Adds [files] (name in the zip to bytes). Returns the names added.
  Future<List<String>> add(Map<String, Uint8List> files) async {
    final raf = await File(path).open(mode: FileMode.append);
    try {
      final end = await _readEnd(raf);
      await raf.setPosition(end.cdOffset);
      final oldDir = await raf.read(end.cdSize);
      final have = {for (final e in _parseDirectory(oldDir, end.count)) e.name.toLowerCase()};

      final newDir = BytesBuilder(copy: false);
      final added = <String>[];
      var at = end.cdOffset;
      await raf.setPosition(at);
      for (final entry in files.entries) {
        if (have.contains(entry.key.toLowerCase())) continue;
        final name = Uint8List.fromList(entry.key.codeUnits);
        final data = entry.value;
        final crc = crc32(data);
        final local = ByteData(30);
        local.setUint32(0, _localSig, Endian.little);
        local.setUint16(4, 10, Endian.little);
        local.setUint16(6, 0, Endian.little);
        local.setUint16(8, 0, Endian.little);
        local.setUint16(10, _dosTime, Endian.little);
        local.setUint16(12, _dosDate, Endian.little);
        local.setUint32(14, crc, Endian.little);
        local.setUint32(18, data.length, Endian.little);
        local.setUint32(22, data.length, Endian.little);
        local.setUint16(26, name.length, Endian.little);
        local.setUint16(28, 0, Endian.little);
        await raf.writeFrom(local.buffer.asUint8List());
        await raf.writeFrom(name);
        await raf.writeFrom(data);

        final dir = ByteData(46);
        dir.setUint32(0, _cdSig, Endian.little);
        dir.setUint16(4, 20, Endian.little);
        dir.setUint16(6, 10, Endian.little);
        dir.setUint16(8, 0, Endian.little);
        dir.setUint16(10, 0, Endian.little);
        dir.setUint16(12, _dosTime, Endian.little);
        dir.setUint16(14, _dosDate, Endian.little);
        dir.setUint32(16, crc, Endian.little);
        dir.setUint32(20, data.length, Endian.little);
        dir.setUint32(24, data.length, Endian.little);
        dir.setUint16(28, name.length, Endian.little);
        dir.setUint32(42, at, Endian.little);
        newDir
          ..add(dir.buffer.asUint8List())
          ..add(name);
        at += 30 + name.length + data.length;
        if (at > 0xFFFFFFFF) throw const FileSystemException('The zip would grow past 4 GB');
        added.add(entry.key);
        have.add(entry.key.toLowerCase());
      }

      final extra = newDir.takeBytes();
      final count = end.count + added.length;
      if (count > 0xFFFF) throw const FileSystemException('Too many files for this zip');
      await raf.writeFrom(oldDir);
      await raf.writeFrom(extra);
      final eocd = ByteData(22);
      eocd.setUint32(0, _eocdSig, Endian.little);
      eocd.setUint16(8, count, Endian.little);
      eocd.setUint16(10, count, Endian.little);
      eocd.setUint32(12, oldDir.length + extra.length, Endian.little);
      eocd.setUint32(16, at, Endian.little);
      eocd.setUint16(20, end.comment.length, Endian.little);
      await raf.writeFrom(eocd.buffer.asUint8List());
      await raf.writeFrom(end.comment);
      await raf.truncate(await raf.position());
      return added;
    } finally {
      await raf.close();
    }
  }

  // 2026-01-01 00:00.
  static const _dosTime = 0;
  static const _dosDate = ((2026 - 1980) << 9) | (1 << 5) | 1;

  static Future<({int count, int cdSize, int cdOffset, Uint8List comment})> _readEnd(RandomAccessFile raf) async {
    final length = await raf.length();
    final tail = length < 65557 ? length : 65557;
    await raf.setPosition(length - tail);
    final bytes = await raf.read(tail);
    final data = ByteData.sublistView(bytes);
    for (var i = bytes.length - 22; i >= 0; i--) {
      if (data.getUint32(i, Endian.little) != _eocdSig) continue;
      final commentLength = data.getUint16(i + 20, Endian.little);
      if (i + 22 + commentLength != bytes.length) continue;
      final count = data.getUint16(i + 10, Endian.little);
      final cdSize = data.getUint32(i + 12, Endian.little);
      final cdOffset = data.getUint32(i + 16, Endian.little);
      if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
        throw const FileSystemException('This zip uses the large-zip format, which this tool can\'t change');
      }
      if (cdOffset + cdSize != length - tail + i) {
        throw const FileSystemException('This zip has extra data after its file list');
      }
      return (count: count, cdSize: cdSize, cdOffset: cdOffset, comment: Uint8List.fromList(bytes.sublist(i + 22)));
    }
    throw const FileSystemException('Not a zip file');
  }

  static List<ZipEntryInfo> _parseDirectory(Uint8List dir, int count) {
    final data = ByteData.sublistView(dir);
    final out = <ZipEntryInfo>[];
    var p = 0;
    for (var i = 0; i < count && p + 46 <= dir.length; i++) {
      if (data.getUint32(p, Endian.little) != _cdSig) throw const FileSystemException('Broken zip file list');
      final method = data.getUint16(p + 10, Endian.little);
      final size = data.getUint32(p + 24, Endian.little);
      final nameLength = data.getUint16(p + 28, Endian.little);
      final extraLength = data.getUint16(p + 30, Endian.little);
      final commentLength = data.getUint16(p + 32, Endian.little);
      final name = String.fromCharCodes(dir.sublist(p + 46, p + 46 + nameLength));
      out.add(ZipEntryInfo(name, method, size));
      p += 46 + nameLength + extraLength + commentLength;
    }
    return out;
  }

  static final _table = () {
    final t = Uint32List(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
      }
      t[n] = c;
    }
    return t;
  }();

  static int crc32(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c = _table[(c ^ b) & 0xFF] ^ (c >> 8);
    }
    return c ^ 0xFFFFFFFF;
  }
}

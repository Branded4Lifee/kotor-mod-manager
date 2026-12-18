import 'dart:io';
import 'dart:typed_data';

/// One file in a zip, as its central directory lists it.
class ZipEntryInfo {
  ZipEntryInfo(this.name, this.method, this.size, this.compressedSize, this.flags, this.localOffset, this.dirRecord);
  final String name;

  /// 0 means stored (not compressed), 8 means deflated.
  final int method;
  final int size;
  final int compressedSize;
  final int flags;
  final int localOffset;

  /// The entry's whole central directory record, as read.
  final Uint8List dirRecord;
}

/// Writes a new copy of a zip, such as the game's patch OBB, with some files
/// replaced or added. Files that stay are copied byte for byte, compressed or
/// not; new and replacing files are stored uncompressed. Names match without
/// regard to case, so a replacement takes the old file's place.
class ZipRebuilder {
  static const _eocdSig = 0x06054b50;
  static const _cdSig = 0x02014b50;
  static const _localSig = 0x04034b50;
  static const _descriptorSig = 0x08074b50;
  static const _chunk = 1 << 20;

  /// The files [path] holds.
  static Future<List<ZipEntryInfo>> entries(String path) async {
    final raf = await File(path).open();
    try {
      return (await _directory(raf)).entries;
    } finally {
      await raf.close();
    }
  }

  /// Writes [dest]: everything in [src] except the names in [files], then
  /// [files] (name in the zip to its bytes as a [Uint8List], or a [File] to
  /// read them from). Returns the names that replaced a file already in
  /// [src].
  static Future<List<String>> rebuild(String src, String dest, Map<String, Object> files) async {
    final replacing = {for (final n in files.keys) n.toLowerCase()};
    final input = await File(src).open();
    final output = await File(dest).open(mode: FileMode.write);
    final replaced = <String>[];
    try {
      final dir = await _directory(input);
      final newDir = BytesBuilder(copy: false);
      var at = 0;
      var count = 0;
      for (final e in dir.entries) {
        if (replacing.contains(e.name.toLowerCase())) {
          replaced.add(e.name);
          continue;
        }
        await input.setPosition(e.localOffset);
        final head = ByteData.sublistView(await input.read(30));
        if (head.getUint32(0, Endian.little) != _localSig) {
          throw FileSystemException('Broken zip entry', e.name);
        }
        var length = 30 + head.getUint16(26, Endian.little) + head.getUint16(28, Endian.little) + e.compressedSize;
        if (e.flags & 8 != 0) {
          await input.setPosition(e.localOffset + length);
          final d = ByteData.sublistView(await input.read(4));
          length += d.getUint32(0, Endian.little) == _descriptorSig ? 16 : 12;
        }
        await input.setPosition(e.localOffset);
        var left = length;
        while (left > 0) {
          final part = await input.read(left < _chunk ? left : _chunk);
          if (part.isEmpty) throw FileSystemException('The zip ends early', e.name);
          await output.writeFrom(part);
          left -= part.length;
        }
        final record = Uint8List.fromList(e.dirRecord);
        ByteData.sublistView(record).setUint32(42, at, Endian.little);
        newDir.add(record);
        at += length;
        count++;
        _checkSize(at);
      }
      for (final f in files.entries) {
        final name = Uint8List.fromList(f.key.codeUnits);
        final source = f.value;
        final int size;
        final int crc;
        if (source is Uint8List) {
          size = source.length;
          crc = crc32(source);
        } else if (source is File) {
          size = await source.length();
          crc = await _fileCrc(source);
        } else {
          throw ArgumentError('Not bytes or a file: ${f.key}');
        }
        await output.writeFrom(_header(_localSig, 30, name.length, size, crc));
        await output.writeFrom(name);
        if (source is Uint8List) {
          await output.writeFrom(source);
        } else {
          final copied = await (source as File).openRead().fold<int>(0, (n, part) {
            output.writeFromSync(part);
            return n + part.length;
          });
          if (copied != size) throw FileSystemException('The file changed while it was copied', source.path);
        }
        final record = _header(_cdSig, 46, name.length, size, crc);
        ByteData.sublistView(record).setUint32(42, at, Endian.little);
        newDir
          ..add(record)
          ..add(name);
        at += 30 + name.length + size;
        count++;
        _checkSize(at);
      }
      if (count > 0xFFFF) throw const FileSystemException('Too many files for this zip');
      final dirBytes = newDir.takeBytes();
      await output.writeFrom(dirBytes);
      final eocd = ByteData(22);
      eocd.setUint32(0, _eocdSig, Endian.little);
      eocd.setUint16(8, count, Endian.little);
      eocd.setUint16(10, count, Endian.little);
      eocd.setUint32(12, dirBytes.length, Endian.little);
      eocd.setUint32(16, at, Endian.little);
      eocd.setUint16(20, dir.comment.length, Endian.little);
      await output.writeFrom(eocd.buffer.asUint8List());
      await output.writeFrom(dir.comment);
    } finally {
      await input.close();
      await output.close();
    }
    return replaced;
  }

  /// Where a zip's file list starts and how big it is, read from the last
  /// bytes of the zip ([end], which must hold the end record), and the file
  /// size [length].
  static ({int cdOffset, int cdSize, int count, int commentAt}) endRecord(Uint8List end, int length) {
    final data = ByteData.sublistView(end);
    for (var i = end.length - 22; i >= 0; i--) {
      if (data.getUint32(i, Endian.little) != _eocdSig) continue;
      final commentLength = data.getUint16(i + 20, Endian.little);
      if (i + 22 + commentLength != end.length) continue;
      final count = data.getUint16(i + 10, Endian.little);
      final cdSize = data.getUint32(i + 12, Endian.little);
      final cdOffset = data.getUint32(i + 16, Endian.little);
      if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
        throw const FileSystemException('This zip uses the large-zip format, which this tool can\'t change');
      }
      return (cdOffset: cdOffset, cdSize: cdSize, count: count, commentAt: i + 22);
    }
    throw const FileSystemException('Not a zip file');
  }

  /// Changes a big zip without copying it: [tail] is the zip's original
  /// bytes from its file list ([cdOffset]) to the end. Writes to [out] what
  /// goes at [cdOffset] instead: [files] (stored), then the file list with
  /// those names pointing at the new copies and every other file where it
  /// was, then the end record. The old copies stay in the zip, unlisted.
  /// Putting [tail] back at [cdOffset] gives the original zip again.
  static Future<void> appendFiles(Uint8List tail, int cdOffset, Map<String, Object> files, String out) async {
    final end = endRecord(tail, cdOffset + tail.length);
    if (end.cdOffset != cdOffset) throw const FileSystemException('The kept file list doesn\'t match the zip');
    final old = _parse(Uint8List.sublistView(tail, 0, end.cdSize), end.count);
    final comment = Uint8List.sublistView(tail, end.commentAt);
    final replacing = {for (final n in files.keys) n.toLowerCase()};
    final output = await File(out).open(mode: FileMode.write);
    try {
      final newDir = BytesBuilder(copy: false);
      var count = 0;
      for (final e in old) {
        if (replacing.contains(e.name.toLowerCase())) continue;
        newDir.add(e.dirRecord);
        count++;
      }
      var at = cdOffset;
      for (final f in files.entries) {
        final name = Uint8List.fromList(f.key.codeUnits);
        final source = f.value;
        final Uint8List bytes = source is Uint8List
            ? source
            : source is File
                ? await source.readAsBytes()
                : throw ArgumentError('Not bytes or a file: ${f.key}');
        final crc = crc32(bytes);
        await output.writeFrom(_header(_localSig, 30, name.length, bytes.length, crc));
        await output.writeFrom(name);
        await output.writeFrom(bytes);
        final record = _header(_cdSig, 46, name.length, bytes.length, crc);
        ByteData.sublistView(record).setUint32(42, at, Endian.little);
        newDir
          ..add(record)
          ..add(name);
        at += 30 + name.length + bytes.length;
        count++;
        _checkSize(at);
      }
      if (count > 0xFFFF) throw const FileSystemException('Too many files for this zip');
      final dirBytes = newDir.takeBytes();
      await output.writeFrom(dirBytes);
      _checkSize(at + dirBytes.length);
      final eocd = ByteData(22);
      eocd.setUint32(0, _eocdSig, Endian.little);
      eocd.setUint16(8, count, Endian.little);
      eocd.setUint16(10, count, Endian.little);
      eocd.setUint32(12, dirBytes.length, Endian.little);
      eocd.setUint32(16, at, Endian.little);
      eocd.setUint16(20, comment.length, Endian.little);
      await output.writeFrom(eocd.buffer.asUint8List());
      await output.writeFrom(comment);
    } finally {
      await output.close();
    }
  }

  static void _checkSize(int at) {
    if (at > 0xFFFFFFFF) throw const FileSystemException('The zip would grow past 4 GB');
  }

  // 2026-01-01 00:00.
  static const _dosDate = ((2026 - 1980) << 9) | (1 << 5) | 1;

  /// A local header (30 bytes) or central directory record (46 bytes) for a
  /// stored file, without the name.
  static Uint8List _header(int sig, int length, int nameLength, int size, int crc) {
    final d = ByteData(length);
    final central = length == 46;
    var p = 0;
    d.setUint32(p, sig, Endian.little);
    p += 4;
    if (central) {
      d.setUint16(p, 20, Endian.little);
      p += 2;
    }
    d.setUint16(p, 10, Endian.little); // version needed
    d.setUint16(p + 2, 0, Endian.little); // flags
    d.setUint16(p + 4, 0, Endian.little); // stored
    d.setUint16(p + 6, 0, Endian.little); // time
    d.setUint16(p + 8, _dosDate, Endian.little);
    d.setUint32(p + 10, crc, Endian.little);
    d.setUint32(p + 14, size, Endian.little);
    d.setUint32(p + 18, size, Endian.little);
    d.setUint16(p + 22, nameLength, Endian.little);
    return d.buffer.asUint8List();
  }

  static Future<({List<ZipEntryInfo> entries, Uint8List comment})> _directory(RandomAccessFile raf) async {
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
      await raf.setPosition(cdOffset);
      final dir = await raf.read(cdSize);
      return (entries: _parse(dir, count), comment: Uint8List.fromList(bytes.sublist(i + 22)));
    }
    throw const FileSystemException('Not a zip file');
  }

  static List<ZipEntryInfo> _parse(Uint8List dir, int count) {
    final data = ByteData.sublistView(dir);
    final out = <ZipEntryInfo>[];
    var p = 0;
    for (var i = 0; i < count; i++) {
      if (p + 46 > dir.length || data.getUint32(p, Endian.little) != _cdSig) {
        throw const FileSystemException('Broken zip file list');
      }
      final flags = data.getUint16(p + 8, Endian.little);
      final method = data.getUint16(p + 10, Endian.little);
      final compressed = data.getUint32(p + 20, Endian.little);
      final size = data.getUint32(p + 24, Endian.little);
      final nameLength = data.getUint16(p + 28, Endian.little);
      final extraLength = data.getUint16(p + 30, Endian.little);
      final commentLength = data.getUint16(p + 32, Endian.little);
      final offset = data.getUint32(p + 42, Endian.little);
      final end = p + 46 + nameLength + extraLength + commentLength;
      final name = String.fromCharCodes(dir.sublist(p + 46, p + 46 + nameLength));
      out.add(ZipEntryInfo(name, method, size, compressed, flags, offset, Uint8List.fromList(dir.sublist(p, end))));
      p = end;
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

  static int crc32(List<int> bytes, [int start = 0]) {
    var c = start ^ 0xFFFFFFFF;
    for (final b in bytes) {
      c = _table[(c ^ b) & 0xFF] ^ (c >> 8);
    }
    return c ^ 0xFFFFFFFF;
  }

  static Future<int> _fileCrc(File f) => f.openRead().fold<int>(0, (crc, part) => crc32(part, crc));
}

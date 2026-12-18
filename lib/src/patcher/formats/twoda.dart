import 'dart:typed_data';

import 'binary.dart';

/// A 2DA table: named columns, labelled rows, text cells. An empty cell is
/// `''` here; the text format writes it as `****`.
class TwoDA {
  TwoDA(List<String> columns, [List<String>? rowLabels, List<List<String>>? cells])
      : columns = List.of(columns),
        rowLabels = List.of(rowLabels ?? const []),
        cells = [for (final r in cells ?? const <List<String>>[]) List.of(r)] {
    if (this.rowLabels.length != this.cells.length) {
      throw ArgumentError('Row labels and rows differ in count');
    }
    for (final r in this.cells) {
      if (r.length != this.columns.length) throw ArgumentError('Row has ${r.length} cells, want ${this.columns.length}');
    }
  }

  final List<String> columns;
  final List<String> rowLabels;
  final List<List<String>> cells;

  int get rowCount => cells.length;

  /// Column index by name, ignoring case; -1 when missing.
  int columnIndex(String name) {
    final want = name.toLowerCase();
    for (var i = 0; i < columns.length; i++) {
      if (columns[i].toLowerCase() == want) return i;
    }
    return -1;
  }

  /// First row whose label equals [label]; -1 when missing.
  int rowIndexByLabel(String label) => rowLabels.indexOf(label);

  /// First row whose [column] cell equals [value]; -1 when missing.
  int findRow(String column, String value) {
    final c = columnIndex(column);
    if (c < 0) return -1;
    for (var r = 0; r < cells.length; r++) {
      if (cells[r][c] == value) return r;
    }
    return -1;
  }

  String get(int row, String column) {
    final c = columnIndex(column);
    if (c < 0) throw ArgumentError('No column "$column"');
    return cells[row][c];
  }

  void set(int row, String column, String value) {
    final c = columnIndex(column);
    if (c < 0) throw ArgumentError('No column "$column"');
    cells[row][c] = value;
  }

  /// Adds a row; cells not in [values] are empty. Returns its index.
  int addRow(String label, [Map<String, String> values = const {}]) {
    final row = List.filled(columns.length, '', growable: true);
    values.forEach((k, v) {
      final c = columnIndex(k);
      if (c < 0) throw ArgumentError('No column "$k"');
      row[c] = v;
    });
    rowLabels.add(label);
    cells.add(row);
    return cells.length - 1;
  }

  /// Adds a column filled with [fill]. Returns its index.
  int addColumn(String name, [String fill = '']) {
    if (columnIndex(name) >= 0) throw ArgumentError('Column "$name" exists');
    columns.add(name);
    for (final r in cells) {
      r.add(fill);
    }
    return columns.length - 1;
  }

  TwoDA copy() => TwoDA(columns, rowLabels, cells);

  // ---- reading ----

  /// Reads a binary (V2.b) or text (V2.0) 2DA.
  static TwoDA read(Uint8List bytes) {
    if (bytes.length < 8) throw FormatException2('Not a 2DA file');
    final sig = decodeText(bytes.sublist(0, 8));
    if (sig == '2DA V2.b') return _readBinary(bytes);
    if (sig == '2DA V2.0') return _readText(bytes);
    throw FormatException2('Not a 2DA file ("$sig")');
  }

  static TwoDA _readBinary(Uint8List bytes) {
    final r = ByteReader(bytes)..pos = 8;
    if (r.u8() != 0x0a) throw FormatException2('2DA header is missing its newline');
    final columns = <String>[];
    while (true) {
      if (r.pos >= r.length) throw FormatException2('2DA column list never ends');
      if (r.bytes[r.pos] == 0) {
        r.pos++;
        break;
      }
      columns.add(r.until(0x09));
    }
    final rowCount = r.u32();
    final labels = [for (var i = 0; i < rowCount; i++) r.until(0x09)];
    final offsets = [for (var i = 0; i < rowCount * columns.length; i++) r.u16()];
    r.u16(); // size of the text block
    final dataStart = r.pos;
    final cache = <int, String>{};
    String at(int off) => cache.putIfAbsent(off, () => (ByteReader(bytes)..pos = dataStart + off).until(0));
    final cells = [
      for (var row = 0; row < rowCount; row++)
        [for (var c = 0; c < columns.length; c++) at(offsets[row * columns.length + c])],
    ];
    return TwoDA(columns, labels, cells);
  }

  static TwoDA _readText(Uint8List bytes) {
    final lines = decodeText(bytes).replaceAll('\r', '').split('\n');
    // Line 1 is the signature, line 2 an optional default, line 3 the columns.
    var i = 1;
    while (i < lines.length && (lines[i].trim().isEmpty || lines[i].trim().toUpperCase().startsWith('DEFAULT'))) {
      i++;
    }
    if (i >= lines.length) throw FormatException2('2DA has no column line');
    final columns = _tokens(lines[i]);
    final labels = <String>[];
    final cells = <List<String>>[];
    for (final line in lines.skip(i + 1)) {
      if (line.trim().isEmpty) continue;
      final t = _tokens(line);
      final row = [for (var c = 0; c < columns.length; c++) c + 1 < t.length ? _cell(t[c + 1]) : ''];
      labels.add(t.first);
      cells.add(row);
    }
    return TwoDA(columns, labels, cells);
  }

  static String _cell(String t) => t == '****' ? '' : t;

  /// Splits on spaces and tabs; double quotes keep spaces in one cell.
  static List<String> _tokens(String line) {
    final out = <String>[];
    final b = StringBuffer();
    var quoted = false;
    var any = false;
    for (final ch in line.split('')) {
      if (ch == '"') {
        quoted = !quoted;
        any = true;
      } else if (!quoted && (ch == ' ' || ch == '\t')) {
        if (any) out.add(b.toString());
        b.clear();
        any = false;
      } else {
        b.write(ch);
        any = true;
      }
    }
    if (any) out.add(b.toString());
    return out;
  }

  // ---- writing ----

  /// Writes the binary V2.b form the game reads. Equal cell texts are stored once.
  Uint8List toBinary() {
    final w = ByteWriter()
      ..text('2DA V2.b')
      ..u8(0x0a);
    for (final c in columns) {
      w
        ..text(c)
        ..u8(0x09);
    }
    w
      ..u8(0)
      ..u32(rowCount);
    for (final l in rowLabels) {
      w
        ..text(l)
        ..u8(0x09);
    }
    final data = ByteWriter();
    final seen = <String, int>{};
    final offsets = <int>[];
    for (final row in cells) {
      for (final v in row) {
        offsets.add(seen.putIfAbsent(v, () {
          final off = data.length;
          data
            ..text(v)
            ..u8(0);
          return off;
        }));
      }
    }
    if (data.length > 0xffff) throw FormatException2('2DA text is too large for the binary format');
    for (final o in offsets) {
      w.u16(o);
    }
    w
      ..u16(data.length)
      ..bytes(data.toBytes());
    return w.toBytes();
  }

  /// Writes the text V2.0 form, handy for showing a table or for mods.
  String toText() {
    String q(String v) => v.isEmpty ? '****' : (v.contains(' ') || v.contains('\t') ? '"$v"' : v);
    final b = StringBuffer('2DA V2.0\n\n');
    b.writeln(['', ...columns.map(q)].join('\t'));
    for (var r = 0; r < rowCount; r++) {
      b.writeln([q(rowLabels[r]), ...cells[r].map(q)].join('\t'));
    }
    return b.toString();
  }
}

import 'dart:typed_data';

import 'formats/binary.dart';

/// One `[section]` of an ini file. Keys keep their order and case; lookups
/// ignore case.
class IniSection {
  IniSection(this.name);

  final String name;
  final entries = <MapEntry<String, String>>[];

  String? operator [](String key) {
    final k = key.toLowerCase();
    for (final e in entries) {
      if (e.key.toLowerCase() == k) return e.value;
    }
    return null;
  }

  bool has(String key) => this[key] != null;
}

/// A simple ini reader for changes.ini and namespaces.ini. Lines starting
/// with `;` or `#` are comments. Section names ignore case.
class IniFile {
  IniFile(this.sections);

  final List<IniSection> sections;

  IniSection? operator [](String name) {
    final n = name.toLowerCase();
    for (final s in sections) {
      if (s.name.toLowerCase() == n) return s;
    }
    return null;
  }

  static IniFile parse(String text) {
    final sections = <IniSection>[];
    IniSection? cur;
    for (var line in text.replaceAll('\r', '').split('\n')) {
      line = line.trim();
      if (line.isEmpty || line.startsWith(';') || line.startsWith('#')) continue;
      if (line.startsWith('[') && line.contains(']')) {
        final name = line.substring(1, line.indexOf(']')).trim();
        // A repeated section adds to the first one.
        cur = sections.where((s) => s.name.toLowerCase() == name.toLowerCase()).firstOrNull;
        if (cur == null) {
          cur = IniSection(name);
          sections.add(cur);
        }
        continue;
      }
      final eq = line.indexOf('=');
      if (eq <= 0 || cur == null) continue;
      cur.entries.add(MapEntry(line.substring(0, eq).trim(), line.substring(eq + 1).trim()));
    }
    return IniFile(sections);
  }

  static IniFile fromBytes(Uint8List bytes) {
    // Drop a UTF-8 byte order mark if one is there.
    final start = bytes.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf ? 3 : 0;
    return parse(decodeText(bytes.sublist(start)));
  }
}

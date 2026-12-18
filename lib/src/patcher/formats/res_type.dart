/// Resource type numbers used inside KEY, BIF, ERF and RIM files, and the
/// file extension each one maps to.
class ResType {
  static const Map<int, String> _ext = {
    1: 'bmp',
    3: 'tga',
    4: 'wav',
    6: 'plt',
    7: 'ini',
    10: 'txt',
    2002: 'mdl',
    2009: 'nss',
    2010: 'ncs',
    2011: 'mod',
    2012: 'are',
    2013: 'set',
    2014: 'ifo',
    2015: 'bic',
    2016: 'wok',
    2017: '2da',
    2018: 'tlk',
    2022: 'txi',
    2023: 'git',
    2024: 'bti',
    2025: 'uti',
    2026: 'btc',
    2027: 'utc',
    2029: 'dlg',
    2030: 'itp',
    2032: 'utt',
    2033: 'dds',
    2035: 'uts',
    2036: 'ltr',
    2037: 'gff',
    2038: 'fac',
    2040: 'ute',
    2042: 'utd',
    2044: 'utp',
    2045: 'dft',
    2046: 'gic',
    2047: 'gui',
    2051: 'utm',
    2052: 'dwk',
    2053: 'pwk',
    2056: 'jrl',
    2057: 'sav',
    2058: 'utw',
    2060: 'ssf',
    2061: 'hak',
    2062: 'nwm',
    2064: 'ptm',
    2065: 'ptt',
    3000: 'lyt',
    3001: 'vis',
    3002: 'rim',
    3003: 'pth',
    3004: 'lip',
    3005: 'bwm',
    3006: 'txb',
    3007: 'tpc',
    3008: 'mdx',
    3009: 'rsv',
    3010: 'sig',
    3011: 'xbx',
    9997: 'erf',
    9998: 'bif',
    9999: 'key',
  };

  static final Map<String, int> _byExt = {for (final e in _ext.entries) e.value: e.key};

  /// The extension for [type], or `res<number>` when it isn't known.
  static String extension(int type) => _ext[type] ?? 'res$type';

  /// The type number for an extension (without the dot), or null.
  static int? fromExtension(String ext) {
    final e = ext.toLowerCase();
    if (_byExt.containsKey(e)) return _byExt[e];
    if (e.startsWith('res')) return int.tryParse(e.substring(3));
    return null;
  }
}

/// A resource name and type, as stored in archives: `p_bastila` + 2027 is
/// `p_bastila.utc`. Names are case-insensitive and at most 16 characters.
class ResKey {
  ResKey(String resref, this.type) : resref = resref.toLowerCase();

  final String resref;
  final int type;

  String get fileName => '$resref.${ResType.extension(type)}';

  /// Splits `name.ext` into a key; null when the extension isn't known.
  static ResKey? fromFileName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return null;
    final type = ResType.fromExtension(name.substring(dot + 1));
    return type == null ? null : ResKey(name.substring(0, dot), type);
  }

  @override
  bool operator ==(Object other) => other is ResKey && other.resref == resref && other.type == type;

  @override
  int get hashCode => Object.hash(resref, type);

  @override
  String toString() => fileName;
}

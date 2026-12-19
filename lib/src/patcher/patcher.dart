import 'dart:typed_data';

import '../nwscript/compile_source.dart';
import '../nwscript/compiler.dart';

import 'formats/binary.dart';
import 'formats/erf.dart';
import 'formats/gff.dart';
import 'formats/res_type.dart';
import 'formats/ssf.dart';
import 'formats/tlk.dart';
import 'formats/twoda.dart';
import 'ini.dart';

/// Reads a number the way installers write them: `6.12E-17`, and also
/// with a comma for the decimal point (`6,12E-17`), which installers made
/// on a computer set to a European language write.
double? parseNumber(String text) {
  final t = text.trim();
  final plain = double.tryParse(t);
  if (plain != null) return plain;
  if (t.contains(',') && !t.contains('.') && ','.allMatches(t).length == 1) return double.tryParse(t.replaceAll(',', '.'));
  return null;
}

/// A whole number, also from `5.0` or ` 5 `.
int? parseWhole(String text) {
  final t = text.trim();
  final n = int.tryParse(t);
  if (n != null) return n;
  final d = parseNumber(t);
  return d != null && d == d.roundToDouble() && d.abs() < 1e15 ? d.round() : null;
}

/// What the patcher reads. File names are lower case.
abstract class PatchIO {
  /// The current copy of a file in override: from an earlier mod in the
  /// load order, or null.
  Future<Uint8List?> inOverride(String name);

  /// The game's untouched copy of a base file (a 2DA, or any other file
  /// read from the game's BIFs), or null.
  Future<Uint8List?> base(String name);

  /// A file from the mod's data folder (tslpatchdata or an option folder).
  Future<Uint8List?> modFile(String name);

  /// The current dialog.tlk: an earlier mod's output, else the base copy.
  Future<Tlk?> dialogTlk();

  /// A script source file from the game (nwscript.nss or an include), or null.
  Future<Uint8List?> baseScript(String name);

  /// The game's own copy of [name] inside the module archive [archive]
  /// (such as end_m01aa_s.rim), or null.
  Future<Uint8List?> baseModuleFile(String archive, String name);
}

/// One line of the install log.
class PatchLog {
  const PatchLog(this.level, this.text);
  final PatchLevel level;
  final String text;
  @override
  String toString() => '${level.name}: $text';
}

enum PatchLevel { info, warning, error }

class PatchError implements Exception {
  PatchError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Everything one changes.ini run produced.
class PatchResult {
  /// New or changed files for override, by lower-case name.
  final override = <String, Uint8List>{};

  /// New or changed module archives (`modules/<name>`), by lower-case name.
  final modules = <String, Uint8List>{};

  /// Files for the game's other data folders (lips, movies, streammusic,
  /// streamsounds, streamwaves, streamvoice), by lower-case path such as
  /// `streammusic/mus_area_a.wav`.
  final folders = <String, Uint8List>{};

  /// The changed dialog.tlk, when the mod added lines.
  Tlk? tlk;

  final log = <PatchLog>[];

  /// Scripts the mod wanted compiled that the app couldn't compile yet.
  final uncompiled = <String>[];

  bool get failed => log.any((l) => l.level == PatchLevel.error);
}

/// Runs a TSLPatcher-style changes.ini. Written from the format's public
/// description; it doesn't use any other patcher's code.
class Patcher {
  Patcher(this.ini, this.io);

  final IniFile ini;
  final PatchIO io;
  final result = PatchResult();

  /// 2DAMEMORY tokens and StrRef tokens, by number.
  final memory = <int, String>{};

  /// Memory slots that hold a field path (kept with `!FieldPath`). In a
  /// GFF section such a token on the left means "the field at that path".
  final pathSlots = <int>{};
  final strRefs = <int, int>{};

  final _tables = <String, TwoDA>{};
  final _gffs = <String, Gff>{};
  final _archives = <String, Erf>{};
  Tlk? _tlk;

  /// Text of the dialog.tlk lines this mod adds or replaces, by line number.
  /// The Android game reads dialog.tlk only from its own data file, so these
  /// are also written straight into the dialogs and items that use them.
  final newLines = <int, String>{};
  var _inlined = 0;

  /// Writes the text of the mod's new dialog lines into every text field of
  /// [root] that points at one, so the game shows it without dialog.tlk.
  void _inline(GffStruct root) {
    void walk(GffStruct st) {
      for (final f in st.fields) {
        final v = f.value;
        if (v is LocString) {
          final text = newLines[v.strRef];
          if (text != null) {
            v.strRef = -1;
            v.strings[0] = text; // English, male speaker
            v.strings[1] = text; // English, female speaker
            _inlined++;
          }
        } else if (v is GffStruct) {
          walk(v);
        } else if (v is List<GffStruct>) {
          v.forEach(walk);
        }
      }
    }
    walk(root);
  }

  void info(String t) => result.log.add(PatchLog(PatchLevel.info, t));
  void warn(String t) => result.log.add(PatchLog(PatchLevel.warning, t));
  void error(String t) => result.log.add(PatchLog(PatchLevel.error, t));

  /// Runs every section in the order the game files depend on each other.
  Future<PatchResult> run() async {
    final steps = <(String, Future<void> Function())>[
      ('TLKList', _tlkList),
      ('InstallList', _installList),
      ('2DAList', _twoDaList),
      ('GFFList', _gffList),
      ('CompileList', _compileList),
      ('HACKList', _hackList),
      ('SSFList', _ssfList),
    ];
    final required = ini['Settings']?['Required'] ?? '';
    for (final need in required.split(',').map((r) => r.trim().toLowerCase()).where((r) => r.isNotEmpty)) {
      if (await io.inOverride(need) == null) {
        final why = ini['Settings']?['RequiredMsg'];
        // Files put in override by hand aren't known to the app, so this
        // is a warning rather than a stop.
        warn('This mod expects $need in override (from another mod)${why == null || why.isEmpty ? '' : ': $why'}');
      }
    }
    for (final (name, step) in steps) {
      if (ini[name] == null) continue;
      try {
        await step();
      } on PatchError catch (e) {
        error('$name: $e');
        return result;
      } on FormatException2 catch (e) {
        error('$name: $e');
        return result;
      }
    }
    _tables.forEach((name, t) => result.override[name] = t.toBinary());
    _gffs.forEach((name, g) {
      _inline(g.root);
      result.override[name] = g.write();
    });
    if (_inlined > 0) {
      info('Wrote $_inlined new dialog lines straight into the files that use them, '
          'since the Android game keeps its own dialog.tlk');
    }
    _archives.forEach((name, a) => result.modules[name] = a.write());
    result.tlk = _tlk;
    return result;
  }

  // ---- tokens ----

  static final _memRe = RegExp(r'^2damemory(\d+)$', caseSensitive: false);
  static final _strRe = RegExp(r'^strref(\d+)$', caseSensitive: false);

  /// Turns a value from the ini into the text to store: tokens are
  /// replaced, `****` means an empty cell.
  String value(String raw) {
    final m = _memRe.firstMatch(raw);
    if (m != null) {
      final v = memory[int.parse(m.group(1)!)];
      if (v == null) throw PatchError('$raw is used before it is set');
      return v;
    }
    final s = _strRe.firstMatch(raw);
    if (s != null) {
      final v = strRefs[int.parse(s.group(1)!)];
      if (v == null) throw PatchError('$raw is used before it is set');
      return '$v';
    }
    return raw == '****' ? '' : raw;
  }

  int? _memSlot(String key) {
    final m = _memRe.firstMatch(key);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// The copy of [name] a patch starts from: this run's own output, then an
  /// earlier mod's output in override, then the mod's copy, then the
  /// game's base copy. With [fresh] the mod's copy comes first.
  Future<Uint8List> _startingCopy(String name, {String? source, bool fresh = false}) async {
    final fromMod = source ?? name;
    if (fresh) {
      final own = await io.modFile(fromMod);
      if (own != null) return own;
    }
    return result.override[name] ??
        await io.inOverride(name) ??
        await io.modFile(fromMod) ??
        await io.base(name) ??
        (throw PatchError('$name isn\'t in override, the mod or the game\'s base files'));
  }

  /// Turns a value that may be a token (2DAMEMORY#, StrRef#) into text, but
  /// leaves anything else as written.
  String _maybeToken(String raw) =>
      _memRe.hasMatch(raw.trim()) || _strRe.hasMatch(raw.trim()) ? value(raw.trim()) : raw;

  IniSection _section(String name) => ini[name] ?? (throw PatchError('Section [$name] is missing'));

  // ---- TLKList ----

  Future<Tlk> _dialog() async =>
      _tlk ??= (await io.dialogTlk())?.let((t) => Tlk(language: t.language, entries: [for (final e in t.entries) e.copy()])) ??
          (throw PatchError('The base dialog.tlk is needed. Copy the base game files first.'));

  Future<void> _tlkList() async {
    final list = ini['TLKList']!;
    final appendBytes = await io.modFile('append.tlk');
    final append = appendBytes == null ? null : Tlk.read(appendBytes);
    for (final e in list.entries) {
      final k = e.key.toLowerCase();
      if (k.startsWith('appendfile') || k.startsWith('replacefile') || k.startsWith('file')) {
        await _tlkFile(e.value, replace: k.startsWith('replacefile'));
        continue;
      }
      // HoloPatcher also writes `Replace0=x.tlk` and `Append0=x.tlk`.
      if (RegExp(r'^(replace|append)\d+$').hasMatch(k) && e.value.toLowerCase().trim().endsWith('.tlk')) {
        await _tlkFile(e.value.trim(), replace: k.startsWith('replace'));
        continue;
      }
      final slot = _strRe.firstMatch(e.key);
      if (slot == null) {
        warn('TLKList: "${e.key}=${e.value}" isn\'t supported and was skipped');
        continue;
      }
      if (append == null) throw PatchError('append.tlk is missing');
      final index = int.tryParse(e.value);
      if (index == null || index < 0 || index >= append.entries.length) {
        throw PatchError('${e.key} points at line ${e.value}, which append.tlk doesn\'t have');
      }
      final tlk = await _dialog();
      final line = tlk.append(append.entries[index].copy());
      strRefs[int.parse(slot.group(1)!)] = line;
      newLines[line] = append.entries[index].text;
    }
    info('Added ${strRefs.length} lines to dialog.tlk');
  }

  /// A TLK file the mod ships, with a section of the same name. Appending:
  /// `StrRef#=line` adds that line and keeps its number as a token.
  /// Replacing: `dialogLine=line` overwrites a line already in dialog.tlk.
  Future<void> _tlkFile(String file, {required bool replace}) async {
    final bytes = await io.modFile(file.toLowerCase()) ?? (throw PatchError('$file is missing from the mod'));
    final src = Tlk.read(bytes);
    final tlk = await _dialog();
    var count = 0;
    for (final e in _section(file).entries) {
      final index = int.tryParse(e.value.trim());
      if (index == null || index < 0 || index >= src.entries.length) {
        throw PatchError('$file: "${e.key}" points at line ${e.value}, which $file doesn\'t have');
      }
      final slot = _strRe.firstMatch(e.key.trim());
      // Replacing, `StrRef39025=0` names the dialog.tlk line to overwrite.
      final target = int.tryParse(e.key.trim()) ?? (replace && slot != null ? int.parse(slot.group(1)!) : null);
      if (!replace && slot != null) {
        final line = tlk.append(src.entries[index].copy());
        strRefs[int.parse(slot.group(1)!)] = line;
        newLines[line] = src.entries[index].text;
      } else if (target != null) {
        if (target < 0 || target >= tlk.entries.length) throw PatchError('$file: dialog.tlk has no line $target');
        tlk.entries[target] = src.entries[index].copy();
        newLines[target] = src.entries[index].text;
      } else {
        warn('$file: "${e.key}" isn\'t supported and was skipped');
        continue;
      }
      count++;
    }
    info('${replace ? 'Replaced' : 'Added'} $count lines in dialog.tlk from $file');
  }

  // ---- InstallList ----

  Future<void> _installList() async {
    for (final folder in ini['InstallList']!.entries) {
      final dest = folder.value.replaceAll('\\', '/').toLowerCase().replaceAll(RegExp(r'^/+|/+$'), '');
      final section = _section(folder.key);
      final sourceFolder = (section['!SourceFolder'] ?? '').replaceAll('\\', '/').replaceAll(RegExp(r'^\.?/*|/+$'), '');
      for (final e in section.entries) {
        final key = e.key.toLowerCase();
        final replace = key.startsWith('replace');
        if (!replace && !key.startsWith('file')) continue;
        final name = e.value.toLowerCase();
        final data = await io.modFile(sourceFolder.isEmpty ? name : '$sourceFolder/$name') ?? await io.modFile(name);
        if (data == null) throw PatchError('$name is listed in InstallList but isn\'t in the mod');
        await _install(dest, name, data, replace: replace);
      }
    }
  }

  Future<void> _install(String dest, String name, Uint8List data, {required bool replace}) async {
    if (dest == 'override' || dest.isEmpty) {
      final exists = result.override.containsKey(name) || await io.inOverride(name) != null;
      if (exists && !replace) {
        warn('$name is already in override; kept the existing file');
        return;
      }
      result.override[name] = data;
      _tables.remove(name);
      _gffs.remove(name);
      info('Installed $name');
    } else if (dest.startsWith('modules/') && !await _modHasArchive(dest.substring('modules/'.length))) {
      // The game's own module, which can't be rebuilt on the phone (it's in
      // the OBB). Override wins over modules, so the file goes there.
      result.override[name] = data;
      _tables.remove(name);
      _gffs.remove(name);
      info('Installed $name into override in place of ${dest.substring('modules/'.length)} (override comes before modules)');
    } else if (dest.startsWith('modules/') && (dest.endsWith('.mod') || dest.endsWith('.erf'))) {
      final archive = await _archive(dest.substring('modules/'.length));
      final key = ResKey.fromFileName(name) ?? (throw PatchError('$name has an unknown file type'));
      if (archive.find(key) != null && !replace) {
        warn('$name is already in $dest; kept the existing file');
        return;
      }
      archive.put(key, data);
      info('Put $name into $dest');
    } else if (dest == 'modules') {
      result.modules[name] = data;
      _archives.remove(name);
      info('Installed module $name');
    } else if (_dataFolders.contains(dest.split('/').first)) {
      final key = '$dest/$name';
      final exists = result.folders.containsKey(key) || await io.inOverride(key) != null;
      if (exists && !replace) {
        warn('$key is already installed; kept the existing file');
        return;
      }
      result.folders[key] = data;
      info('Installed $name into $dest');
    } else {
      warn('$name goes to the game\'s "$dest" folder, which is inside the OBB on the phone and can\'t be changed; skipped');
    }
  }

  static const _dataFolders = {'lips', 'movies', 'streammusic', 'streamsounds', 'streamwaves', 'streamvoice'};

  /// Whether [name] is a module the mod ships, this run already made, or an
  /// earlier mod installed, as opposed to one of the game's own modules.
  Future<bool> _modHasArchive(String name) async =>
      _archives.containsKey(name) ||
      result.modules.containsKey(name) ||
      await io.inOverride('modules/$name') != null ||
      await io.modFile(name) != null;

  Future<Erf> _archive(String name) async {
    final have = _archives[name];
    if (have != null) return have;
    // Like the PC installers: a module already installed (by an earlier
    // mod) is changed in place; otherwise the mod's own copy is used.
    final bytes = result.modules[name] ?? await io.inOverride('modules/$name') ?? await io.modFile(name);
    if (bytes == null) throw PatchError('$name is needed but isn\'t in the mod');
    return _archives[name] = Erf.read(bytes);
  }

  // ---- 2DAList ----

  Future<TwoDA> _table(String name) async {
    final have = _tables[name];
    if (have != null) return have;
    final bytes = result.override[name] ?? await io.inOverride(name) ?? await io.base(name) ?? await io.modFile(name);
    if (bytes == null) throw PatchError('$name isn\'t in the game or the mod');
    return _tables[name] = TwoDA.read(bytes);
  }

  Future<void> _twoDaList() async {
    for (final t in ini['2DAList']!.entries) {
      final name = t.value.toLowerCase();
      final table = await _table(name);
      final section = _section(t.value);
      for (final m in section.entries) {
        final kind = m.key.toLowerCase();
        final mod = _section(m.value);
        if (kind.startsWith('changerow')) {
          _changeRow(table, mod);
        } else if (kind.startsWith('addrow')) {
          _addRow(table, mod, null);
        } else if (kind.startsWith('copyrow')) {
          _addRow(table, mod, _findRow(table, mod, name));
        } else if (kind.startsWith('addcolumn')) {
          _addColumn(table, mod, name);
        } else {
          warn('$name: "${m.key}" isn\'t supported and was skipped');
        }
      }
      info('Patched $name');
    }
  }

  static const _rowKeys = {'rowindex', 'rowlabel', 'labelindex', 'exclusivecolumn', 'newrowlabel'};

  int _findRow(TwoDA t, IniSection s, String table) {
    int row = -1;
    if (s['RowIndex'] case final v?) {
      row = int.tryParse(value(v)) ?? -1;
    } else if (s['RowLabel'] case final v?) {
      row = t.rowIndexByLabel(value(v));
    } else if (s['LabelIndex'] case final v?) {
      row = t.findRow('label', value(v));
    }
    if (row < 0 || row >= t.rowCount) throw PatchError('${s.name}: row not found in $table');
    return row;
  }

  /// `high()` is one more than the largest number in that column (or in
  /// the row labels).
  String _cellValue(TwoDA t, String column, String raw) {
    if (raw.toLowerCase() == 'high()') {
      final values = column.isEmpty ? t.rowLabels : [for (var r = 0; r < t.rowCount; r++) t.get(r, column)];
      var top = -1;
      for (final v in values) {
        final n = int.tryParse(v);
        if (n != null && n > top) top = n;
      }
      return '${top + 1}';
    }
    return value(raw);
  }

  void _setCells(TwoDA t, int row, IniSection s) {
    for (final e in s.entries) {
      final k = e.key.toLowerCase();
      if (_rowKeys.contains(k) || _memSlot(e.key) != null) continue;
      if (t.columnIndex(e.key) < 0) throw PatchError('${s.name}: no column "${e.key}"');
      t.set(row, e.key, _cellValue(t, e.key, e.value));
    }
  }

  void _remember(TwoDA t, int row, IniSection s) {
    for (final e in s.entries) {
      final slot = _memSlot(e.key);
      if (slot == null) continue;
      final what = e.value.toLowerCase();
      pathSlots.remove(slot);
      memory[slot] = what == 'rowindex'
          ? '$row'
          : what == 'rowlabel'
              ? t.rowLabels[row]
              : t.get(row, e.value);
    }
  }

  void _changeRow(TwoDA t, IniSection s) {
    final row = _findRow(t, s, 'table');
    _setCells(t, row, s);
    _remember(t, row, s);
  }

  void _addRow(TwoDA t, IniSection s, int? copyFrom) {
    final exclusive = s['ExclusiveColumn'];
    var row = -1;
    if (exclusive != null) {
      final want = s[exclusive];
      if (want == null) throw PatchError('${s.name}: ExclusiveColumn "$exclusive" has no value');
      row = t.findRow(exclusive, _cellValue(t, exclusive, want));
    }
    if (row < 0) {
      final labelRaw = s[copyFrom == null ? 'RowLabel' : 'NewRowLabel'];
      final label = labelRaw == null ? '${t.rowCount}' : _cellValue(t, '', labelRaw);
      row = t.addRow(label);
      if (copyFrom != null) {
        for (var c = 0; c < t.columns.length; c++) {
          t.cells[row][c] = t.cells[copyFrom][c];
        }
      }
    }
    _setCells(t, row, s);
    _remember(t, row, s);
  }

  void _addColumn(TwoDA t, IniSection s, String table) {
    final label = s['ColumnLabel'] ?? (throw PatchError('${s.name}: ColumnLabel is missing'));
    if (t.columnIndex(label) < 0) t.addColumn(label, value(s['DefaultValue'] ?? '****'));
    int rowOf(String key) {
      final rest = key.substring(1);
      final row = key[0].toUpperCase() == 'I' ? int.tryParse(rest) ?? -1 : t.rowIndexByLabel(rest);
      if (row < 0 || row >= t.rowCount) throw PatchError('${s.name}: row "$rest" not found in $table');
      return row;
    }

    for (final e in s.entries) {
      final k = e.key;
      final slot = _memSlot(k);
      if (slot != null) {
        pathSlots.remove(slot);
        memory[slot] = t.get(rowOf(e.value), label);
      } else if (RegExp(r'^[IiLl].+').hasMatch(k) && !{'columnlabel', 'defaultvalue'}.contains(k.toLowerCase())) {
        t.set(rowOf(k), label, value(e.value));
      }
    }
  }

  // ---- GFFList ----

  static const _typeNames = {
    'byte': GffType.byte,
    'char': GffType.char,
    'word': GffType.word,
    'short': GffType.short,
    'dword': GffType.dword,
    'int': GffType.int32,
    'dword64': GffType.dword64,
    'int64': GffType.int64,
    'float': GffType.float,
    'double': GffType.double_,
    'exostring': GffType.string,
    'resref': GffType.resref,
    'exolocstring': GffType.locString,
    'position': GffType.vector,
    'orientation': GffType.orientation,
    'struct': GffType.struct,
    'list': GffType.list,
    'strref': GffType.strRef,
  };

  Future<void> _gffList() async {
    for (final f in ini['GFFList']!.entries) {
      final key = f.key.toLowerCase();
      if (!key.startsWith('file') && !key.startsWith('replace')) continue;
      final section = _section(f.value);
      final name = (section['!SaveAs'] ?? section['!Filename'] ?? f.value).toLowerCase();
      final dest = (section['!Destination'] ?? 'override').replaceAll('\\', '/').toLowerCase();
      final source = (section['!SourceFile'] ?? f.value).toLowerCase();
      Gff gff;
      Erf? archive;
      final fresh = (section['!ReplaceFile'] ?? '0').trim() == '1';
      if (dest == 'override' || dest.isEmpty) {
        if (fresh) _gffs.remove(name);
        gff = _gffs[name] ??= Gff.read(await _startingCopy(name, source: source, fresh: fresh));
      } else if (dest.startsWith('modules/') && !await _modHasArchive(dest.substring('modules/'.length))) {
        // A file inside one of the game's own modules. The module lives in
        // the OBB and isn't rebuilt; the patched copy goes to override,
        // which the game reads before its modules.
        final module = dest.substring('modules/'.length);
        if (fresh) _gffs.remove(name);
        gff = _gffs[name] ??= Gff.read((fresh ? await io.modFile(source) : null) ??
            result.override[name] ??
            await io.inOverride(name) ??
            await io.baseModuleFile(module, name) ??
            await io.modFile(source) ??
            (throw PatchError('$name isn\'t in the mod, and the game\'s copy in $module couldn\'t be read. '
                'Open Base game files and copy them in again.')));
        info('$name comes from $module and goes to override (override comes before modules)');
      } else if (dest.startsWith('modules/')) {
        archive = await _archive(dest.substring('modules/'.length));
        final rk = ResKey.fromFileName(name) ?? (throw PatchError('$name has an unknown file type'));
        // !ReplaceFile=1 starts from the mod's own copy, not the one in the module.
        final bytes = (fresh ? await io.modFile(source) : null) ??
            archive.find(rk)?.data ??
            await io.modFile(source) ??
            (throw PatchError('$name isn\'t in $dest or the mod'));
        gff = Gff.read(bytes);
      } else {
        warn('$name goes to "$dest", which the app can\'t install to yet; skipped');
        continue;
      }
      for (final e in section.entries) {
        final k = e.key;
        if (k.startsWith('!')) continue;
        if (k.toLowerCase().startsWith('addfield')) {
          _addField(gff.root, _section(e.value), '');
        } else if (_memSlot(k) case final slot? when pathSlots.contains(slot)) {
          // The token holds a field path kept earlier with !FieldPath, so
          // this sets that field, often to a token like a new entry's index.
          _modifyField(gff.root, k, e.value, name);
        } else if (_memSlot(k) case final slot?) {
          // Keeps a field's value (or, with !FieldPath, the path itself).
          final path = e.value.trim();
          if (path.toLowerCase() == '!fieldpath') {
            warn('$name: "$k=!FieldPath" only works inside an AddField section; skipped');
            continue;
          }
          if (_memSlot(path) case final from?) {
            // The token on the left holds no field path, so there's no field
            // to set: it just takes the other token's value (and path, if any).
            memory[slot] = memory[from] ?? (throw PatchError('$name: $path is used before it\'s set (in the line $k=$path)'));
            pathSlots.contains(from) ? pathSlots.add(slot) : pathSlots.remove(slot);
            info('$name: $k holds no field path, so it takes the value of $path');
            continue;
          }
          final field = gff.root.resolve(_maybeToken(path)) ??
              (throw PatchError('$name: field "$path" not found (in the line $k=${e.value.trim()}, '
                  '$path is "${_maybeToken(path)}")'));
          pathSlots.remove(slot);
          memory[slot] = _fieldText(field);
        } else {
          _modifyField(gff.root, k, e.value, name);
        }
      }
      _inline(gff.root);
      if (archive != null) {
        archive.put(ResKey.fromFileName(name)!, gff.write());
      }
      info('Patched $name');
    }
  }

  static String _fieldText(GffField f) => switch (f.value) {
        final LocString ls => '${ls.strRef}',
        final List<double> v => v.join('|'),
        final Object v => '$v',
      };

  static final _locRe = RegExp(r'^(.*)\((strref|lang(\d+))\)$', caseSensitive: false);

  void _modifyField(GffStruct root, String path, String raw, String file) {
    final loc = _locRe.firstMatch(path);
    final fieldPath = _maybeToken(loc == null ? path : loc.group(1)!);
    final field = root.resolve(fieldPath) ?? (throw PatchError('$file: field "$fieldPath" not found'));
    final v = value(raw);
    if (loc != null) {
      if (field.type != GffType.locString) throw PatchError('$file: "$fieldPath" isn\'t localized text');
      final ls = field.value as LocString;
      if (loc.group(2)!.toLowerCase() == 'strref') {
        ls.strRef = int.tryParse(v) ?? -1;
      } else {
        ls.strings[int.parse(loc.group(3)!)] = v;
      }
      return;
    }
    field.value = _convert(field.type, v, file, fieldPath, current: field.value);
  }

  Object _convert(GffType type, String v, String file, String label, {Object? current}) {
    int whole() => parseWhole(v) ?? (throw PatchError('$file: "$label" wants a whole number, got "$v"'));
    double real() => parseNumber(v) ?? (throw PatchError('$file: "$label" wants a number, got "$v"'));
    List<double> nums(int n) {
      final parts = v.split('|').map(parseNumber).toList();
      if (parts.length != n || parts.contains(null)) throw PatchError('$file: "$label" wants $n numbers split by |');
      return parts.cast<double>();
    }

    return switch (type) {
      GffType.byte || GffType.char || GffType.word || GffType.short || GffType.dword || GffType.int32 => whole(),
      GffType.dword64 || GffType.int64 || GffType.strRef => whole(),
      GffType.float || GffType.double_ => real(),
      GffType.string || GffType.resref => v,
      GffType.vector => nums(3),
      GffType.orientation => nums(4),
      GffType.locString => (current as LocString?)?.let((c) => c..strRef = whole()) ?? LocString(strRef: whole()),
      _ => throw PatchError('$file: "$label" can\'t be set from text'),
    };
  }

  void _addField(GffStruct root, IniSection s, String basePath) {
    final typeName = (s['FieldType'] ?? '').toLowerCase();
    final type = _typeNames[typeName] ?? (throw PatchError('${s.name}: unknown FieldType "${s['FieldType']}"'));
    var path = _maybeToken(s['Path'] ?? '').replaceAll('/', '\\');
    if (basePath.isNotEmpty) path = path.isEmpty ? basePath : '$basePath\\$path';
    final label = s['Label'] ?? '';

    // Find where the new field goes: a struct, or a list for new structs.
    Object parent = root;
    if (path.isNotEmpty) {
      final f = root.resolve(path);
      if (f != null && (f.type == GffType.struct || f.type == GffType.list)) {
        parent = f.value;
      } else {
        final asStruct = _structAt(root, path);
        if (asStruct == null) throw PatchError('${s.name}: path "$path" not found');
        parent = asStruct;
      }
    }

    String childPath;
    if (parent is List<GffStruct>) {
      if (type != GffType.struct) throw PatchError('${s.name}: only structs can go into a list');
      final rawId = s['TypeId'] ?? '0';
      final st = GffStruct(rawId.toLowerCase() == 'listindex' ? parent.length : int.tryParse(value(rawId)) ?? 0);
      parent.add(st);
      final index = parent.length - 1;
      childPath = path.isEmpty ? '$index' : '$path\\$index';
      for (final e in s.entries) {
        final slot = _memSlot(e.key);
        final what = e.value.trim().toLowerCase();
        if (slot != null && what == 'listindex') {
          pathSlots.remove(slot);
          memory[slot] = '$index';
        }
        if (slot != null && what == '!fieldpath') {
          pathSlots.add(slot);
          memory[slot] = childPath;
        }
      }
    } else {
      final st = parent as GffStruct;
      if (label.isEmpty) throw PatchError('${s.name}: Label is missing');
      Object v;
      if (type == GffType.struct) {
        v = GffStruct(int.tryParse(value(s['TypeId'] ?? '0')) ?? 0);
      } else if (type == GffType.list) {
        v = <GffStruct>[];
      } else if (type == GffType.locString) {
        final ls = LocString(strRef: int.tryParse(value(s['StrRef'] ?? '-1')) ?? -1);
        for (final e in s.entries) {
          final m = RegExp(r'^lang(\d+)$', caseSensitive: false).firstMatch(e.key);
          if (m != null) ls.strings[int.parse(m.group(1)!)] = value(e.value);
        }
        v = ls;
      } else {
        v = _convert(type, value(s['Value'] ?? ''), s.name, label);
      }
      final existing = st.field(label);
      if (existing != null && existing.type == type && (type == GffType.struct || type == GffType.list)) {
        // Keep what's there and add the children below to it.
      } else {
        st.set(label, type, v);
      }
      childPath = path.isEmpty ? label : '$path\\$label';
      for (final e in s.entries) {
        final slot = _memSlot(e.key);
        if (slot != null && e.value.trim().toLowerCase() == '!fieldpath') {
          pathSlots.add(slot);
          memory[slot] = childPath;
        }
      }
    }

    for (final e in s.entries) {
      if (e.key.toLowerCase().startsWith('addfield')) _addField(root, _section(e.value), childPath);
    }
  }

  /// A path that ends at a list entry, like `List\2`, points at a struct.
  GffStruct? _structAt(GffStruct root, String path) {
    final parts = path.split('\\');
    final last = int.tryParse(parts.last);
    if (last == null || parts.length < 2) return null;
    final list = root.resolve(parts.sublist(0, parts.length - 1).join('\\'));
    if (list == null || list.type != GffType.list) return null;
    final items = list.value as List<GffStruct>;
    return last >= 0 && last < items.length ? items[last] : null;
  }

  // ---- CompileList ----

  Future<void> _compileList() async {
    for (final e in ini['CompileList']!.entries) {
      final k = e.key.toLowerCase();
      if (!k.startsWith('file') && !k.startsWith('replace')) continue;
      final nss = e.value.toLowerCase();
      final ncs = '${nss.replaceAll(RegExp(r'\.nss$'), '')}.ncs';
      final source = await io.modFile(nss);
      String? problem;
      if (source == null) {
        problem = '$nss is missing from the mod';
      } else {
        try {
          result.override[ncs] = await compileScript(source, nss);
          info('Compiled $nss');
          continue;
        } on CompileError catch (err) {
          problem = 'Couldn\'t compile $nss: $err';
        }
      }
      final ready = await io.modFile(ncs);
      if (ready != null) {
        result.override[ncs] = ready;
        warn('$problem. Used the ready-made $ncs from the mod instead.');
      } else {
        result.uncompiled.add(nss);
        warn('$problem. Skipped it.');
      }
    }
  }

  /// Compiles one script with our own compiler. nwscript.nss and include
  /// files come from the mod first, then from the game's base copy.
  Future<Uint8List> compileScript(Uint8List source, String name) async {
    Future<String?> fetch(String file) async {
      final mine = await io.modFile(file);
      if (mine != null) return fillTokens(decodeText(mine));
      final base = await io.baseScript(file);
      return base == null ? null : decodeText(base);
    }

    return compileWithIncludes(fillTokens(decodeText(source)), name, fetch);
  }

  /// Puts the numbers this install stored into a script's source, as
  /// TSLPatcher does before compiling: `#2DAMEMORY18#` and `#StrRef5#`.
  /// A token that wasn't set stays, and the compiler names it.
  String fillTokens(String text) => text.replaceAllMapped(
        RegExp(r'#(2DAMEMORY|StrRef)(\d+)#', caseSensitive: false),
        (m) {
          final n = int.parse(m.group(2)!);
          final v = m.group(1)!.toLowerCase() == 'strref' ? strRefs[n]?.toString() : memory[n];
          return v ?? m.group(0)!;
        },
      );

  // ---- HACKList ----

  Future<void> _hackList() async {
    for (final f in ini['HACKList']!.entries) {
      final k = f.key.toLowerCase();
      if (!k.startsWith('file') && !k.startsWith('replace')) continue;
      final name = f.value.toLowerCase();
      final bytes = Uint8List.fromList(await _startingCopy(name));
      for (final e in _section(f.value).entries) {
        if (e.key.startsWith('!')) continue;
        final rawOffset = e.key.trim().toLowerCase();
        final offset = rawOffset.startsWith('0x') ? int.tryParse(rawOffset.substring(2), radix: 16) : int.tryParse(rawOffset);
        if (offset == null) {
          warn('$name: "${e.key}" isn\'t an offset; skipped');
          continue;
        }
        // An optional size prefix (u8:, u16:, u32:); 16 bits otherwise.
        var raw = e.value.trim();
        var size = 2;
        final sized = RegExp(r'^u(8|16|32):', caseSensitive: false).firstMatch(raw);
        if (sized != null) {
          size = int.parse(sized.group(1)!) ~/ 8;
          raw = raw.substring(sized.end).trim();
        }
        final text = value(raw);
        final v = text.toLowerCase().startsWith('0x') ? int.tryParse(text.substring(2), radix: 16) : int.tryParse(text);
        if (v == null) throw PatchError('$name: "$raw" at offset ${e.key} isn\'t a number');
        if (offset < 0 || offset + size > bytes.length) throw PatchError('$name: offset $offset is past the end');
        // Compiled scripts store numbers high byte first.
        for (var i = 0; i < size; i++) {
          bytes[offset + i] = (v >> (8 * (size - 1 - i))) & 0xff;
        }
      }
      result.override[name] = bytes;
      info('Patched $name');
    }
  }

  // ---- SSFList ----

  static const ssfSlots = [
    'battlecry 1', 'battlecry 2', 'battlecry 3', 'battlecry 4', 'battlecry 5', 'battlecry 6', //
    'selected 1', 'selected 2', 'selected 3', 'attack 1', 'attack 2', 'attack 3', //
    'pain 1', 'pain 2', 'low health', 'death', 'critical hit', 'target immune', //
    'place mine', 'disarm mine', 'stealth on', 'search', 'pick lock start', 'pick lock fail', //
    'pick lock done', 'leave party', 'rejoin party', 'poisoned',
  ];

  Future<void> _ssfList() async {
    for (final f in ini['SSFList']!.entries) {
      final k = f.key.toLowerCase();
      if (!k.startsWith('file') && !k.startsWith('replace')) continue;
      final name = f.value.toLowerCase();
      final ssf = Ssf.read(await _startingCopy(name));
      for (final e in _section(f.value).entries) {
        if (e.key.startsWith('!')) continue;
        final slot = int.tryParse(e.key) ?? ssfSlots.indexOf(e.key.toLowerCase());
        if (slot < 0) {
          warn('$name: unknown sound slot "${e.key}"');
          continue;
        }
        while (ssf.slots.length <= slot) {
          ssf.slots.add(-1);
        }
        ssf.slots[slot] = int.tryParse(value(e.value)) ?? -1;
      }
      result.override[name] = ssf.write();
      info('Patched $name');
    }
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

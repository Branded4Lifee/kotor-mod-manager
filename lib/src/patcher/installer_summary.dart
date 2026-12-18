import 'ini.dart';

/// What a changes.ini installer will do, counted from its lists, so the
/// app can show it before Apply runs it.
class InstallerSummary {
  const InstallerSummary({
    this.copies = 0,
    this.tables = 0,
    this.gameFiles = 0,
    this.dialogLines = 0,
    this.scripts = 0,
    this.soundSets = 0,
    this.folders = const [],
    this.areas = 0,
  });

  factory InstallerSummary.of(IniFile ini) {
    int listed(String section) => ini[section]?.entries.where((e) => e.value.isNotEmpty).length ?? 0;
    var copies = 0;
    final folders = <String>{};
    final areas = <String>{};
    for (final e in ini['InstallList']?.entries ?? const <MapEntry<String, String>>[]) {
      final section = ini[e.key];
      final n = section?.entries.where((f) => f.value.isNotEmpty).length ?? 0;
      copies += n;
      if (n == 0) continue;
      final dest = e.value.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
      // A module archive (modules/danm13.mod) is one game area the files go into.
      if (dest.endsWith('.mod') || dest.endsWith('.erf') || dest.endsWith('.rim')) {
        areas.add(dest);
      } else {
        folders.add(dest);
      }
    }
    return InstallerSummary(
      copies: copies,
      tables: listed('2DAList'),
      gameFiles: listed('GFFList'),
      dialogLines: listed('TLKList'),
      scripts: listed('CompileList'),
      soundSets: listed('SSFList'),
      folders: folders.toList()..sort(),
      areas: areas.length,
    );
  }

  final int copies;
  final int tables;
  final int gameFiles;
  final int dialogLines;
  final int scripts;
  final int soundSets;

  /// Game folders its copied files go to, like `override` or `modules`.
  final List<String> folders;

  /// How many game areas (module archives) it puts files into.
  final int areas;

  bool get isEmpty => copies + tables + gameFiles + dialogLines + scripts + soundSets == 0;

  /// One plain line per kind of change.
  List<String> get lines => [
        if (copies > 0)
          'Copies $copies ${copies == 1 ? 'file' : 'files'} into ${_and([
            ...folders,
            if (areas > 0) '$areas game ${areas == 1 ? 'area' : 'areas'}',
          ])}',
        if (tables > 0) 'Edits $tables game ${tables == 1 ? 'table' : 'tables'} (.2da)',
        if (gameFiles > 0) 'Edits $gameFiles dialog, area or item ${gameFiles == 1 ? 'file' : 'files'}',
        if (dialogLines > 0) 'Adds or changes $dialogLines dialog ${dialogLines == 1 ? 'line' : 'lines'}',
        if (scripts > 0) 'Builds $scripts ${scripts == 1 ? 'script' : 'scripts'}',
        if (soundSets > 0) 'Edits $soundSets sound ${soundSets == 1 ? 'set' : 'sets'}',
      ];

  static String _and(List<String> parts) => switch (parts.length) {
        0 => 'the game',
        1 => parts.first,
        _ => '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}',
      };
}

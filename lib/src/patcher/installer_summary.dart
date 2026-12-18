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
  });

  factory InstallerSummary.of(IniFile ini) {
    int listed(String section) => ini[section]?.entries.where((e) => e.value.isNotEmpty).length ?? 0;
    var copies = 0;
    final folders = <String>{};
    for (final e in ini['InstallList']?.entries ?? const <MapEntry<String, String>>[]) {
      final section = ini[e.key];
      final n = section?.entries.where((f) => f.value.isNotEmpty).length ?? 0;
      copies += n;
      if (n > 0) folders.add(e.value.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase());
    }
    return InstallerSummary(
      copies: copies,
      tables: listed('2DAList'),
      gameFiles: listed('GFFList'),
      dialogLines: listed('TLKList'),
      scripts: listed('CompileList'),
      soundSets: listed('SSFList'),
      folders: folders.toList()..sort(),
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

  bool get isEmpty => copies + tables + gameFiles + dialogLines + scripts + soundSets == 0;

  /// One plain line per kind of change.
  List<String> get lines => [
        if (copies > 0) 'Copies $copies ${copies == 1 ? 'file' : 'files'} into ${folders.isEmpty ? 'the game' : folders.join(', ')}',
        if (tables > 0) 'Edits $tables game ${tables == 1 ? 'table' : 'tables'} (.2da)',
        if (gameFiles > 0) 'Edits $gameFiles dialog, area or item ${gameFiles == 1 ? 'file' : 'files'}',
        if (dialogLines > 0) 'Adds or changes $dialogLines dialog ${dialogLines == 1 ? 'line' : 'lines'}',
        if (scripts > 0) 'Builds $scripts ${scripts == 1 ? 'script' : 'scripts'}',
        if (soundSets > 0) 'Edits $soundSets sound ${soundSets == 1 ? 'set' : 'sets'}',
      ];
}

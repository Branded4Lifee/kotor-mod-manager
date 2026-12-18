import 'mod.dart';

/// What kind of mod an archive holds.
enum ModKind {
  /// Files that are copied straight into the mod folder.
  loose,

  /// A TSLPatcher/HoloPatcher installer (`tslpatchdata/changes.ini`) with no
  /// loose files. These need the patcher, which comes in stage 4.
  patcher,

  /// Nothing the app knows how to install.
  unsupported,
}

/// File types that load from KOTOR's `override` folder.
const overrideExtensions = <String>{
  '2da', 'are', 'bwm', 'dlg', 'dwk', 'fac', 'git', 'gui', 'ifo', 'jrl', 'lip', //
  'ltr', 'lyt', 'mdl', 'mdx', 'ncs', 'pth', 'pwk', 'ssf', 'tga', 'tpc', 'txi',
  'utc', 'utd', 'ute', 'uti', 'utm', 'utp', 'uts', 'utt', 'utw', 'vis', 'wav', 'wok',
};

/// Game files the app sees but can't install yet, and why.
const skippedReasons = <String, String>{
  'bik': 'movie (movies folder, not supported yet)',
  'mod': 'module (modules folder, not supported yet)',
  'rim': 'module (modules folder, not supported yet)',
  'erf': 'module (modules folder, not supported yet)',
  'tlk': 'talk table (needs the installer)',
  'nss': 'script source (not used by the game)',
  'mp3': 'music (streammusic folder, not supported yet)',
};

String dirOf(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? '' : path.substring(0, i);
}

String baseOf(String path) => path.substring(path.lastIndexOf('/') + 1);

String extOf(String path) {
  final name = baseOf(path);
  final i = name.lastIndexOf('.');
  return i < 0 ? '' : name.substring(i + 1).toLowerCase();
}

/// Folders that never hold files to install: patcher data, macOS junk and
/// hidden folders.
bool isIgnoredDir(String dir) => dir
    .toLowerCase()
    .split('/')
    .any((s) => s == 'tslpatchdata' || s == '__macosx' || (s.startsWith('.') && s.length > 1));

/// How a mod's files are laid out, worked out from the file list alone.
///
/// A *root* is a folder in the archive that directly holds files for the
/// override folder. Many mods have one (often named `Override`). Mods with
/// options ship one folder per option; when two folders hold a file with the
/// same name, the user has to pick which folders to use.
class ModLayout {
  ModLayout._(this.roots, this.hasPatcher, this.collisions, this.skipped);

  factory ModLayout.of(List<ModFile> files) {
    final byRoot = <String, Set<String>>{};
    final skipped = <String>[];
    var hasPatcher = false;
    for (final f in files) {
      final lower = f.path.toLowerCase();
      if (lower.endsWith('tslpatchdata/changes.ini') || lower == 'changes.ini') hasPatcher = true;
      final dir = dirOf(f.path);
      if (isIgnoredDir(dir)) continue;
      final ext = extOf(f.path);
      if (overrideExtensions.contains(ext)) {
        byRoot.putIfAbsent(dir, () => <String>{}).add(baseOf(f.path).toLowerCase());
      } else if (skippedReasons.containsKey(ext)) {
        skipped.add(f.path);
      }
    }
    final roots = byRoot.keys.toList()..sort();
    final owners = <String, List<String>>{};
    for (final root in roots) {
      for (final name in byRoot[root]!) {
        owners.putIfAbsent(name, () => []).add(root);
      }
    }
    owners.removeWhere((_, dirs) => dirs.length < 2);
    return ModLayout._(roots, hasPatcher, owners, skipped);
  }

  /// Folders holding installable files, sorted.
  final List<String> roots;

  /// True when the archive has a TSLPatcher/HoloPatcher installer.
  final bool hasPatcher;

  /// File names that more than one root provides, with those roots.
  final Map<String, List<String>> collisions;

  /// Game files that are not installed, e.g. movies and modules.
  final List<String> skipped;

  ModKind get kind => roots.isNotEmpty
      ? ModKind.loose
      : hasPatcher
          ? ModKind.patcher
          : ModKind.unsupported;

  /// True when the roots overlap, so the user has to choose.
  bool get needsChoice => collisions.isNotEmpty;

  /// Every root when they don't overlap, otherwise none until the user picks.
  List<String> get defaultRoots => needsChoice ? const [] : List.of(roots);

  /// Files from [selected] roots by lowercase name. Override is one flat
  /// folder, so a later root wins when two selected roots share a name.
  Map<String, ModFile> installFilesFrom(List<ModFile> files, List<String> selected) {
    final order = {for (var i = 0; i < selected.length; i++) selected[i]: i};
    final picked = <String, ModFile>{};
    final rank = <String, int>{};
    for (final f in files) {
      final r = order[dirOf(f.path)];
      if (r == null || !overrideExtensions.contains(extOf(f.path))) continue;
      final name = baseOf(f.path).toLowerCase();
      if ((rank[name] ?? -1) <= r) {
        picked[name] = f;
        rank[name] = r;
      }
    }
    return picked;
  }
}

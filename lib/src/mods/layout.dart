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

/// The game's data folders next to override, and the file types each takes.
/// On Android these live inside the OBB; the app installs mod files into
/// the same folder names under the game's files folder.
const dataFolders = <String, Set<String>>{
  'modules': {'mod', 'rim', 'erf'},
  'lips': {'mod'},
  'movies': {'bik'},
  'streammusic': {'wav', 'mp3'},
  'streamsounds': {'wav', 'mp3'},
  'streamwaves': {'wav', 'mp3'},
  'streamvoice': {'wav', 'mp3'},
};

/// Where a file type goes when the archive doesn't say by folder name.
const extensionFolders = <String, String>{
  'mod': 'modules',
  'rim': 'modules',
  'erf': 'modules',
  'bik': 'movies',
};

/// Game files the app sees but doesn't install, and why.
const skippedReasons = <String, String>{
  'tlk': 'talk table (needs the installer)',
  'nss': 'script source (not used by the game)',
  'mp3': 'music outside a streammusic folder',
};

/// Where a mod file goes in the game, worked out from its path alone.
///
/// [key] is the path under the game's files folder: a bare lower-case name
/// for override (the way the app has always recorded override files), or
/// `folder/...` for the other data folders, e.g. `modules/myarea.mod` or
/// `streamwaves/end_m01aa/end_trask01_0.wav`. [root] is the archive folder
/// the file belongs to, used for option folders. Null when the file isn't
/// installed.
({String root, String key})? destinationOf(String path) {
  final dir = dirOf(path);
  if (isIgnoredDir(dir)) return null;
  final ext = extOf(path);
  final name = baseOf(path).toLowerCase();
  final parts = dir.isEmpty ? <String>[] : dir.split('/');
  for (var i = parts.length - 1; i >= 0; i--) {
    final seg = parts[i].toLowerCase();
    if (seg == 'override') break;
    final types = dataFolders[seg];
    if (types == null) continue;
    if (!types.contains(ext)) break;
    final rest = [...parts.sublist(i + 1).map((p) => p.toLowerCase()), name].join('/');
    return (root: parts.sublist(0, i).join('/'), key: '$seg/$rest');
  }
  if (overrideExtensions.contains(ext)) return (root: dir, key: name);
  final folder = extensionFolders[ext];
  if (folder != null) return (root: dir, key: '$folder/$name');
  return null;
}

/// Folders the Android game only reads from its OBB. Mod files for these go
/// into the patch OBB (see obb_mods.dart). Phone tests showed the game
/// ignores music, sound, voice and movies in its files folder, and plays
/// music added to the patch OBB. Game areas in the files folder didn't take
/// effect either (Jedi from the Start, Dec 18), so areas and lip-sync go to
/// the patch OBB too.
const obbFolders = {'streammusic', 'streamsounds', 'streamwaves', 'streamvoice', 'modules', 'movies', 'lips'};

/// True for an install key that goes into the patch OBB. dialog.tlk does
/// too: the game keeps its own at the top of its main OBB.
bool isObbKey(String key) => obbFolders.contains(folderOfKey(key)) || key == 'dialog.tlk';

/// True for an OBB key that goes into the main OBB rather than the patch
/// OBB: the game loads areas only from its main OBB (Dec 18 area check),
/// and keeps lip-sync and dialog.tlk only there.
bool isMainObbKey(String key) => key == 'dialog.tlk' || const {'modules', 'lips'}.contains(folderOfKey(key));

/// The game folder an install key goes to: `override` for a bare name.
String folderOfKey(String key) {
  final i = key.indexOf('/');
  return i < 0 ? 'override' : key.substring(0, i);
}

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
/// A *root* is a folder in the archive that holds files for the game: one
/// that directly holds override files (often named `Override`), or the
/// folder holding a `Modules`, `Movies`, `StreamMusic` (and so on) folder.
/// Mods with options ship one folder per option; when two folders hold a
/// file for the same place, the user has to pick which folders to use.
class ModLayout {
  ModLayout._(this.roots, this.hasPatcher, this.collisions, this.skipped);

  factory ModLayout.of(List<ModFile> files) {
    final byRoot = <String, Set<String>>{};
    final skipped = <String>[];
    var hasPatcher = false;
    for (final f in files) {
      final lower = f.path.toLowerCase();
      if (baseOf(lower) == 'changes.ini' || baseOf(lower) == 'namespaces.ini') hasPatcher = true;
      if (isIgnoredDir(dirOf(f.path))) continue;
      final dest = destinationOf(f.path);
      if (dest != null) {
        byRoot.putIfAbsent(dest.root, () => <String>{}).add(dest.key);
      } else if (skippedReasons.containsKey(extOf(f.path))) {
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

  /// Install keys (see [destinationOf]) that more than one root provides,
  /// with those roots.
  final Map<String, List<String>> collisions;

  /// Game files that are not installed, e.g. talk tables and script source.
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

  /// Files from [selected] roots by install key (see [destinationOf]).
  /// Override is one flat folder, so a later root wins when two selected
  /// roots share a name.
  Map<String, ModFile> installFilesFrom(List<ModFile> files, List<String> selected) {
    final order = {for (var i = 0; i < selected.length; i++) selected[i]: i};
    final picked = <String, ModFile>{};
    final rank = <String, int>{};
    for (final f in files) {
      final dest = destinationOf(f.path);
      if (dest == null) continue;
      final r = order[dest.root];
      if (r == null) continue;
      if ((rank[dest.key] ?? -1) <= r) {
        picked[dest.key] = f;
        rank[dest.key] = r;
      }
    }
    return picked;
  }
}

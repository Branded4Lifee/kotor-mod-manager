import 'layout.dart';

/// One file inside an imported mod, relative to the mod's `files` folder.
class ModFile {
  const ModFile(this.path, this.size, this.sha1);

  factory ModFile.fromJson(Map<String, dynamic> json) =>
      ModFile(json['path'] as String, (json['size'] as num).toInt(), json['sha1'] as String);

  /// Path inside the archive, with `/` separators.
  final String path;
  final int size;
  final String sha1;

  Map<String, dynamic> toJson() => {'path': path, 'size': size, 'sha1': sha1};
}

/// A mod the user imported. The extracted files live in the app's own
/// storage under `mods/<id>/files/`.
class Mod {
  Mod({
    required this.id,
    required this.name,
    required this.source,
    required this.addedAt,
    required this.files,
    this.enabled = false,
    List<String>? roots,
    this.patchOption,
    this.nexus,
  }) : roots = roots ?? ModLayout.of(files).defaultRoots;

  factory Mod.fromJson(Map<String, dynamic> json) => Mod(
        id: json['id'] as String,
        name: json['name'] as String,
        source: (json['source'] as String?) ?? '',
        addedAt: (json['addedAt'] as num?)?.toInt() ?? 0,
        files: [
          for (final f in (json['files'] as List).cast<Map<String, dynamic>>()) ModFile.fromJson(f),
        ],
        enabled: json['enabled'] == true,
        roots: (json['roots'] as List?)?.cast<String>(),
        patchOption: json['patchOption'] as String?,
        nexus: json['nexus'] is Map ? NexusSource.fromJson(Map<String, dynamic>.from(json['nexus'] as Map)) : null,
      );

  final String id;
  String name;

  /// File name the user picked, e.g. `High Quality Skyboxes.7z`.
  final String source;

  /// Milliseconds since the epoch.
  final int addedAt;
  final List<ModFile> files;
  bool enabled;

  /// Folders inside the archive whose files get installed. See [ModLayout].
  List<String> roots;

  /// The install option picked from the mod's namespaces.ini, by id.
  /// Null means the first option (or the only one).
  String? patchOption;

  /// Where on Nexus Mods this came from, when it was downloaded through the app.
  NexusSource? nexus;

  late final ModLayout layout = ModLayout.of(files);

  /// The installer's data folder inside the archive (usually ending in
  /// `tslpatchdata`), or null when the mod has no installer.
  late final String? patcherDir = installerDirs.isEmpty ? null : installerDirs.first;

  /// Every installer folder in the archive: a folder holding changes.ini
  /// or namespaces.ini (usually named tslpatchdata). Option folders inside
  /// a namespaces.ini installer don't count on their own. Folders named
  /// tslpatchdata come first.
  late final List<String> installerDirs = () {
    final dirs = <String>{};
    final withOptions = <String>{};
    for (final f in files) {
      final base = baseOf(f.path).toLowerCase();
      if (base == 'changes.ini' || base == 'namespaces.ini') dirs.add(dirOf(f.path));
      if (base == 'namespaces.ini') withOptions.add(dirOf(f.path));
    }
    // TSLPatcher reads only tslpatchdata/namespaces.ini. Some mods also keep
    // an older copy next to the installer, one folder up: that copy points
    // at option files that aren't there, so it doesn't count.
    bool hasTslpatchdata(String d) =>
        dirs.any((x) => x.toLowerCase() == (d.isEmpty ? 'tslpatchdata' : '${d.toLowerCase()}/tslpatchdata'));
    final stale = {for (final d in withOptions) if (!d.toLowerCase().endsWith('tslpatchdata') && hasTslpatchdata(d)) d};
    dirs.removeAll(stale);
    withOptions.removeAll(stale);
    dirs.removeWhere((d) => withOptions.any((o) => o != d && (o.isEmpty || d.startsWith('$o/'))));
    dirs.removeWhere((d) => d.toLowerCase().split('/').any((s) => s == '__macosx'));
    int rank(String d) => d.toLowerCase().endsWith('tslpatchdata') ? 0 : 1;
    return dirs.toList()..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.compareTo(b));
  }();

  /// True when the mod has files that can go into the game right now:
  /// loose files, an installer, or both.
  bool get installable => (layout.kind == ModKind.loose && roots.isNotEmpty) || patcherDir != null;

  bool get hasLooseFiles => layout.kind == ModKind.loose && roots.isNotEmpty;

  /// The files this mod puts in the game's mod folder, by lowercase name.
  Map<String, ModFile> get installFiles => hasLooseFiles ? layout.installFilesFrom(files, roots) : const {};

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'addedAt': addedAt,
        'enabled': enabled,
        'roots': roots,
        if (patchOption != null) 'patchOption': patchOption,
        if (nexus != null) 'nexus': nexus!.toJson(),
        'files': [for (final f in files) f.toJson()],
      };
}

/// The Nexus Mods page and file a mod was downloaded from.
class NexusSource {
  const NexusSource({required this.modId, required this.fileId, this.version = '', this.fileName = ''});

  factory NexusSource.fromJson(Map<String, dynamic> json) => NexusSource(
        modId: (json['modId'] as num).toInt(),
        fileId: (json['fileId'] as num).toInt(),
        version: (json['version'] as String?) ?? '',
        fileName: (json['fileName'] as String?) ?? '',
      );

  final int modId;
  final int fileId;
  final String version;
  final String fileName;

  String get pageUrl => 'https://www.nexusmods.com/kotor/mods/$modId';
  String get filesUrl => '$pageUrl?tab=files';

  Map<String, dynamic> toJson() => {'modId': modId, 'fileId': fileId, 'version': version, 'fileName': fileName};
}

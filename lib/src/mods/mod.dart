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

  late final ModLayout layout = ModLayout.of(files);

  /// True when the mod has files that can go into the game right now.
  bool get installable => layout.kind == ModKind.loose && roots.isNotEmpty;

  /// The files this mod puts in the game's mod folder, by lowercase name.
  Map<String, ModFile> get installFiles => layout.installFilesFrom(files, roots);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'addedAt': addedAt,
        'enabled': enabled,
        'roots': roots,
        'files': [for (final f in files) f.toJson()],
      };
}

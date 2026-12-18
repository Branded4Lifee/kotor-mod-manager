import 'ini.dart';

/// One install option from a mod's namespaces.ini.
class PatchOption {
  const PatchOption(
      {required this.id, required this.name, required this.description, required this.iniName, required this.dataPath, this.root});

  /// The installer folder this option belongs to, when the mod has more
  /// than one; null for the mod's only installer folder.
  final String? root;

  /// The same option, tied to installer folder [dir]. Ids get the folder in
  /// front so options from two folders never clash.
  PatchOption inFolder(String dir) => PatchOption(
      id: '$dir|$id', name: dir.isEmpty ? name : '$name ($dir)', description: description, iniName: iniName, dataPath: dataPath, root: dir);

  final String id;
  final String name;
  final String description;

  /// The changes file for this option, usually changes.ini.
  final String iniName;

  /// Folder inside tslpatchdata holding this option's files; '' for tslpatchdata itself.
  final String dataPath;

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'description': description, 'iniName': iniName, 'dataPath': dataPath, if (root != null) 'root': root};

  factory PatchOption.fromJson(Map<String, dynamic> j) => PatchOption(
        id: j['id'] as String,
        name: j['name'] as String,
        description: j['description'] as String,
        iniName: j['iniName'] as String,
        dataPath: j['dataPath'] as String,
        root: j['root'] as String?,
      );

  /// The single option of a mod with no namespaces.ini.
  static const plain = PatchOption(id: '', name: 'Default', description: '', iniName: 'changes.ini', dataPath: '');

  /// Reads the options listed in namespaces.ini.
  static List<PatchOption> listFrom(IniFile ini) {
    final list = ini['Namespaces'];
    if (list == null) return const [];
    return [
      for (final e in list.entries)
        if (ini[e.value] case final s?)
          PatchOption(
            id: e.value,
            name: s['Name'] ?? e.value,
            description: s['Description'] ?? '',
            iniName: s['IniName'] ?? 'changes.ini',
            dataPath: (s['DataPath'] ?? '').replaceAll('\\', '/').replaceAll(RegExp(r'^/+|/+$'), ''),
          ),
    ];
  }
}

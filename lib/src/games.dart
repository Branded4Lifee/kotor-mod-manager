/// The KOTOR Android ports and where each one keeps its files.
class KotorGame {
  const KotorGame({
    required this.id,
    required this.title,
    required this.packages,
    required this.modFolder,
  });

  /// Short id, `k1` or `k2`.
  final String id;
  final String title;

  /// Package names to look for, most likely first.
  final List<String> packages;

  /// Where mods go, relative to the game's `files` folder.
  final String modFolder;
}

/// KOTOR 1 loads loose files from `files/override`. KOTOR 2 loads them from
/// `files/dlc/mods_<language>`. KOTOR 2 has been written as both
/// `com.aspyr.swkotorii` (Play Store, OBB name) and `com.aspyr.swkotor2`
/// (older guides), so both are checked.
const kotorGames = <KotorGame>[
  KotorGame(
    id: 'k1',
    title: 'KOTOR 1',
    packages: ['com.aspyr.swkotor'],
    modFolder: 'override',
  ),
  KotorGame(
    id: 'k2',
    title: 'KOTOR 2 (TSL)',
    packages: ['com.aspyr.swkotorii', 'com.aspyr.swkotor2'],
    modFolder: 'dlc',
  ),
];

/// Shared storage as apps see it, then the raw folder behind it.
///
/// Writes should go through the first root: files written through
/// `/data/media/0` may end up owned by the shell user, and the game might
/// not be able to read them.
const storageRoots = <String>['/storage/emulated/0', '/data/media/0'];

String filesDir(String root, String package) => '$root/Android/data/$package/files';

String obbDir(String root, String package) => '$root/Android/obb/$package';

/// Name of the file the access test writes and then deletes.
const accessTestFileName = 'kmm_access_test.txt';

/// Formats a byte count for people, e.g. `1.4 GB`.
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = unit == 0 || value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

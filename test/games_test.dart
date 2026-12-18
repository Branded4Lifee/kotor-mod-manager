import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/access_test.dart';
import 'package:kotor_mod_manager/src/games.dart';

void main() {
  test('builds the game folder paths', () {
    expect(filesDir('/storage/emulated/0', 'com.aspyr.swkotor'),
        '/storage/emulated/0/Android/data/com.aspyr.swkotor/files');
    expect(obbDir('/storage/emulated/0', 'com.aspyr.swkotorii'),
        '/storage/emulated/0/Android/obb/com.aspyr.swkotorii');
  });

  test('knows both KOTOR 2 package names and each mod folder', () {
    final k1 = kotorGames.firstWhere((g) => g.id == 'k1');
    final k2 = kotorGames.firstWhere((g) => g.id == 'k2');
    expect(k1.modFolder, 'override');
    expect(k2.modFolder, 'dlc');
    expect(k2.packages, containsAll(['com.aspyr.swkotorii', 'com.aspyr.swkotor2']));
  });

  test('formats sizes', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1536), '1.5 KB');
    expect(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
  });

  test('summarises an access result', () {
    final r = AccessResult(kotorGames.first, 'com.aspyr.swkotor');
    expect(r.passed, isFalse);
    r.workingFilesDir = '/storage/emulated/0/Android/data/com.aspyr.swkotor/files';
    r.writeWorks = true;
    expect(r.passed, isTrue);
    expect(r.summary, contains('read and write work'));
  });
}

import 'package:kotor_mod_manager/src/shizuku_bridge.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/nexus/downloads.dart';
import 'package:kotor_mod_manager/src/nexus/nexus.dart';

class _FakeClient extends NexusClient {
  _FakeClient(this.list, {this.user}) : super('key');

  final NexusFileList list;
  final NexusUser? user;

  @override
  Future<NexusFileList> files(int modId) async => list;

  @override
  Future<NexusUser> validate() async => user ?? (throw const NexusException('bad key', status: 401));
}

NexusFile _file(int id, String category, {int uploaded = 0, String version = ''}) => NexusFile(
    fileId: id, name: 'File $id', version: version, fileName: 'f$id.zip', category: category, sizeKb: 10, uploaded: uploaded);

Mod _mod(String id, {NexusSource? nexus}) => Mod(
    id: id, name: id, source: '$id.zip', addedAt: 0, files: const [ModFile('Override/a.tga', 1, 'x')], nexus: nexus);

void main() {
  test('reads Mod manager download links', () {
    final l = NxmLink.parse('nxm://kotor/mods/1234/files/5678?key=abc&expires=1700000000&user_id=42')!;
    expect(l.game, 'kotor');
    expect(l.modId, 1234);
    expect(l.fileId, 5678);
    expect(l.key, 'abc');
    expect(l.expires, 1700000000);
    expect(l.userId, 42);
    expect(l.isKotor1, isTrue);
    expect(l.expiredAt(DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000)), isTrue);
    expect(l.expiredAt(DateTime.fromMillisecondsSinceEpoch(1600000000 * 1000)), isFalse);
    expect(NxmLink.parse('nxm://kotor2/mods/1/files/2')!.isKotor1, isFalse);
    expect(NxmLink.parse('nxm://kotor/mods/1'), isNull);
    expect(NxmLink.parse('https://www.nexusmods.com/kotor/mods/1'), isNull);
  });

  test('reads mod page addresses and numbers', () {
    expect(parseModRef('1234'), 1234);
    expect(parseModRef('https://www.nexusmods.com/kotor/mods/1234?tab=files'), 1234);
    expect(parseModRef('nexusmods.com/kotor/mods/77'), isNull);
    expect(parseModRef('https://www.nexusmods.com/kotor2/mods/1234'), isNull);
    expect(parseModRef('https://evil.example/kotor/mods/1'), isNull);
    expect(parseModRef('0'), isNull);
  });

  test('follows file replace links to the newest file', () {
    final list = NexusFileList.fromJson({
      'files': [
        {'file_id': 1, 'name': 'Old', 'category_name': 'OLD_VERSION', 'file_name': 'a.zip', 'uploaded_timestamp': 1},
        {'file_id': 2, 'name': 'Mid', 'category_name': 'OLD_VERSION', 'file_name': 'b.zip', 'uploaded_timestamp': 2},
        {'file_id': 3, 'name': 'New', 'category_name': 'MAIN', 'file_name': 'c.zip', 'uploaded_timestamp': 3, 'version': '2.0'},
        {'file_id': 4, 'name': 'Extra', 'category_name': 'OPTIONAL', 'file_name': 'd.zip', 'uploaded_timestamp': 4},
      ],
      'file_updates': [
        {'old_file_id': 1, 'new_file_id': 2},
        {'old_file_id': 2, 'new_file_id': 3},
        {'old_file_id': 3, 'new_file_id': 1}, // a loop can't hang the check
      ],
    });
    expect(list.newestFor(1), 3);
    expect(list.newestFor(4), isNull);
    expect([for (final f in list.current) f.fileId], [3, 4]);
  });

  test('update check finds the newer file, or a retired one', () async {
    final linked = NexusFileList([_file(1, 'OLD_VERSION', uploaded: 1), _file(2, 'MAIN', uploaded: 2)], {1: 2});
    expect((await _FakeClient(linked).checkUpdate(9, 1)).newFile?.fileId, 2);
    expect((await _FakeClient(linked).checkUpdate(9, 2)).newFile, isNull);

    final unlinked = NexusFileList([_file(1, 'OLD_VERSION', uploaded: 1), _file(5, 'MAIN', uploaded: 9)], const {});
    expect((await _FakeClient(unlinked).checkUpdate(9, 1)).newFile?.fileId, 5);

    final retired = NexusFileList([_file(1, 'ARCHIVED', uploaded: 1)], const {});
    final u = await _FakeClient(retired).checkUpdate(9, 1);
    expect(u.newFile, isNull);
    expect(u.note, isNotNull);
  });

  test('a newer download replaces only the version it updates', () {
    final list = NexusFileList([_file(1, 'OLD_VERSION'), _file(2, 'MAIN'), _file(3, 'OPTIONAL')], {1: 2});
    final mods = [
      _mod('main', nexus: const NexusSource(modId: 9, fileId: 1)),
      _mod('optional', nexus: const NexusSource(modId: 9, fileId: 3)),
      _mod('other', nexus: const NexusSource(modId: 8, fileId: 1)),
    ];
    expect(olderVersionOf(mods, list, 9, 2)?.id, 'main');
    expect(olderVersionOf(mods, list, 9, 3), isNull);
    expect(olderVersionOf(mods, list, 7, 2), isNull);
  });

  test('a mod keeps where it came from on Nexus', () {
    final m = _mod('a', nexus: const NexusSource(modId: 5, fileId: 6, version: '1.1', fileName: 'a.7z'));
    final back = Mod.fromJson(m.toJson());
    expect(back.nexus!.modId, 5);
    expect(back.nexus!.fileId, 6);
    expect(back.nexus!.version, '1.1');
    expect(back.nexus!.filesUrl, 'https://www.nexusmods.com/kotor/mods/5?tab=files');
    expect(Mod.fromJson(_mod('b').toJson()).nexus, isNull);
  });

  test('the account keeps a checked key and forgets it on sign out', () async {
    final dir = await Directory.systemTemp.createTemp('nexus');
    addTearDown(() => dir.delete(recursive: true));
    final account = NexusAccount(dir.path);
    final ok = _FakeClient(const NexusFileList([], {}),
        user: const NexusUser(name: 'Revan', isPremium: true, userId: 1));
    await expectLater(account.signIn('  ', client: ok), throwsA(isA<NexusException>()));
    await expectLater(account.signIn('bad', client: _FakeClient(const NexusFileList([], {}))),
        throwsA(isA<NexusException>()));
    expect(account.signedIn, isFalse);
    await account.signIn(' good-key ', client: ok);
    final again = NexusAccount(dir.path);
    await again.load();
    expect(again.apiKey, 'good-key');
    expect(again.user!.name, 'Revan');
    expect(again.user!.isPremium, isTrue);
    await again.signOut();
    final gone = NexusAccount(dir.path);
    await gone.load();
    expect(gone.signedIn, isFalse);
  });

  test('names a side file after its mod', () {
    const info = NexusModInfo(modId: 1, name: 'Better Robes', version: '1', author: '');
    expect(nexusModName(info, _file(1, 'MAIN').copyName('Better Robes')), 'Better Robes');
    expect(nexusModName(info, _file(1, 'OPTIONAL').copyName('Black variant')), 'Better Robes: Black variant');
  });

  test('a download that finished in the background is added with its saved details', () async {
    final dir = await Directory.systemTemp.createTemp('nexusdl');
    addTearDown(() => dir.delete(recursive: true));
    final store = ModStore(dir.path);
    final old = _mod('old', nexus: const NexusSource(modId: 5, fileId: 1));
    old.enabled = true;
    await store.add(old);
    final archive = ImportedArchive({
      'id': 'new1',
      'name': 'robes',
      'source': 'robes.zip',
      'files': [
        {'path': 'Override/a.tga', 'size': 3, 'sha1': 'x'},
      ],
    });
    final meta = jsonEncode({
      'name': 'Better Robes',
      'nexus': const NexusSource(modId: 5, fileId: 2, version: '2').toJson(),
      'replacing': 'old',
    });
    final mod = await NexusDownloads.addDownloaded(store, archive, meta);
    expect(store.mods.single.id, 'new1');
    expect(mod.name, 'Better Robes');
    expect(mod.nexus!.fileId, 2);
    expect(mod.enabled, isTrue);
    final plain = await NexusDownloads.addDownloaded(store, ImportedArchive({...archive.raw, 'id': 'n2'}), null);
    expect(plain.name, 'robes');
    expect(store.mods.length, 2);
  });
}

extension on NexusFile {
  NexusFile copyName(String n) =>
      NexusFile(fileId: fileId, name: n, version: version, fileName: fileName, category: category, sizeKb: sizeKb, uploaded: uploaded);
}

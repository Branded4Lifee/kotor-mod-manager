import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';

Mod _mod(String id) => Mod(id: id, name: id, source: '$id.zip', addedAt: 0, files: const [ModFile('Override/a.tga', 1, 'x')]);

Future<void> _files(ModStore s, String id) async {
  final f = File('${s.modDir(id)}/files/Override/a.tga');
  await f.parent.create(recursive: true);
  await f.writeAsBytes([1]);
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('store'));
  tearDown(() => tmp.delete(recursive: true));

  test('a second copy of the app never saves over a mod the first one added', () async {
    final a = ModStore(tmp.path);
    await a.load();
    final b = ModStore(tmp.path);
    await b.load();
    await _files(a, 'new1');
    await a.add(_mod('new1'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // b still has the old list, then saves (a switch flipped).
    await _files(b, 'old');
    await b.add(_mod('old'));
    final c = ModStore(tmp.path);
    await c.load();
    expect(c.mods.map((m) => m.id).toSet(), {'new1', 'old'});
    expect(await a.reloadIfChanged(), isTrue);
    expect(a.mods.map((m) => m.id).toSet(), {'new1', 'old'});
  });

  test('a removed mod is not merged back', () async {
    final a = ModStore(tmp.path);
    await a.load();
    await _files(a, 'm');
    await a.add(_mod('m'));
    final b = ModStore(tmp.path);
    await b.load();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await a.remove(a.mods.single);
    await b.save(); // b still lists m, but its files are gone
    final c = ModStore(tmp.path);
    await c.load();
    // b wrote its own stale entry; a's removal deleted the files, so a won't merge it back.
    expect(await a.reloadIfChanged(), isFalse);
  });

  test('mods that dropped off the list come back switched off', () async {
    final s = ModStore(tmp.path);
    await s.load();
    await _files(s, 'lost');
    final files = Directory('${s.modDir('lost')}/files');
    await Process.run('touch', ['-d', '1 hour ago', files.path]);
    await File('${s.modDir('lost')}/info.json').writeAsString('{"name":"Lost robes","source":"robes.zip"}');
    // Directory times can't always be set, so only check when it worked.
    if (DateTime.now().difference((await files.stat()).modified) < const Duration(minutes: 15)) return;
    final back = await s.recoverOrphans();
    expect(back, ['Lost robes']);
    expect(s.mods.single.enabled, isFalse);
    expect(s.mods.single.files.single.path, 'Override/a.tga');
  });

  test('adding the same mod twice keeps one entry', () async {
    final s = ModStore(tmp.path);
    await s.load();
    await s.add(_mod('x'));
    await s.add(_mod('x'));
    expect(s.mods.length, 1);
  });
}

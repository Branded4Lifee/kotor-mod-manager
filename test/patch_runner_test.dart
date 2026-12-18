import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';
import 'package:kotor_mod_manager/src/mods/sync_plan.dart';
import 'package:kotor_mod_manager/src/patcher/formats/twoda.dart';
import 'package:kotor_mod_manager/src/patcher/patch_runner.dart';

/// Puts [files] under the store's folder for a new mod and returns it.
Future<Mod> addMod(ModStore store, String id, Map<String, List<int>> files) async {
  final list = <ModFile>[];
  for (final e in files.entries) {
    final f = File('${store.modDir(id)}/files/${e.key}');
    await f.parent.create(recursive: true);
    await f.writeAsBytes(e.value);
    list.add(ModFile(e.key, e.value.length, '$id-${e.key}'));
  }
  final mod = Mod(id: id, name: id, source: '', addedAt: 0, files: list);
  mod.enabled = true;
  store.mods.add(mod);
  return mod;
}

List<int> text(String s) => s.codeUnits;

void main() {
  late Directory tmp;
  late ModStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('runner');
    store = ModStore(tmp.path);
    final base = TwoDA(['label'], ['0'], [['Bastila']]);
    final f = File('${tmp.path}/base/kotor1/2da/appearance.2da');
    await f.parent.create(recursive: true);
    await f.writeAsBytes(base.toBinary());
    await File('${tmp.path}/base/kotor1/manifest.json').writeAsString('{}');
  });

  tearDown(() => tmp.delete(recursive: true));

  test('installers run in order on top of each other and feed the sync plan', () async {
    await addMod(store, 'a', {
      'ModA/tslpatchdata/changes.ini': text('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=r\n[r]\nlabel=Carth\n'),
    });
    final b = await addMod(store, 'b', {
      'tslpatchdata/namespaces.ini':
          text('[Namespaces]\nNamespace1=one\nNamespace2=two\n[one]\nIniName=changes.ini\nName=One\n[two]\nIniName=changes.ini\nDataPath=Two\nName=Two\n'),
      'tslpatchdata/changes.ini': text('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=r\n[r]\nlabel=One\n'),
      'tslpatchdata/Two/changes.ini': text('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=r\n[r]\nlabel=Two\n'),
      'tslpatchdata/Two/extra.txt': text('x'),
    });
    b.patchOption = 'two';

    final runner = PatchRunner(store, 'kotor1');
    expect(await runner.haveBase, isTrue);
    expect((await runner.options(b)).map((o) => o.id), ['one', 'two']);
    final runs = await runner.run(store.mods);
    expect(runs.map((r) => r.failed), [false, false]);

    final out = TwoDA.read(Uint8List.fromList(await File('${runner.modOutDir('b')}/appearance.2da').readAsBytes()));
    expect([for (var i = 0; i < out.rowCount; i++) out.get(i, 'label')], ['Bastila', 'Carth', 'Two']);

    final patched = {for (final r in runs) r.mod.id: r.files};
    final plan = SyncPlan.build(store.mods, const {}, patched: patched);
    expect(plan.wanted['appearance.2da']!.mod.id, 'b');
    expect(plan.wanted['appearance.2da']!.source, '${runner.modOutDir('b')}/appearance.2da');
    expect(plan.conflicts['appearance.2da']!.map((m) => m.id), ['a', 'b']);

    final again = await runner.lastOutputs(store.mods);
    expect(again['b']!.single.sha1, patched['b']!.single.sha1);
    expect((await runner.savedLog(b))!.optionName, 'Two');
  });

  test('a failed installer leaves nothing behind', () async {
    final a = await addMod(store, 'a', {
      'tslpatchdata/changes.ini': text('[2DAList]\nTable0=missing.2da\n[missing.2da]\nAddRow0=r\n[r]\nlabel=x\n'),
    });
    final runs = await PatchRunner(store, 'kotor1').run(store.mods);
    expect(runs.single.failed, isTrue);
    expect(runs.single.files, isEmpty);
    expect(a.installable, isTrue);
  });

  test('several installer folders become options to pick from', () async {
    final m = await addMod(store, 'multi', {
      'Light Side/tslpatchdata/changes.ini': text('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=r\n[r]\nlabel=Light\n'),
      'Dark Side/tslpatchdata/changes.ini': text('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=r\n[r]\nlabel=Dark\n'),
    });
    expect(m.installerDirs, ['Dark Side/tslpatchdata', 'Light Side/tslpatchdata']);
    final runner = PatchRunner(store, 'kotor1');
    final options = await runner.options(m);
    expect(options.map((o) => o.name), ['Dark Side/tslpatchdata', 'Light Side/tslpatchdata']);
    m.patchOption = options[1].id;
    final runs = await runner.run(store.mods);
    expect(runs.single.failed, isFalse);
    final out = TwoDA.read(Uint8List.fromList(await File('${runner.modOutDir('multi')}/appearance.2da').readAsBytes()));
    expect(out.get(1, 'label'), 'Light');
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/layout.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/mods/profile.dart';
import 'package:kotor_mod_manager/src/mods/sync_plan.dart';

ModFile f(String path, [String sha = 'a']) => ModFile(path, 10, sha);

Mod mod(String id, List<ModFile> files, {bool enabled = true}) =>
    Mod(id: id, name: id, source: '$id.zip', addedAt: 0, files: files, enabled: enabled);

void main() {
  test('finds the override folder and ignores readmes', () {
    final m = mod('a', [f('My Mod/Readme.txt'), f('My Mod/Override/N_Bastila.TGA'), f('My Mod/Override/x.2da')]);
    expect(m.layout.kind, ModKind.loose);
    expect(m.roots, ['My Mod/Override']);
    expect(m.installFiles.keys, unorderedEquals(['n_bastila.tga', 'x.2da']));
  });

  test('installer-only mods install through their changes.ini', () {
    final m = mod('p', [f('Mod/tslpatchdata/changes.ini'), f('Mod/tslpatchdata/appearance.2da'), f('install.exe')]);
    expect(m.layout.kind, ModKind.patcher);
    expect(m.installable, isTrue);
    expect(m.patcherDir, 'Mod/tslpatchdata');
    expect(m.installFiles, isEmpty);
  });

  test('loose files next to an installer still count', () {
    final m = mod('p', [f('tslpatchdata/changes.ini'), f('tslpatchdata/a.2da'), f('Loose/b.tga')]);
    expect(m.layout.kind, ModKind.loose);
    expect(m.layout.hasPatcher, isTrue);
    expect(m.installFiles.keys, ['b.tga']);
  });

  test('overlapping option folders need a choice', () {
    final m = mod('o', [f('Option A/x.tga', '1'), f('Option B/x.tga', '2'), f('Option B/y.tga')]);
    expect(m.layout.needsChoice, isTrue);
    expect(m.roots, isEmpty);
    expect(m.installable, isFalse);
    m.roots = ['Option B'];
    expect(m.installFiles['x.tga']!.sha1, '2');
  });

  test('separate folders without overlap are all used', () {
    final m = mod('s', [f('Textures/a.tga'), f('Models/b.mdl'), f('Models/b.mdx'), f('Movies/c.bik')]);
    expect(m.roots, ['Models', 'Textures']);
    expect(m.installFiles.length, 3);
    expect(m.layout.skipped, ['Movies/c.bik']);
  });

  test('macOS junk folders are ignored', () {
    final m = mod('m', [f('__MACOSX/Override/._a.tga'), f('Override/a.tga')]);
    expect(m.roots, ['Override']);
  });

  test('plan copies new files, removes dropped ones and lets the later mod win', () {
    final a = mod('a', [f('Override/x.tga', '1'), f('Override/y.tga', '1')]);
    final b = mod('b', [f('Override/x.tga', '2')]);
    final installed = {
      'y.tga': const InstalledFile(modId: 'a', sha1: '1', size: 10),
      'old.tga': const InstalledFile(modId: 'gone', sha1: '9', size: 10),
    };
    final plan = SyncPlan.build([a, b], installed);
    expect(plan.copies.map((w) => '${w.name}:${w.mod.id}'), ['x.tga:b']);
    expect(plan.deletes, ['old.tga']);
    expect(plan.conflicts.map((k, v) => MapEntry(k, [for (final m in v) m.id])), {'x.tga': ['a', 'b']});
    expect(plan.lostBy(a).map((k, v) => MapEntry(k, v.id)), {'x.tga': 'b'});
    expect(plan.wonBy(b).keys, ['x.tga']);
    expect(plan.lostBy(b), isEmpty);
  });

  test('disabled mods are removed and nothing changes when up to date', () {
    final a = mod('a', [f('Override/x.tga', '1')], enabled: false);
    final installed = {'x.tga': const InstalledFile(modId: 'a', sha1: '1', size: 10)};
    expect(SyncPlan.build([a], installed).deletes, ['x.tga']);
    a.enabled = true;
    expect(SyncPlan.build([a], installed).isEmpty, isTrue);
  });

  test('mods survive a round trip through JSON', () {
    final a = mod('a', [f('Option A/x.tga'), f('Option B/x.tga')]);
    a.roots = ['Option A'];
    final back = Mod.fromJson(a.toJson());
    expect(back.roots, ['Option A']);
    expect(back.enabled, isTrue);
    expect(back.files.length, 2);
  });

  test('a missing file is copied again and keeps its backup', () {
    final a = mod('a', [f('Override/x.tga', '1')]);
    final installed = {'x.tga': const InstalledFile(modId: 'a', sha1: SyncPlan.missing, size: 10, backedUp: true)};
    final plan = SyncPlan.build([a], installed);
    expect(plan.copies.single.name, 'x.tga');
  });

  test('profiles restore order, switches and options', () {
    final a = mod('a', [f('Override/x.tga')]);
    final b = mod('b', [f('A/y.tga', '1'), f('B/y.tga', '2')]);
    b.roots = ['B'];
    final mods = [a, b];
    final p = Profile.fromJson(Profile.capture('Main', mods).toJson());
    final c = mod('c', [f('Override/z.tga')]);
    mods
      ..clear()
      ..addAll([c, b, a]);
    a.enabled = false;
    b.roots = ['A'];
    p.applyTo(mods);
    expect(mods.map((m) => m.id), ['a', 'b', 'c']);
    expect(a.enabled, isTrue);
    expect(b.roots, ['B']);
    expect(c.enabled, isFalse);
  });
}

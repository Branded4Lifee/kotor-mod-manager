import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/layout.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/mods/mod_store.dart';
import 'package:kotor_mod_manager/src/mods/obb_mods.dart';
import 'package:kotor_mod_manager/src/mods/sync_plan.dart';
import 'package:kotor_mod_manager/src/patcher/patch_runner.dart';

void main() {
  test('files the patch OBB keeps in its override folder go into the OBB', () {
    final store = ModStore('/app');
    final m = Mod(
      id: 'pic',
      name: 'Menu picture',
      source: 'p.zip',
      addedAt: 0,
      enabled: true,
      files: const [
        ModFile('override/and_main_bg.tga', 10, 'a'),
        ModFile('override/p_bastilabb.tga', 20, 'b'),
      ],
    );
    final patched = <String, List<PatchedFile>>{
      'pic': [const PatchedFile('mainmenu16x12.gui', '/out/mainmenu16x12.gui', 5, 'c')],
    };
    final dropped = <String, Set<String>>{};
    ObbMods.routeOverride(store, [m], patched, dropped, {'and_main_bg.tga', 'mainmenu16x12.gui'});
    final plan = SyncPlan.build([m], const {}, patched: patched, dropped: dropped);
    expect(plan.wanted.keys.toSet(), {'p_bastilabb.tga', 'override/and_main_bg.tga', 'override/mainmenu16x12.gui'});
    expect(isObbKey('override/and_main_bg.tga'), isTrue);
    expect(isObbKey('p_bastilabb.tga'), isFalse);
    expect(ObbMods.obbNameOf('override/and_main_bg.tga', {'override/and_main_bg.tga': 'override/and_main_bg.tga'}),
        'override/and_main_bg.tga');
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/menu_note.dart';
import 'package:kotor_mod_manager/src/mods/mod.dart';
import 'package:kotor_mod_manager/src/patcher/formats/gff.dart';

GffStruct _extent(int l, int t, int w, int h) => GffStruct()
  ..set('LEFT', GffType.int32, l)
  ..set('TOP', GffType.int32, t)
  ..set('WIDTH', GffType.int32, w)
  ..set('HEIGHT', GffType.int32, h);

GffStruct _control(int type, String tag, int id, {String? text}) {
  final c = GffStruct()
    ..set('CONTROLTYPE', GffType.int32, type)
    ..set('TAG', GffType.string, tag)
    ..set('ID', GffType.int32, id)
    ..set('EXTENT', GffType.struct, _extent(10, 10, 200, 30))
    ..set('BORDER', GffType.struct, GffStruct()..set('FILL', GffType.resref, 'blue'));
  if (text != null) {
    c.set(
        'TEXT',
        GffType.struct,
        GffStruct()
          ..set('TEXT', GffType.string, text)
          ..set('FONT', GffType.resref, 'fnt_galahad14')
          ..set('ALIGNMENT', GffType.dword, 18));
  }
  return c;
}

Gff _menu() => Gff(
    'GUI ',
    GffStruct(0xFFFFFFFF)
      ..set('TAG', GffType.string, 'mainmenu')
      ..set('EXTENT', GffType.struct, _extent(0, 0, 1280, 720))
      ..set('CONTROLS', GffType.list, [
        _control(6, 'BTN_NEWGAME', 1, text: 'New Game'),
        _control(6, 'BTN_LOADGAME', 2, text: 'Load Game'),
        _control(4, 'LBL_VERSION', 3, text: '1.0'),
      ]));

Mod _mod(String name, int at, bool on) =>
    Mod.fromJson({'id': name, 'name': name, 'source': '$name.zip', 'addedAt': at, 'files': [], 'enabled': on});

void main() {
  test('menu line says how many mods are on and the latest three', () {
    final mods = [
      _mod('Old', 1, true),
      _mod('Off', 9, false),
      _mod('B', 3, true),
      _mod('C', 4, true),
      _mod('A really long mod name that goes on and on', 5, true),
    ];
    expect(MenuNote.text(mods), 'KOTOR Mod Manager: 4 mods on\nLatest: A really long mod name that…, C, B');
  });

  test('finds the main menu and adds one label, copied from a label in it', () {
    final gui = _menu();
    expect(MenuNote.isMainMenu(gui), isTrue);
    MenuNote.addLabel(gui, 'first');
    final back = Gff.read(MenuNote.addLabel(gui, 'second').write());
    final labels = MenuNote.controls(back.root).where((c) => c['TAG'] == MenuNote.tag).toList();
    expect(labels, hasLength(1));
    final l = labels.single;
    expect(l['CONTROLTYPE'], 4);
    expect(l['ID'], 4);
    expect(l['BORDER'], isNull);
    final text = l['TEXT'] as GffStruct;
    expect(text['TEXT'], 'second');
    expect(text['FONT'], 'fnt_galahad14');
    final e = l['EXTENT'] as GffStruct;
    expect(e['LEFT'], 26);
    expect((e['TOP'] as int) + (e['HEIGHT'] as int), lessThan(720));
    expect(MenuNote.isMainMenu(Gff('GUI ', GffStruct()..set('CONTROLS', GffType.list, <GffStruct>[]))), isFalse);
  });

  test('a layout named mainmenu counts as the main menu', () {
    expect(MenuNote.isMainMenuName('override/mainmenu.gui'), isTrue);
    expect(MenuNote.isMainMenuName('override/MainMenu16x12.gui'), isTrue);
    expect(MenuNote.isMainMenuName('override/mainmenu_bg.tga'), isTrue);
    expect(MenuNote.isMainMenuName('override/options.gui'), isFalse);
  });

  test('the line stays on screen when a full-screen picture label comes first', () {
    final bg = _control(4, 'LBL_3DVIEW', 1, text: '')
      ..set('EXTENT', GffType.struct, _extent(0, 0, 1024, 768));
    (bg['TEXT'] as GffStruct).set('FONT', GffType.resref, 'fnt_console');
    final gui = Gff(
        'GUI ',
        GffStruct(0xFFFFFFFF)
          ..set('EXTENT', GffType.struct, _extent(0, 0, 1024, 768))
          ..set('CONTROLS', GffType.list, [
            bg,
            _control(6, 'BTN_LOADGAME', 2, text: 'Load'),
            _control(6, 'BTN_NEWGAME', 3, text: 'New'),
          ]));
    MenuNote.addLabel(gui, 'line');
    final label = MenuNote.controls(gui.root).firstWhere((c) => c['TAG'] == MenuNote.tag);
    final e = label['EXTENT'] as GffStruct;
    expect(e['TOP'] as int, greaterThanOrEqualTo(0));
    expect((e['TOP'] as int) + (e['HEIGHT'] as int), lessThanOrEqualTo(768));
    expect(e['HEIGHT'], 60);
    expect((label['TEXT'] as GffStruct)['FONT'], 'fnt_galahad14');
  });
}

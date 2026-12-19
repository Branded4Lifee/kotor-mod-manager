import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/nwscript/ncs.dart';
import 'package:kotor_mod_manager/src/patcher/formats/binary.dart';
import 'package:kotor_mod_manager/src/patcher/formats/erf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/gff.dart';
import 'package:kotor_mod_manager/src/patcher/formats/res_type.dart';
import 'package:kotor_mod_manager/src/patcher/formats/ssf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/tlk.dart';
import 'package:kotor_mod_manager/src/patcher/formats/twoda.dart';
import 'package:kotor_mod_manager/src/patcher/ini.dart';
import 'package:kotor_mod_manager/src/patcher/namespaces.dart';
import 'package:kotor_mod_manager/src/patcher/patcher.dart';

class MemIO implements PatchIO {
  final overrideFiles = <String, Uint8List>{};
  final baseFiles = <String, Uint8List>{};
  final mod = <String, Uint8List>{};
  final scripts = <String, Uint8List>{};
  final modules = <String, Map<String, Uint8List>>{};
  Tlk? tlk;

  @override
  Future<Uint8List?> baseModuleFile(String archive, String name) async => modules[archive]?[name];

  @override
  Future<Uint8List?> baseScript(String name) async => scripts[name];
  @override
  Future<Uint8List?> inOverride(String name) async => overrideFiles[name];
  @override
  Future<Uint8List?> base(String name) async => baseFiles[name];
  @override
  Future<Uint8List?> modFile(String name) async => mod[name];
  @override
  Future<Tlk?> dialogTlk() async => tlk;
}

TwoDA appearance() => TwoDA(
      ['label', 'race', 'modela'],
      ['0', '1'],
      [
        ['Bastila', 'P_Bast', 'P_BastBB'],
        ['Carth', 'P_Carth', 'P_CarthBB'],
      ],
    );

Future<PatchResult> run(String ini, MemIO io) => Patcher(IniFile.parse(ini), io).run();

void main() {
  test('ini reader ignores case and comments', () {
    final ini = IniFile.parse('; note\n[Settings]\nKey=Value = x\n[settings]\nOther=1\n');
    expect(ini['SETTINGS']!['key'], 'Value = x');
    expect(ini['settings']!['other'], '1');
  });

  test('namespaces list the install options', () {
    final opts = PatchOption.listFrom(IniFile.parse(
        '[Namespaces]\nNamespace1=light\nNamespace2=dark\n[light]\nIniName=changes.ini\nDataPath=Light Side\nName=Light\n[dark]\nIniName=dark.ini\nName=Dark\nDescription=Evil\n'));
    expect(opts.map((o) => o.id), ['light', 'dark']);
    expect(opts.first.dataPath, 'Light Side');
    expect(opts.last.iniName, 'dark.ini');
    expect(opts.last.description, 'Evil');
  });

  test('2DA rows: add, change, copy, column, tokens and exclusive', () async {
    final io = MemIO()..baseFiles['appearance.2da'] = appearance().toBinary();
    final r = await run('''
[2DAList]
Table0=appearance.2da
[appearance.2da]
AddRow0=new_row
ChangeRow0=fix_carth
CopyRow0=copy_bast
AddRow1=again
AddColumn0=col
[new_row]
label=Juhani
race=P_Juhani
2DAMEMORY1=RowIndex
[fix_carth]
RowLabel=1
modela=P_CarthNew
[copy_bast]
RowIndex=0
label=Bastila2
2DAMEMORY2=RowLabel
[again]
ExclusiveColumn=label
label=Juhani
modela=2DAMEMORY1
[col]
ColumnLabel=newcol
DefaultValue=****
I0=yes
L1=2DAMEMORY2
2DAMEMORY3=I0
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    final t = TwoDA.read(r.override['appearance.2da']!);
    expect(t.rowCount, 4);
    expect(t.get(2, 'race'), 'P_Juhani');
    expect(t.get(2, 'modela'), '2', reason: 'exclusive row was updated, not added again');
    expect(t.get(1, 'modela'), 'P_CarthNew');
    expect(t.get(3, 'race'), 'P_Bast');
    expect(t.get(3, 'label'), 'Bastila2');
    expect(t.rowLabels[3], '3');
    expect(t.get(0, 'newcol'), 'yes');
    expect(t.get(1, 'newcol'), '3');
    expect(t.get(2, 'newcol'), '');
  });

  test('earlier mods in override come before the base copy', () async {
    final changed = appearance()..addRow('2', {'label': 'Mission'});
    final io = MemIO()
      ..baseFiles['appearance.2da'] = appearance().toBinary()
      ..overrideFiles['appearance.2da'] = changed.toBinary();
    final r = await run('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nAddRow0=a\n[a]\nlabel=Zaalbar\nRowLabel=high()\n', io);
    final t = TwoDA.read(r.override['appearance.2da']!);
    expect(t.rowCount, 4);
    expect(t.rowLabels.last, '3');
  });

  test('TLK lines get StrRefs that later sections use', () async {
    final append = Tlk()..append(TlkEntry('New item'))..append(TlkEntry('Its description'));
    final io = MemIO()
      ..tlk = (Tlk()..append(TlkEntry('a'))..append(TlkEntry('b')))
      ..mod['append.tlk'] = append.write()
      ..baseFiles['appearance.2da'] = appearance().toBinary();
    final r = await run('''
[TLKList]
StrRef0=1
StrRef1=0
[2DAList]
Table0=appearance.2da
[appearance.2da]
ChangeRow0=c
[c]
RowIndex=0
race=StrRef1
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    expect(r.tlk!.entries.length, 4);
    expect(r.tlk!.entries[2].text, 'Its description');
    expect(r.tlk!.entries[3].text, 'New item');
    expect(TwoDA.read(r.override['appearance.2da']!).get(0, 'race'), '3');
    expect(io.tlk!.entries.length, 2, reason: 'the base copy is left alone');
  });

  test('install list: File keeps, Replace overwrites, modules get the file', () async {
    final module = Erf(fileType: 'MOD ')..put(ResKey('module', 2014), Uint8List(1));
    final io = MemIO()
      ..overrideFiles['a.tga'] = Uint8List(1)
      ..mod['a.tga'] = Uint8List(2)
      ..mod['b.tga'] = Uint8List(3)
      ..mod['c.uti'] = Uint8List(4)
      ..mod['danm13.mod'] = module.write();
    final r = await run('''
[InstallList]
install_folder0=Override
install_folder1=Modules\\danm13.mod
[install_folder0]
File0=a.tga
Replace0=b.tga
[install_folder1]
File0=c.uti
''', io);
    expect(r.override.containsKey('a.tga'), isFalse);
    expect(r.override['b.tga']!.length, 3);
    expect(r.log.any((l) => l.level == PatchLevel.warning && l.text.contains('a.tga')), isTrue);
    final mod = Erf.read(r.modules['danm13.mod']!);
    expect(mod.find(ResKey('c', 2025))!.data.length, 4);
  });

  test('GFF: change fields, localized text and add structs to lists', () async {
    final item = GffStruct()
      ..set('Tag', GffType.string, 'old')
      ..set('Cost', GffType.dword, 10)
      ..set('LocalizedName', GffType.locString, LocString(strRef: 5))
      ..set('Description', GffType.locString, LocString(strRef: 5))
      ..set('PropertiesList', GffType.list, <GffStruct>[]);
    final io = MemIO()
      ..mod['item.uti'] = Gff('UTI ', item).write()
      ..tlk = (Tlk()..append(TlkEntry('x')))
      ..mod['append.tlk'] = (Tlk()..append(TlkEntry('Name'))).write();
    final r = await run('''
[TLKList]
StrRef0=0
[GFFList]
File0=item.uti
[item.uti]
Tag=new_tag
Cost=250
LocalizedName(strref)=StrRef0
Description(lang0)=Fancy Blade
AddField0=prop
[prop]
FieldType=Struct
Path=PropertiesList
TypeId=0
2DAMEMORY4=ListIndex
AddField0=propname
[propname]
FieldType=Word
Label=PropertyName
Value=45
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    final g = Gff.read(r.override['item.uti']!).root;
    expect(g['Tag'], 'new_tag');
    expect(g['Cost'], 250);
    // The new line's text is written into the item, for the Android game.
    final name = g['LocalizedName'] as LocString;
    expect(name.strRef, -1);
    expect(name.strings[0], 'Name');
    expect(name.strings[1], 'Name');
    expect((g['Description'] as LocString).strings[0], 'Fancy Blade');
    expect(r.tlk!.entries[1].text, 'Name', reason: 'dialog.tlk still gets the line');
    final props = g['PropertiesList'] as List<GffStruct>;
    expect(props.single['PropertyName'], 45);
  });

  test('SSF slots by name, scripts without a compiler, missing tokens fail', () async {
    final io = MemIO()
      ..mod['c.ssf'] = Ssf(List.filled(28, -1)).write()
      ..mod['k_hello.ncs'] = Uint8List(3)
      ..tlk = Tlk()
      ..mod['append.tlk'] = (Tlk()..append(TlkEntry('Yell'))).write();
    final r = await run('''
[TLKList]
StrRef0=0
[CompileList]
File0=k_hello.nss
File1=k_bye.nss
[SSFList]
File0=c.ssf
[c.ssf]
Battlecry 1=StrRef0
Poisoned=7
''', io);
    expect(Ssf.read(r.override['c.ssf']!).slots[0], 0);
    expect(Ssf.read(r.override['c.ssf']!).slots[27], 7);
    expect(r.override.containsKey('k_hello.ncs'), isTrue);
    expect(r.uncompiled, ['k_bye.nss']);

    final bad = await run('[2DAList]\nTable0=appearance.2da\n[appearance.2da]\nChangeRow0=c\n[c]\nRowIndex=0\nrace=2DAMEMORY9\n',
        MemIO()..baseFiles['appearance.2da'] = appearance().toBinary());
    expect(bad.failed, isTrue);
    expect(bad.override, isEmpty);
  });

  test('HACKList writes a value high byte first', () async {
    final io = MemIO()..mod['s.ncs'] = Uint8List(8);
    final r = await run('[HACKList]\nFile0=s.ncs\n[s.ncs]\n4=258\n', io);
    expect(r.override['s.ncs'], [0, 0, 0, 0, 1, 2, 0, 0]);
  });

  test('text is kept as single bytes', () {
    expect(decodeText(encodeText('Café')), 'Café');
  });

  test('CompileList compiles scripts with includes from the mod and the game', () async {
    final io = MemIO()
      ..scripts['nwscript.nss'] = encodeText('int TRUE = 1;\nvoid PrintInteger(int n);\n')
      ..scripts['k_inc_base.nss'] = encodeText('int Base() { return TRUE; }')
      ..mod['k_my_script.nss'] = encodeText('#include "k_inc_base"\n#include "my_inc"\nvoid main() { PrintInteger(Base() + Mine()); }')
      ..mod['my_inc.nss'] = encodeText('int Mine() { return 2; }')
      ..mod['broken.nss'] = encodeText('void main() { Nope(); }')
      ..mod['broken.ncs'] = Uint8List.fromList([1, 2, 3]);
    final r = await run('[CompileList]\nFile0=k_my_script.nss\nFile1=broken.nss\nFile2=gone.nss\n', io);
    expect(r.failed, isFalse);
    expect(disassemble(r.override['k_my_script.ncs']!).map((i) => Op.names[i.op]), contains('ACTION'));
    expect(r.override['broken.ncs'], [1, 2, 3]);
    expect(r.uncompiled, ['gone.nss']);
    expect(r.log.map((l) => l.text).join('\n'), contains('Unknown function Nope'));
  });

  test('scripts get the numbers the install stored, includes too', () async {
    final io = MemIO()
      ..scripts['nwscript.nss'] = encodeText('void PrintInteger(int n);\n')
      ..mod['k_inc_constant.nss'] = encodeText('int FEAT_KILLER = #2DAMEMORY18#;\nint LINE = #StrRef5#;')
      ..mod['fp_x.nss'] = encodeText('#include "k_inc_constant"\nvoid main() { PrintInteger(FEAT_KILLER + LINE + #2DAMEMORY18#); }');
    final p = Patcher(IniFile.parse('[CompileList]\nFile0=fp_x.nss\n'), io)
      ..memory[18] = '3022'
      ..strRefs[5] = 42;
    expect(p.fillTokens('x = #2damemory18#; y = #StrRef5#; z = #2DAMEMORY9#;'), 'x = 3022; y = 42; z = #2DAMEMORY9#;');
    final r = await p.run();
    expect(r.override.containsKey('fp_x.ncs'), isTrue);
    expect(r.uncompiled, isEmpty);
  });

  test('a GFF patch aimed at one of the game\'s own modules goes to override', () async {
    // A stand-in for Trask's conversation: 74 entries and 3 replies.
    GffStruct entry(int i) => GffStruct(i)..set('RepliesList', GffType.list, <GffStruct>[]);
    final dlg = Gff('DLG ', GffStruct(0xffffffff)
      ..set('EntryList', GffType.list, [for (var i = 0; i < 74; i++) entry(i)])
      ..set('ReplyList', GffType.list, [for (var i = 0; i < 3; i++) GffStruct(i)]));
    final rim = Rim([ArchiveEntry(ResKey('end_trask01', ResType.fromExtension('dlg')!), dlg.write())]);
    final archive = readModuleArchive(rim.write());

    final io = MemIO()
      ..mod['axoli_skipspire.ncs'] = Uint8List.fromList([1, 2, 3])
      ..modules['end_m01aa_s.rim'] = {
        for (final e in archive.entries) e.key.fileName: e.value,
      };
    final result = await run(File('test/fixtures/axoli_changes.ini').readAsStringSync(), io);

    expect(result.log.where((l) => l.level == PatchLevel.error), isEmpty);
    expect(result.modules, isEmpty);
    expect(result.override.keys, containsAll(['axoli_skipspire.ncs', 'end_trask01.dlg']));
    final out = Gff.read(result.override['end_trask01.dlg']!);
    final replies = out.root.field('ReplyList')!.value as List<GffStruct>;
    expect(replies, hasLength(4));
    expect(replies.last.field('Script')!.value, 'axoli_skipspire');
    final links = out.root.resolve('EntryList\\73\\RepliesList')!.value as List<GffStruct>;
    expect(links, hasLength(1));
    expect(links.single.field('Index')!.value, 3);
  });

  test('without the game\'s module, a GFF patch says to copy base files again', () async {
    final io = MemIO()..mod['axoli_skipspire.ncs'] = Uint8List.fromList([1]);
    final result = await run(File('test/fixtures/axoli_changes.ini').readAsStringSync(), io);
    expect(result.log.where((l) => l.level == PatchLevel.error).single.text, contains('copy them in again'));
  });

  test('TLK files: append with tokens, replace existing lines', () async {
    final io = MemIO()
      ..tlk = (Tlk()..append(TlkEntry('zero'))..append(TlkEntry('one'))..append(TlkEntry('two')))
      ..mod['extra.tlk'] = (Tlk()..append(TlkEntry('added'))).write()
      ..mod['fix.tlk'] = (Tlk()..append(TlkEntry('ONE fixed'))..append(TlkEntry('TWO fixed'))).write();
    final r = await run('''
[TLKList]
AppendFile0=extra.tlk
ReplaceFile0=fix.tlk
[extra.tlk]
StrRef3=0
[fix.tlk]
1=0
StrRef2=1
[2DAList]
Table0=appearance.2da
[appearance.2da]
ChangeRow0=c
[c]
RowIndex=0
race=StrRef3
''', io..baseFiles['appearance.2da'] = appearance().toBinary());
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    expect(r.tlk!.entries.map((e) => e.text), ['zero', 'ONE fixed', 'TWO fixed', 'added']);
    expect(TwoDA.read(r.override['appearance.2da']!).get(0, 'race'), '3');
  });

  test('GFF: !FieldPath and field values go into tokens, !ReplaceFile and base copies', () async {
    final base = GffStruct()
      ..set('Tag', GffType.string, 'vanilla')
      ..set('Cost', GffType.dword, 77)
      ..set('List', GffType.list, <GffStruct>[GffStruct()]);
    final io = MemIO()..baseFiles['thing.uti'] = Gff('UTI ', base).write();
    final r = await run(r'''
[GFFList]
File0=thing.uti
[thing.uti]
2DAMEMORY1=Cost
AddField0=newstruct
AddField1=intostruct
[newstruct]
FieldType=Struct
Path=List
TypeId=3
2DAMEMORY2=!FieldPath
[intostruct]
FieldType=DWORD
Path=2DAMEMORY2
Label=Copied
Value=2DAMEMORY1
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    final g = Gff.read(r.override['thing.uti']!).root;
    expect(g['Tag'], 'vanilla');
    final list = g['List'] as List<GffStruct>;
    expect(list, hasLength(2));
    expect(list[1]['Copied'], 77);

    io.overrideFiles['thing.uti'] = r.override['thing.uti']!;
    io.mod['thing.uti'] = Gff('UTI ', GffStruct()..set('Tag', GffType.string, 'mine')).write();
    final fresh = await run('[GFFList]\nFile0=thing.uti\n[thing.uti]\n!ReplaceFile=1\nTag=patched\n', io);
    final f = Gff.read(fresh.override['thing.uti']!).root;
    expect(f['Tag'], 'patched');
    expect(f['List'], isNull);
  });

  test('GFF: a token holding a field path sets that field, as dialogs link new entries', () async {
    final dlg = GffStruct()
      ..set('EntryList', GffType.list, <GffStruct>[GffStruct(), GffStruct()])
      ..set('ReplyList', GffType.list, <GffStruct>[GffStruct()..set('EntriesList', GffType.list, <GffStruct>[])]);
    final io = MemIO()..baseFiles['talk.dlg'] = Gff('DLG ', dlg).write();
    final r = await run(r'''
[GFFList]
File0=talk.dlg
[talk.dlg]
AddField0=link
AddField1=entry
2DAMEMORY130=2DAMEMORY131
[link]
FieldType=Struct
Path=ReplyList\0\EntriesList
TypeId=0
AddField0=linkindex
[linkindex]
FieldType=DWORD
Label=Index
Value=0
2DAMEMORY130=!FieldPath
[entry]
FieldType=Struct
Path=EntryList
TypeId=ListIndex
2DAMEMORY131=ListIndex
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    final g = Gff.read(r.override['talk.dlg']!).root;
    expect((g['EntryList'] as List), hasLength(3));
    final link = ((g['ReplyList'] as List<GffStruct>)[0]['EntriesList'] as List<GffStruct>).single;
    expect(link['Index'], 2);
  });

  test('GFF: a token with no field path just takes the other token, as in Jedi from the Start', () async {
    final dlg = GffStruct()..set('EntryList', GffType.list, <GffStruct>[GffStruct()]);
    final io = MemIO()..baseFiles['talk.dlg'] = Gff('DLG ', dlg).write();
    final r = await run(r'''
[GFFList]
File0=talk.dlg
[talk.dlg]
AddField0=entry
2DAMEMORY223=2DAMEMORY213
[entry]
FieldType=Struct
Path=EntryList
TypeId=ListIndex
2DAMEMORY213=ListIndex
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    expect((Gff.read(r.override['talk.dlg']!).root['EntryList'] as List), hasLength(2));
  });

  test('GFF: !ReplaceFile=1 inside a module starts from the mod\'s copy, as Jedi from the Start\'s opening', () async {
    GffStruct dlg(int entries) => GffStruct()
      ..set('EntryList', GffType.list, <GffStruct>[for (var i = 0; i < entries; i++) GffStruct()]);
    final area = Erf(entries: [ArchiveEntry(ResKey.fromFileName('talk.dlg')!, Gff('DLG ', dlg(1)).write())]);
    final io = MemIO()
      ..mod['area.mod'] = area.write()
      ..mod['talk.dlg'] = Gff('DLG ', dlg(3)).write();
    final r = await run(r'''
[InstallList]
install_folder0=Modules
[install_folder0]
File0=area.mod
[GFFList]
File0=talk.dlg
[talk.dlg]
!ReplaceFile=1
!Destination=Modules\area.mod
''', io);
    expect(r.failed, isFalse, reason: r.log.join('\n'));
    final out = Erf.read(r.modules['area.mod']!).find(ResKey.fromFileName('talk.dlg')!)!;
    expect((Gff.read(out.data).root['EntryList'] as List), hasLength(3));
  });

  test('HACKList: hex offsets and sized values', () async {
    final io = MemIO()..mod['s.ncs'] = Uint8List(8);
    final r = await run('[HACKList]\nFile0=s.ncs\n[s.ncs]\n0x1=u8:255\n2=u32:0x01020304\n', io);
    expect(r.override['s.ncs'], [0, 255, 1, 2, 3, 4, 0, 0]);
  });

  test('Required: a missing file is a warning, InstallList reads !SourceFolder', () async {
    final io = MemIO()..mod['extra/a.tga'] = Uint8List(1);
    final r = await run('''
[Settings]
Required=needed.2da
[InstallList]
install_folder0=Override
[install_folder0]
!SourceFolder=extra
File0=a.tga
''', io);
    expect(r.failed, isFalse);
    expect(r.log.any((l) => l.level == PatchLevel.warning && l.text.contains('needed.2da')), isTrue);
    expect(r.override.keys, ['a.tga']);
  });

  test('InstallList puts music, voice, movies and new modules in their folders', () async {
    final io = MemIO()
      ..mod['mus_new.wav'] = Uint8List.fromList([1])
      ..mod['vo_1.wav'] = Uint8List.fromList([2])
      ..mod['intro.bik'] = Uint8List.fromList([3])
      ..mod['newarea.mod'] = Erf().write();
    final r = await run('''
[InstallList]
install_folder0=StreamMusic
install_folder1=StreamWaves\\end_m01aa
install_folder2=Movies
install_folder3=Modules
[install_folder0]
File0=mus_new.wav
[install_folder1]
File0=vo_1.wav
[install_folder2]
File0=intro.bik
[install_folder3]
File0=newarea.mod
''', io);
    expect(r.folders.keys, unorderedEquals(['streammusic/mus_new.wav', 'streamwaves/end_m01aa/vo_1.wav', 'movies/intro.bik']));
    expect(r.modules.keys, ['newarea.mod']);
    expect(r.override, isEmpty);
  });

  test('a module an earlier mod installed is changed in place', () async {
    final earlier = Erf()..put(ResKey('old', ResType.fromExtension('utc')!), Uint8List.fromList([9]));
    final io = MemIO()
      ..overrideFiles['modules/newarea.mod'] = earlier.write()
      ..mod['extra.uti'] = Uint8List.fromList([7]);
    final r = await run('''
[InstallList]
install_folder0=Modules\\newarea.mod
[install_folder0]
File0=extra.uti
''', io);
    final out = Erf.read(r.modules['newarea.mod']!);
    expect(out.entries.map((e) => e.key.fileName), unorderedEquals(['old.utc', 'extra.uti']));
  });

  test('numbers written with a comma for the decimal point', () {
    expect(parseNumber('6,12323426292584E-17'), closeTo(6.12323426292584E-17, 1e-30));
    expect(parseNumber(' -1.5 '), -1.5);
    expect(parseNumber('1,2,3'), isNull);
    expect(parseWhole('5.0'), 5);
    expect(parseWhole('5,5'), isNull);
  });
}

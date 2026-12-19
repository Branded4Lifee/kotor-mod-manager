import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/folder_test.dart';
import 'package:kotor_mod_manager/src/nwscript/compiler.dart';
import 'package:kotor_mod_manager/src/patcher/formats/erf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/gff.dart';
import 'package:kotor_mod_manager/src/patcher/formats/res_type.dart';

GffStruct line(String label, int strRef) =>
    GffStruct(0, [GffField('Text', GffType.locString, LocString(strRef: strRef)), GffField('Speaker', GffType.string, label)]);

void main() {
  test('every dialog line in a module becomes the test line', () {
    final dlg = Gff('DLG ', GffStruct(-1, [
      GffField('EntryList', GffType.list, [line('trask', 100), line('trask', 101)]),
      GffField('ReplyList', GffType.list, [line('', 200)]),
    ]));
    final rim = Rim([
      ArchiveEntry(ResKey('end_trask', ResType.fromExtension('dlg')!), dlg.write()),
      ArchiveEntry(ResKey('end_m01aa', ResType.fromExtension('git')!), Uint8List.fromList([1, 2, 3])),
    ]);
    final names = <String>[];
    final out = FolderTest.markDialogs(rim.write(), names)!;
    expect(names, ['end_trask.dlg']);
    final back = Rim.read(out);
    expect(back.entries.length, 2);
    final g = Gff.read(back.find(ResKey('end_trask', ResType.fromExtension('dlg')!))!.data);
    final entries = g.root['EntryList'] as List<GffStruct>;
    final text = entries.first['Text'] as LocString;
    expect(text.strRef, -1);
    expect(text.strings[0], FolderTest.testLine);
    expect(((g.root['ReplyList'] as List<GffStruct>).first['Text'] as LocString).strings[0], FolderTest.testReply);
    expect(back.find(ResKey('end_m01aa', ResType.fromExtension('git')!))!.data, [1, 2, 3]);
  });

  test('an archive without dialogs is left alone', () {
    final rim = Rim([ArchiveEntry(ResKey('x', ResType.fromExtension('git')!), Uint8List(4))]);
    expect(FolderTest.markDialogs(rim.write(), []), isNull);
  });

  test('the test tone is a plain PCM wav', () {
    final w = FolderTest.toneWav();
    expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(w.sublist(8, 16)), 'WAVEfmt ');
    expect(w.length, 44 + 44100 * 2);
  });

  test('the beeping tone has gaps and the steady one has none', () {
    final b = FolderTest.toneWav(beeps: true);
    final quiet = ByteData.sublistView(b).getInt16(44 + 2 * 22050 ~/ 5 * 1 + 200, Endian.little);
    expect(quiet, 0);
    expect(FolderTest.describeAudio(b), 'WAV, PCM, 1 channels, 22050 Hz, 16 bits');
  });

  test('audio kinds are told apart by their first bytes', () {
    expect(FolderTest.describeAudio(Uint8List.fromList([0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0, 0, 0, 0])), 'MP3');
    expect(FolderTest.describeAudio(Uint8List.fromList([0xff, 0xfb, 0x90, 0, 0, 0, 0, 0, 0, 0, 0, 0])), 'MP3');
    expect(FolderTest.describeAudio(Uint8List(12)), 'unknown');
  });

  test('path text is picked out of a code file', () {
    final bytes = Uint8List.fromList([
      0, ...'%s/streammusic/%s.wav'.codeUnits, 0, 1, ...'hello world'.codeUnits, 0, ...'Override'.codeUnits, 0,
      ...'_ZN9CExoSound14SetMusicVolumeEfi'.codeUnits, 0, ...'g_fmod_mainObb'.codeUnits, 0,
    ]);
    expect(FolderTest.pathStrings(bytes), ['%s/streammusic/%s.wav', 'Override']);
  });

  test('log lines about files and failures are picked out', () {
    expect(FolderTest.logLines(['Starting', 'Failed to open streammusic/04.wav', 'ok']), ['Failed to open streammusic/04.wav']);
  });

  test('model check names the PC layout', () {
    final b = ByteData(60)
      ..setUint32(4, 48, Endian.little)
      ..setUint32(8, 100, Endian.little)
      ..setUint32(12, 4273776, Endian.little)
      ..setUint32(16, 4216096, Endian.little);
    final bytes = b.buffer.asUint8List();
    bytes.setRange(20, 25, 'c_rat'.codeUnits);
    expect(FolderTest.describeModel(bytes, mdxSize: 100), contains('same layout as PC KOTOR 1'));
    expect(FolderTest.describeModel(bytes, mdxSize: 100), contains('name "c_rat"'));
    b.setUint32(12, 1, Endian.little);
    expect(FolderTest.describeModel(bytes), contains('NOT the PC KOTOR 1 layout'));
  });

  test('finds the scripts that open a store and the dialog lines that run them', () {
    const nw = 'void PrintString(string s);\nobject GetObjectByTag(string sTag, int nNth=0);\n'
        'object GetPCSpeaker();\nvoid OpenStore(object oStore, object oPC, int nBonusMarkUp=0, int nBonusMarkDown=0);\n';
    final ncs = NwCompiler(nwscript: nw, include: (_) => null)
        .compile('void main() { OpenStore(GetObjectByTag("Larrim_Store"), GetPCSpeaker()); }', 't.nss');
    final dlg = Gff('DLG ', GffStruct(-1, [
      GffField('EntryList', GffType.list, [line('larrim', 1)]),
      GffField('ReplyList', GffType.list, [GffStruct(0, [GffField('Script', GffType.resref, 'tar02_store')])]),
    ]));
    final files = {
      ResKey('tar02_store', ResType.fromExtension('ncs')!): ncs,
      ResKey('larrim', ResType.fromExtension('dlg')!): dlg.write(),
      ResKey('larrim', ResType.fromExtension('utm')!): Uint8List(0),
    };
    final out = StringBuffer();
    FolderTest.describeStoreScripts(files, 3, out, 'tar_m02aa');
    expect(out.toString(), contains('script tar02_store opens a store'));
    expect(out.toString(), contains('"Larrim_Store"'));
    expect(out.toString(), contains('larrim.dlg ReplyList 0 Script = tar02_store'));

    // Without nwscript.nss: the shopkeeper's dialog scripts, with their steps.
    final out2 = StringBuffer();
    FolderTest.describeStoreScripts(files, -1, out2, 'tar_m02aa');
    expect(out2.toString(), contains('larrim.dlg runs: tar02_store'));
    expect(out2.toString(), contains('tar02_store.ncs, '));
    expect(out2.toString(), contains('ACTION'));
  });
}

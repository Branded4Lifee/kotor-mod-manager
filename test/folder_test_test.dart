import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/folder_test.dart';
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
}

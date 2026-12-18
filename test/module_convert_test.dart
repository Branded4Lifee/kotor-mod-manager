import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/mods/module_convert.dart';
import 'package:kotor_mod_manager/src/patcher/formats/erf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/res_type.dart';

void main() {
  test('a game area .mod is installed as its two .rim files', () {
    expect(isModuleModKey('modules/danm13.mod'), isTrue);
    expect(isModuleModKey('modules/danm13.rim'), isFalse);
    expect(isModuleModKey('lips/danm13_loc.mod'), isFalse);
    expect(isModuleModKey('danm13.mod'), isFalse);
    expect(rimKeysOf('modules/end_m01aa.mod'), ['modules/end_m01aa.rim', 'modules/end_m01aa_s.rim']);
  });

  test('splitting puts the area files in the main .rim and the rest in the _s.rim', () {
    final erf = Erf(entries: [
      ArchiveEntry(ResKey.fromFileName('end_trask01.dlg')!, Uint8List.fromList([1, 2])),
      ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([3])),
      ArchiveEntry(ResKey.fromFileName('end_m01aa.git')!, Uint8List.fromList([4, 5, 6])),
    ]);
    final split = splitModule(erf.write());
    final main = Rim.read(split.main), s = Rim.read(split.s);
    expect(main.entries.map((e) => e.key.resref), ['module', 'end_m01aa']);
    expect(s.entries.map((e) => e.key.resref), ['end_trask01']);
    expect(s.find(ResKey.fromFileName('end_trask01.dlg')!)!.data, [1, 2]);
    expect(main.find(ResKey.fromFileName('end_m01aa.git')!)!.data, [4, 5, 6]);
  });

  test('an area .mod splits into its own files and the _s.rim', () {
    final erf = Erf(entries: [
      ArchiveEntry(ResKey.fromFileName('end_trask01.dlg')!, Uint8List.fromList([1, 2])),
      ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([3])),
      ArchiveEntry(ResKey.fromFileName('m01aa.git')!, Uint8List.fromList([4])),
      ArchiveEntry(ResKey.fromFileName('m01aa.are')!, Uint8List.fromList([5])),
    ]);
    final p = moduleParts(erf.write());
    expect(p.area.keys.toSet(), {'module.ifo', 'm01aa.git', 'm01aa.are'});
    expect(Rim.read(p.rest).entries.single.key.fileName, 'end_trask01.dlg');
  });
}

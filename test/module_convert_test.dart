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

  test('splitting keeps every resource in both .rim files, area files first in the main one', () {
    final erf = Erf(entries: [
      ArchiveEntry(ResKey.fromFileName('end_trask01.dlg')!, Uint8List.fromList([1, 2])),
      ArchiveEntry(ResKey.fromFileName('module.ifo')!, Uint8List.fromList([3])),
      ArchiveEntry(ResKey.fromFileName('end_m01aa.git')!, Uint8List.fromList([4, 5, 6])),
    ]);
    final split = splitModule(erf.write());
    final main = Rim.read(split.main), s = Rim.read(split.s);
    expect(main.entries.map((e) => e.key.resref), ['module', 'end_m01aa', 'end_trask01']);
    expect(s.entries.map((e) => e.key.resref), ['end_trask01', 'module', 'end_m01aa']);
    expect(s.find(ResKey.fromFileName('end_trask01.dlg')!)!.data, [1, 2]);
    expect(main.find(ResKey.fromFileName('end_m01aa.git')!)!.data, [4, 5, 6]);
  });
}

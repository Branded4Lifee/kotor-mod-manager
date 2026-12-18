import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/patcher/formats/binary.dart';
import 'package:kotor_mod_manager/src/patcher/formats/erf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/gff.dart';
import 'package:kotor_mod_manager/src/patcher/formats/key_bif.dart';
import 'package:kotor_mod_manager/src/patcher/formats/res_type.dart';
import 'package:kotor_mod_manager/src/patcher/formats/ssf.dart';
import 'package:kotor_mod_manager/src/patcher/formats/tlk.dart';
import 'package:kotor_mod_manager/src/patcher/formats/twoda.dart';

Uint8List b(List<int> v) => Uint8List.fromList(v);

void main() {
  group('2DA', () {
    TwoDA sample() => TwoDA(
          ['label', 'name', 'cost'],
          ['0', '1', '2'],
          [
            ['sword', '1234', '50'],
            ['blaster', '', '50'],
            ['vibro blade', '99', ''],
          ],
        );

    test('binary round trip keeps every cell and is stable', () {
      final bin = sample().toBinary();
      final back = TwoDA.read(bin);
      expect(back.columns, ['label', 'name', 'cost']);
      expect(back.rowLabels, ['0', '1', '2']);
      expect(back.cells[1][1], '');
      expect(back.cells[2][0], 'vibro blade');
      expect(back.toBinary(), bin);
    });

    test('binary layout matches the V2.b description', () {
      final t = TwoDA(['a'], ['0', '1'], [
        ['x'],
        ['x'],
      ]);
      final bin = t.toBinary();
      // header, "a\t", 0, row count 2, "0\t1\t", offsets 0 and 0 (shared text), size 2, "x\0"
      expect(bin, b([...'2DA V2.b\n'.codeUnits, 0x61, 9, 0, 2, 0, 0, 0, 0x30, 9, 0x31, 9, 0, 0, 0, 0, 2, 0, 0x78, 0]));
    });

    test('text form reads quotes and ****', () {
      final t = TwoDA.read(encodeText('2DA V2.0\n\n   label  name\n0  "a b"  ****\n1 c d\n'));
      expect(t.columns, ['label', 'name']);
      expect(t.cells[0], ['a b', '']);
      expect(t.cells[1], ['c', 'd']);
      expect(TwoDA.read(encodeText(t.toText())).cells, t.cells);
    });

    test('edits: add row, add column, find', () {
      final t = sample();
      final r = t.addRow('3', {'label': 'pike', 'cost': '10'});
      expect(t.get(r, 'name'), '');
      t.addColumn('weight', '****');
      expect(t.get(0, 'WEIGHT'), '****');
      expect(t.findRow('label', 'pike'), 3);
      expect(() => t.addRow('4', {'nope': '1'}), throwsArgumentError);
    });
  });

  group('TLK', () {
    test('round trip and StrRefs', () {
      final tlk = Tlk(language: 0);
      expect(tlk.append(TlkEntry('Hello there.')), 0);
      expect(tlk.append(TlkEntry('', sound: 'n_bastila_01', soundLength: 1.5)), 1);
      final bytes = tlk.write();
      final back = Tlk.read(bytes);
      expect(back.entries.length, 2);
      expect(back.entries[0].text, 'Hello there.');
      expect(back.entries[0].effectiveFlags, 1);
      expect(back.entries[1].sound, 'n_bastila_01');
      expect(back.entries[1].soundLength, 1.5);
      expect(back.entries[1].effectiveFlags, 6);
      expect(back.write(), bytes);
      // header is 20 bytes, each entry 40
      expect(ByteReader(bytes).at(16).u32(), 20 + 2 * 40);
    });
  });

  group('SSF', () {
    test('round trip', () {
      final s = Ssf([1, 2, -1, 40000]);
      final back = Ssf.read(s.write());
      expect(back.slots, [1, 2, -1, 40000]);
      expect(back.write(), s.write());
    });
  });

  group('GFF', () {
    Gff sample() {
      final item = GffStruct(0)
        ..set('Tag', GffType.string, 'g_w_lghtsbr01')
        ..set('TemplateResRef', GffType.resref, 'g_w_lghtsbr01')
        ..set('LocalizedName', GffType.locString, LocString(strRef: 1234, strings: {0: 'Lightsaber'}))
        ..set('BaseItem', GffType.int32, 8)
        ..set('Charges', GffType.byte, 200)
        ..set('Plot', GffType.char, -3)
        ..set('Cost', GffType.dword, 4000000000)
        ..set('Short', GffType.short, -2)
        ..set('Word', GffType.word, 65535)
        ..set('Weight', GffType.float, 2.5)
        ..set('Big', GffType.dword64, 0x123456789)
        ..set('Neg', GffType.int64, -5)
        ..set('Precise', GffType.double_, 1.25)
        ..set('Blob', GffType.binary, b([1, 2, 3]))
        ..set('Pos', GffType.vector, [1.0, 2.0, 3.0])
        ..set('Rot', GffType.orientation, [0.0, 0.0, 0.0, 1.0])
        ..set('Line', GffType.strRef, 42);
      final props = [
        GffStruct(0)..set('PropertyName', GffType.word, 1),
        GffStruct(0)..set('PropertyName', GffType.word, 2),
        GffStruct(0),
      ];
      item.set('PropertiesList', GffType.list, props);
      item.set('Inner', GffType.struct, GffStruct(7)..set('X', GffType.int32, -1));
      return Gff('UTI ', item);
    }

    test('round trip keeps every field type', () {
      final bytes = sample().write();
      final back = Gff.read(bytes);
      final r = back.root;
      expect(back.fileType, 'UTI ');
      expect(r['Tag'], 'g_w_lghtsbr01');
      expect(r['TemplateResRef'], 'g_w_lghtsbr01');
      expect(r['LocalizedName'], LocString(strRef: 1234, strings: {0: 'Lightsaber'}));
      expect(r['BaseItem'], 8);
      expect(r['Charges'], 200);
      expect(r['Plot'], -3);
      expect(r['Cost'], 4000000000);
      expect(r['Short'], -2);
      expect(r['Word'], 65535);
      expect(r['Weight'], 2.5);
      expect(r['Big'], 0x123456789);
      expect(r['Neg'], -5);
      expect(r['Precise'], 1.25);
      expect(r['Blob'], [1, 2, 3]);
      expect(r['Pos'], [1.0, 2.0, 3.0]);
      expect(r['Rot'], [0.0, 0.0, 0.0, 1.0]);
      expect(r['Line'], 42);
      expect((r['PropertiesList'] as List<GffStruct>).length, 3);
      expect((r['Inner'] as GffStruct).type, 7);
      expect(back.write(), bytes);
    });

    test('paths reach into lists and structs', () {
      final root = sample().root;
      expect(root.resolve(r'PropertiesList\1\PropertyName')?.value, 2);
      expect(root.resolve(r'Inner\X')?.value, -1);
      expect(root.resolve(r'PropertiesList\9\PropertyName'), isNull);
      expect(root.resolve('Missing'), isNull);
    });

    test('rejects long labels and bad files', () {
      final g = Gff('UTI ', GffStruct()..set('ThisLabelIsWayTooLong', GffType.byte, 1));
      expect(g.write, throwsA(isA<FormatException2>()));
      expect(() => Gff.read(b(List.filled(60, 0))), throwsA(isA<FormatException2>()));
    });
  });

  group('ERF and RIM', () {
    test('ERF round trip, put and remove', () {
      final erf = Erf(fileType: 'MOD ', descriptions: {0: 'Test module'})
        ..put(ResKey('Module', ResType.fromExtension('ifo')!), b([1, 2]))
        ..put(ResKey('k_test', ResType.fromExtension('ncs')!), b([3]));
      final bytes = erf.write();
      final back = Erf.read(bytes);
      expect(back.fileType, 'MOD ');
      expect(back.descriptions[0], 'Test module');
      expect(back.entries.map((e) => e.key.fileName), ['module.ifo', 'k_test.ncs']);
      expect(back.find(ResKey('K_TEST', 2010))!.data, [3]);
      expect(back.write(), bytes);
      back
        ..put(ResKey('k_test', 2010), b([9, 9]))
        ..remove(ResKey('module', 2014));
      final again = Erf.read(back.write());
      expect(again.entries.single.data, [9, 9]);
    });

    test('RIM round trip', () {
      final rim = Rim([ArchiveEntry(ResKey('area', 2012), b([5, 6, 7]))]);
      final bytes = rim.write();
      final back = Rim.read(bytes);
      expect(back.entries.single.key.fileName, 'area.are');
      expect(back.entries.single.data, [5, 6, 7]);
      expect(back.write(), bytes);
    });
  });

  group('KEY and BIF', () {
    test('reads an index and a packed table', () {
      // A BIF with one resource at index 0.
      final payload = b('2DA V2.b\n'.codeUnits);
      final bif = ByteWriter()
        ..text('BIFFV1  ')
        ..u32(1)
        ..u32(0)
        ..u32(20)
        ..u32(0)
        ..u32(36)
        ..u32(payload.length)
        ..u32(2017)
        ..bytes(payload);
      final bifFile = BifFile.read(bif.toBytes());
      expect(bifFile.resource(0), payload);
      expect(bifFile.resource(1), isNull);

      // A KEY naming data\2da.bif and one 2DA in slot 0 of it.
      final name = encodeText('data\\2da.bif');
      final key = ByteWriter()
        ..text('KEY V1  ')
        ..u32(1)
        ..u32(1)
        ..u32(64)
        ..u32(64 + 12 + name.length)
        ..zeros(40)
        ..u32(bif.length)
        ..u32(76)
        ..u16(name.length)
        ..u16(1)
        ..bytes(name)
        ..fixed('appearance', 16)
        ..u16(2017)
        ..u32(0 << 20 | 0);
      final index = KeyFile.read(key.toBytes());
      expect(index.bifs, ['data/2da.bif']);
      final e = index.ofType(2017).single;
      expect(e.key.fileName, 'appearance.2da');
      expect(e.bifIndex, 0);
      expect(e.resIndex, 0);
    });
  });

  test('resource types map both ways', () {
    expect(ResType.extension(2017), '2da');
    expect(ResType.fromExtension('UTC'), 2027);
    expect(ResType.extension(12345), 'res12345');
    expect(ResKey.fromFileName('P_Bastila.utc'), ResKey('p_bastila', 2027));
  });
}

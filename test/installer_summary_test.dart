import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/patcher/ini.dart';
import 'package:kotor_mod_manager/src/patcher/installer_summary.dart';

void main() {
  test('counts what an installer changes', () {
    final s = InstallerSummary.of(IniFile.parse('''
[InstallList]
install_folder0=Override
install_folder1=Modules\\
[install_folder0]
File0=a.tga
Replace0=b.ncs
[install_folder1]
File0=danm13.mod
[2DAList]
Table0=feat.2da
Table1=spells.2da
[GFFList]
File0=dan13_belaya.dlg
File1=bastila.dlg
Replace0=k_trask.utc
[TLKList]
StrRef0=0
StrRef1=1
[CompileList]
File0=k_jfts.nss
'''));
    expect(s.copies, 3);
    expect(s.folders, ['modules', 'override']);
    expect(s.tables, 2);
    expect(s.gameFiles, 3);
    expect(s.dialogLines, 2);
    expect(s.scripts, 1);
    expect(s.isEmpty, isFalse);
    expect(s.lines.first, startsWith('Copies 3 files'));
    expect(InstallerSummary.of(IniFile.parse('[Settings]\nWindowCaption=x')).isEmpty, isTrue);
  });
}

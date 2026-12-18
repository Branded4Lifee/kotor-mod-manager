import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../games.dart';
import '../patcher/formats/erf.dart';
import '../patcher/formats/gff.dart';
import '../patcher/formats/res_type.dart';
import '../shizuku_bridge.dart';
import 'mod_store.dart';

/// What [FolderTest.install] put in the game, and what to look for.
class FolderTestResult {
  final written = <String>[];
  final notes = <String>[];
  int musicFiles = 0;
  final dialogs = <String>[];

  /// Dialogs that a file in override hides, so the module test can't show
  /// in those conversations.
  final hidden = <String>[];
}

/// A quick check of which of the game's data folders the Android game reads
/// from its files folder. The game keeps modules, music, sounds and movies
/// inside the OBB; mods can only add files next to override. This writes
/// test files that make a visible or audible change when a folder is read:
///
/// - `streammusic`: a soft steady tone under the name of every music track
///   in the OBB. If the menu plays the tone, the folder is read.
/// - `modules`: a copy of the Endar Spire module with every line of its
///   dialogs changed to a test line. If Trask says it, the folder is read.
///
/// Nothing from the game is shipped: the tone is generated and the module is
/// copied from the player's own OBB. Only files that weren't there are
/// written, and only those are removed.
class FolderTest {
  FolderTest(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  static const testLine = 'TEST: the modules folder works';
  static const testReply = 'TEST reply';
  static const _modules = ['end_m01aa.rim', 'end_m01aa_s.rim'];

  String get _files => filesDir(storageRoots.first, package);
  File get _record => File('${store.root}/folder_test/${game.id}.json');

  /// Paths (under the game's files folder) written by the last test.
  Future<List<String>> installed() async {
    if (!await _record.exists()) return const [];
    final json = jsonDecode(await _record.readAsString()) as Map<String, dynamic>;
    return (json['written'] as List).cast<String>();
  }

  Future<FolderTestResult> install(void Function(String) progress) async {
    final result = FolderTestResult();
    final sizes = <String, int>{};
    final obb = obbDir(storageRoots.first, package);
    final zips = <String, List<({String name, int size})>>{};
    progress('Reading the OBB file list');
    for (final f in await bridge.list(obb)) {
      if (f.isDir) continue;
      try {
        zips['$obb/${f.name}'] = await bridge.zipList('$obb/${f.name}');
      } on Exception {
        // Not a zip.
      }
    }
    if (zips.isEmpty) throw const FsException('No OBB files found');

    Future<void> put(String rel, Uint8List bytes) async {
      final path = '$_files/$rel';
      final st = await bridge.stat(path);
      if (st['exists'] == true) {
        result.notes.add('$rel was already there, so it was left alone.');
        return;
      }
      final tmp = File('${store.root}/folder_test/tmp');
      await tmp.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes);
      await bridge.copyIn(path, tmp.path);
      await tmp.delete();
      result.written.add(rel);
      sizes[rel] = bytes.length;
    }

    // Music.
    final tone = toneWav();
    final tracks = <String>{};
    for (final entries in zips.values) {
      for (final e in entries) {
        final parts = e.name.toLowerCase().split('/');
        if (parts.length == 2 && parts[0] == 'streammusic' && parts[1].endsWith('.wav')) tracks.add(parts[1]);
      }
    }
    for (final t in tracks.toList()..sort()) {
      progress('Writing the test tone as $t');
      await put('streammusic/$t', tone);
    }
    result.musicFiles = tracks.length;
    if (tracks.isEmpty) result.notes.add('No music tracks were found in the OBB, so the music test was skipped.');

    // Modules.
    for (final name in _modules) {
      String? zip;
      String? entry;
      zips.forEach((path, entries) {
        for (final e in entries) {
          if (e.name.toLowerCase() == 'modules/$name') {
            zip = path;
            entry = e.name;
          }
        }
      });
      if (zip == null) {
        result.notes.add('modules/$name wasn\'t found in the OBB.');
        continue;
      }
      progress('Copying $name from the OBB');
      final local = File('${store.root}/folder_test/$name');
      await bridge.zipExtract(zip!, entry!, local.path);
      final changed = markDialogs(await local.readAsBytes(), result.dialogs);
      await local.delete();
      if (changed == null) continue;
      await put('modules/$name', changed);
    }
    if (result.dialogs.isEmpty) {
      result.notes.add('No dialogs were found in the Endar Spire module, so the module test was skipped.');
    }
    for (final d in result.dialogs) {
      final st = await bridge.stat('$_files/${game.modFolder}/$d');
      if (st['exists'] == true) result.hidden.add(d);
    }

    await _record.parent.create(recursive: true);
    final before = await installed();
    await _record.writeAsString(jsonEncode({
      'written': [...before, ...result.written],
      'sizes': {...await _sizes(), ...sizes},
    }));
    return result;
  }

  Future<Map<String, dynamic>> _sizes() async {
    if (!await _record.exists()) return {};
    final json = jsonDecode(await _record.readAsString()) as Map<String, dynamic>;
    return (json['sizes'] as Map<String, dynamic>?) ?? {};
  }

  /// Deletes the files the test wrote. A file whose size changed since (a
  /// mod replaced it) is left alone. Returns how many were removed.
  Future<int> remove(void Function(String) progress) async {
    final sizes = await _sizes();
    var removed = 0;
    for (final rel in await installed()) {
      progress('Removing $rel');
      final path = '$_files/$rel';
      final st = await bridge.stat(path);
      if (st['exists'] != true) continue;
      if (sizes[rel] != null && (st['size'] as num).toInt() != (sizes[rel] as num).toInt()) continue;
      if (await bridge.delete(path)) removed++;
    }
    if (await _record.exists()) await _record.delete();
    return removed;
  }

  /// Changes the text of every dialog line in a module archive to a test
  /// line. Adds the dialog file names to [dialogs]. Returns the changed
  /// archive, or null when it has no dialogs.
  static Uint8List? markDialogs(Uint8List archive, List<String> dialogs) {
    final isRim = String.fromCharCodes(archive.sublist(0, 4)) == 'RIM ';
    final rim = isRim ? Rim.read(archive) : null;
    final erf = isRim ? null : Erf.read(archive);
    final entries = rim?.entries ?? erf!.entries;
    var any = false;
    for (final e in entries) {
      if (e.key.type != ResType.fromExtension('dlg')) continue;
      final gff = Gff.read(e.data);
      for (final (list, text) in [('EntryList', testLine), ('ReplyList', testReply)]) {
        for (final s in (gff.root[list] as List<GffStruct>?) ?? const <GffStruct>[]) {
          final f = s.field('Text');
          if (f == null || f.type != GffType.locString) continue;
          f.value = LocString(strings: {0: text});
        }
      }
      e.data = gff.write();
      dialogs.add(e.key.fileName);
      any = true;
    }
    if (!any) return null;
    return rim?.write() ?? erf!.write();
  }

  /// A soft 440 Hz tone, 2 seconds, 22050 Hz mono 16-bit PCM.
  static Uint8List toneWav({double seconds = 2, int rate = 22050}) {
    final samples = (seconds * rate).round();
    final data = ByteData(44 + samples * 2);
    void text(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    data.setUint32(4, 36 + samples * 2, Endian.little);
    text(8, 'WAVE');
    text(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    text(36, 'data');
    data.setUint32(40, samples * 2, Endian.little);
    for (var i = 0; i < samples; i++) {
      final v = sin(2 * pi * 440 * i / rate) * 6000;
      data.setInt16(44 + i * 2, v.round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }
}

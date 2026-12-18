import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../games.dart';
import '../shizuku_bridge.dart';
import 'mod_store.dart';
import 'zip_rebuild.dart';

/// What [ObbTest.install] did.
class ObbTestResult {
  int musicFiles = 0;
  bool movie = false;

  /// Logo movies in the patch OBB swapped for the legal notice.
  final logos = <String>[];

  /// Every music name the tone went under.
  final musicNames = <String>[];
  final notes = <String>[];
}

/// Checks whether the game reads music and movies added to its patch OBB.
///
/// The original patch OBB is copied into the app first and kept there. A copy
/// of it gets a steady tone under the name of every music track in the main
/// OBB (longer for names that aren't plain track numbers, which may be the
/// menu theme), and the legal notice in place of the Aspyr and BioWare logo
/// movies, which are in the patch OBB, and under the name of the opening
/// movie, which is only in the main OBB. The copy then replaces the patch OBB.
/// [restore] puts the kept original back.
///
/// The tone is generated here and the legal notice comes from the player's
/// own OBB, so nothing from the game is shipped.
class ObbTest {
  ObbTest(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  /// The movie that plays when a new game starts, only in the main OBB.
  static const openingMovie = '01a.bik';

  /// Logo movies at startup, in the patch OBB.
  static const logoMovies = ['aspyr.bik', 'biologo.bik'];

  Directory get _dir => Directory('${store.root}/obb_test/${game.id}');
  File get _record => File('${_dir.path}/record.json');

  /// The test that's in the game now, if any: the OBB path, its original size
  /// and where the original is kept.
  Future<({String obb, int originalSize, int testSize, String backup})?> current() async {
    if (!await _record.exists()) return null;
    final j = jsonDecode(await _record.readAsString()) as Map<String, dynamic>;
    return (
      obb: j['obb'] as String,
      originalSize: j['originalSize'] as int,
      testSize: j['testSize'] as int,
      backup: j['backup'] as String,
    );
  }

  Future<ObbTestResult> install(void Function(String) progress) async {
    if (await current() != null) {
      throw const FileSystemException('The OBB test is already in. Put the original OBB back first.');
    }
    if (await File('${store.root}/obb_mods/${game.id}/record.json').exists()) {
      throw const FileSystemException(
          'Mod music is in the patch OBB. Switch off music, sound and voice mods and Apply before running this test.');
    }
    final result = ObbTestResult();
    final dir = obbDir(storageRoots.first, package);
    final files = [for (final f in await bridge.list(dir)) if (!f.isDir) f.name];
    final patchName = files.where((n) => n.startsWith('patch.') && n.endsWith('.obb')).firstOrNull;
    final mainName = files.where((n) => n.startsWith('main.') && n.endsWith('.obb')).firstOrNull;
    if (patchName == null || mainName == null) {
      throw const FileSystemException('Couldn\'t find both the main and the patch OBB');
    }
    final patch = '$dir/$patchName';
    final main = '$dir/$mainName';

    progress('Reading the music names in the main OBB');
    final mainEntries = await bridge.zipList(main);
    final tracks = <String>[];
    String? opening;
    for (final e in mainEntries) {
      final parts = e.name.split('/');
      if (parts.length != 2) continue;
      final folder = parts[0].toLowerCase();
      if (folder == 'streammusic' && parts[1].toLowerCase().endsWith('.wav')) tracks.add(e.name);
      if (folder == 'movies' && parts[1].toLowerCase() == openingMovie) opening = e.name;
    }
    tracks.sort();

    await _dir.create(recursive: true);
    final original = (await bridge.stat(patch))['size'] as int;
    final backup = File('${_dir.path}/$patchName');
    progress('Keeping a copy of the original patch OBB (${(original / 1048576).round()} MB)');
    await bridge.copyOut(patch, backup.path);
    if (await backup.length() != original) {
      await backup.delete();
      throw const FileSystemException('The copy of the patch OBB came out the wrong size, so nothing was changed');
    }

    final work = File('${_dir.path}/work.obb');
    try {
      final existing = await ZipRebuilder.entries(backup.path);
      final compressed = existing.where((e) => e.method != 0).length;
      if (compressed > 0) {
        result.notes.add('$compressed of ${existing.length} files in the patch OBB are compressed; the test files are not.');
      }

      final add = <String, Uint8List>{};
      final shortTone = toneWav8(seconds: 30);
      final longTone = toneWav8(seconds: 90);
      for (final t in tracks) {
        final base = t.split('/').last;
        add[t] = RegExp(r'^[0-9]').hasMatch(base) ? shortTone : longTone;
        result.musicNames.add(base);
      }
      String? legal;
      for (final e in existing) {
        if (e.name.toLowerCase() == 'movies/legal.bik') legal = e.name;
      }
      if (legal != null) {
        progress('Copying the legal notice');
        final f = File('${_dir.path}/legal.bik');
        await bridge.zipExtract(patch, legal, f.path);
        final notice = await f.readAsBytes();
        await f.delete();
        if (opening != null) add[opening] = notice;
        for (final e in existing) {
          final parts = e.name.split('/');
          if (parts.length == 2 && parts[0].toLowerCase() == 'movies' && logoMovies.contains(parts[1].toLowerCase())) {
            add[e.name] = notice;
            result.logos.add(parts[1]);
          }
        }
      } else {
        result.notes.add('The legal notice isn\'t in the patch OBB, so the movie test was skipped.');
      }
      progress('Writing the test copy with ${add.length} test files');
      await ZipRebuilder.rebuild(backup.path, work.path, add);
      result.musicFiles = tracks.length;
      result.movie = opening != null && add.containsKey(opening);
      final testSize = await work.length();

      // The record goes first, so the restore button stays even if
      // something stops partway.
      await _record.writeAsString(jsonEncode({
        'obb': patch,
        'originalSize': original,
        'testSize': testSize,
        'backup': backup.path,
        'music': result.musicFiles,
        'movie': result.movie,
      }));
      progress('Putting the test copy in place of the patch OBB');
      var ok = false;
      try {
        await bridge.copyIn(patch, work.path);
        ok = (await bridge.stat(patch))['size'] == testSize;
      } on Exception {
        ok = false;
      }
      if (!ok) {
        progress('The test copy didn\'t go in properly, putting the original back');
        await bridge.copyIn(patch, backup.path);
        if ((await bridge.stat(patch))['size'] == original) {
          await _record.delete();
          await backup.delete();
        }
        throw const FileSystemException('The test copy didn\'t go in properly, so the original was put back');
      }
    } catch (_) {
      if (!await _record.exists() && await backup.exists()) await backup.delete();
      rethrow;
    } finally {
      if (await work.exists()) await work.delete();
    }
    return result;
  }

  /// Puts the kept original patch OBB back and deletes the kept copy.
  Future<void> restore(void Function(String) progress) async {
    final c = await current();
    if (c == null) return;
    final backup = File(c.backup);
    if (!await backup.exists() || await backup.length() != c.originalSize) {
      throw const FileSystemException('The kept copy of the original patch OBB is missing or the wrong size');
    }
    progress('Putting the original patch OBB back');
    await bridge.copyIn(c.obb, backup.path);
    final now = (await bridge.stat(c.obb))['size'] as int;
    if (now != c.originalSize) {
      throw const FileSystemException('The original didn\'t go back properly; the kept copy is still in the app');
    }
    await backup.delete();
    await _record.delete();
  }

  /// A steady tone in the same format as the game's own music: 8-bit mono
  /// 22050 Hz PCM with an 18-byte format block and a fact block.
  static Uint8List toneWav8({double seconds = 20, int rate = 22050}) {
    final samples = (seconds * rate).round();
    const header = 12 + 26 + 12 + 8;
    final data = ByteData(header + samples);
    void text(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    data.setUint32(4, header - 8 + samples, Endian.little);
    text(8, 'WAVE');
    text(12, 'fmt ');
    data.setUint32(16, 18, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate, Endian.little);
    data.setUint16(32, 1, Endian.little);
    data.setUint16(34, 8, Endian.little);
    data.setUint16(36, 0, Endian.little);
    text(38, 'fact');
    data.setUint32(42, 4, Endian.little);
    data.setUint32(46, samples, Endian.little);
    text(50, 'data');
    data.setUint32(54, samples, Endian.little);
    for (var i = 0; i < samples; i++) {
      data.setUint8(header + i, (128 + sin(2 * pi * 440 * i / rate) * 40).round());
    }
    return data.buffer.asUint8List();
  }
}

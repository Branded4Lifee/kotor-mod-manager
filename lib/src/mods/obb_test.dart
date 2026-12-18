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

  /// Every music name the test track went under.
  final musicNames = <String>[];

  /// The game's own tracks used under the music names.
  String? donor;

  /// The sound format of each donor track, as read from the main OBB.
  final formats = <String>[];
  final notes = <String>[];
}

/// Checks whether the game reads music and movies added to its patch OBB.
///
/// The original patch OBB is copied into the app first and kept there. A copy
/// of it gets real game music under the name of every music track in the
/// main OBB: a plain WAV track under the numbered names and an MP3 track
/// (stored under a .wav name, as the game does) under the named ones, the
/// menu theme included. The legal notice goes in place of the Aspyr and BioWare logo
/// movies, which are in the patch OBB, and under the name of the opening
/// movie, which is only in the main OBB. The copy then replaces the patch OBB.
/// [restore] puts the kept original back.
///
/// The track and the legal notice come from the player's own OBBs, so nothing
/// from the game is shipped.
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

      final add = <String, Object>{};
      // Numbered tracks are plain WAV and named ones are MP3 data under a
      // .wav name, so each kind gets a real game track of its own kind.
      final pcm = _pickDonor(mainEntries, numbered: true);
      final mp3 = _pickDonor(mainEntries, numbered: false);
      if (pcm == null && mp3 == null) {
        throw const FileSystemException('Couldn\'t find a music track in the main OBB to test with');
      }
      final pcmFile = File('${_dir.path}/donor_pcm.wav');
      final mp3File = File('${_dir.path}/donor_mp3.wav');
      for (final (d, f) in [(pcm, pcmFile), (mp3, mp3File)]) {
        if (d == null) continue;
        final base = d.name.split('/').last;
        progress('Copying $base from the main OBB');
        await bridge.zipExtract(main, d.name, f.path);
        result.formats.add('$base: ${await describeWav(f)}');
      }
      result.donor = [
        if (pcm != null) '${pcm.name.split('/').last} (numbered)',
        if (mp3 != null) '${mp3.name.split('/').last} (named)',
      ].join(' and ');
      for (final t in tracks) {
        final base = t.split('/').last;
        final isNumbered = RegExp(r'^[0-9]').hasMatch(base);
        add[t] = isNumbered ? (pcm != null ? pcmFile : mp3File) : (mp3 != null ? mp3File : pcmFile);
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
      for (final n in ['donor_pcm.wav', 'donor_mp3.wav']) {
        final d = File('${_dir.path}/$n');
        if (await d.exists()) await d.delete();
      }
    }
    return result;
  }

  /// A real music track of one kind, small enough to copy quickly: the
  /// smallest numbered track (plain WAV) over 150 KB, or the smallest
  /// mus_ track (MP3 under a .wav name) over 150 KB.
  static ({String name, int size})? _pickDonor(List<({String name, int size})> entries, {required bool numbered}) {
    final music = [
      for (final e in entries)
        if (e.name.toLowerCase().startsWith('streammusic/') && e.name.toLowerCase().endsWith('.wav')) e
    ]..sort((a, b) => a.size.compareTo(b.size));
    String base(String n) => n.split('/').last.toLowerCase();
    bool isNumbered(String n) => RegExp(r'^[0-9]').hasMatch(base(n));
    if (numbered) return music.where((e) => e.size > 150000 && isNumbered(e.name)).firstOrNull;
    return music.where((e) => e.size > 150000 && base(e.name).startsWith('mus_')).firstOrNull ??
        music.where((e) => e.size > 150000 && !isNumbered(e.name)).firstOrNull;
  }

  /// A short description of a WAV file's sound format, read from its header.
  static Future<String> describeWav(File f) async {
    final raf = await f.open();
    try {
      final head = await raf.read(512);
      return describeWavHeader(head, await f.length());
    } finally {
      await raf.close();
    }
  }

  static String describeWavHeader(Uint8List head, int size) {
    final kb = '${(size / 1024).round()} KB';
    String tag(int at) => at + 4 <= head.length ? String.fromCharCodes(head.sublist(at, at + 4)) : '';
    if (head.length >= 3 && head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) return 'MP3 (ID3), $kb';
    if (tag(0) != 'RIFF' || tag(8) != 'WAVE') {
      // Look for an MP3 frame start or a RIFF header further in.
      for (var i = 0; i + 1 < head.length; i++) {
        if (head[i] == 0xFF && (head[i + 1] & 0xE0) == 0xE0) return 'not a plain WAV, MP3 data at byte $i, $kb';
      }
      return 'not a plain WAV, starts ${tag(0)}, $kb';
    }
    final b = ByteData.sublistView(head);
    var at = 12;
    final chunks = <String>[];
    String? fmt;
    while (at + 8 <= head.length) {
      final id = tag(at);
      final len = b.getUint32(at + 4, Endian.little);
      chunks.add('$id($len)');
      if (id == 'fmt ' && at + 24 <= head.length) {
        final codec = b.getUint16(at + 8, Endian.little);
        final ch = b.getUint16(at + 10, Endian.little);
        final rate = b.getUint32(at + 12, Endian.little);
        final bits = b.getUint16(at + 22, Endian.little);
        final kind = switch (codec) { 1 => 'PCM', 2 => 'MS ADPCM', 17 => 'IMA ADPCM', 85 => 'MP3', _ => 'codec $codec' };
        fmt = '$kind ${ch == 1 ? 'mono' : '$ch channels'} $rate Hz $bits-bit';
      }
      if (id == 'data') break;
      at += 8 + len + (len & 1);
    }
    return '${fmt ?? 'no format block'}, ${chunks.join(' ')}, $kb';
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

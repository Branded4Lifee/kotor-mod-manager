import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../games.dart';
import '../patcher/formats/erf.dart';
import '../patcher/formats/gff.dart';
import '../patcher/base_files.dart';
import '../patcher/formats/key_bif.dart';
import '../patcher/formats/res_type.dart';
import '../patcher/formats/tlk.dart';
import '../nwscript/ast.dart';
import '../nwscript/ncs.dart';
import '../nwscript/parser.dart';
import '../shizuku_bridge.dart';
import 'audio_fix.dart';
import 'menu_note.dart';
import 'mod_store.dart';

/// Reads a big code file on another thread so the screen stays smooth.
Future<List<String>> _scanFile(String path) => Isolate.run(() => FolderTest.pathStrings(File(path).readAsBytesSync()));

/// What [FolderTest.install] put in the game, and what to look for.
class FolderTestResult {
  final written = <String>[];
  final notes = <String>[];
  int musicFiles = 0;

  /// Music tones written, by where they went (steady, beeping).
  final musicPlaces = <String>[];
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

    // Music. The game's code builds music paths as HD0:STREAMMUSIC\<name>,
    // in capitals, and Android folder names are case-sensitive. The steady
    // tone goes in STREAMMUSIC with the name as the OBB spells it; beeps go
    // under the name in capitals. Which one plays shows the spelling.
    final steady = toneWav();
    final beeps = toneWav(beeps: true);
    final tracks = <String>{};
    for (final entries in zips.values) {
      for (final e in entries) {
        final parts = e.name.split('/');
        if (parts.length == 2 && parts[0].toLowerCase() == 'streammusic' && parts[1].toLowerCase().endsWith('.wav')) {
          tracks.add(parts[1]);
        }
      }
    }
    final names = tracks.toList()..sort();
    for (final t in names) {
      progress('Writing test tones for $t');
      await put('STREAMMUSIC/$t', steady);
      if (t.toUpperCase() != t) await put('STREAMMUSIC/${t.toUpperCase()}', beeps);
    }
    result.musicFiles = tracks.length;
    if (names.isNotEmpty) {
      result.musicPlaces.add('steady tone: files/STREAMMUSIC/${names.first}');
      result.musicPlaces.add('beeping tone: files/STREAMMUSIC/${names.first.toUpperCase()}');
    } else {
      result.notes.add('No music tracks were found in the OBB, so the music test was skipped.');
    }

    // Movies. The legal notice is copied over the Aspyr logo in the
    // lowercase movies folder and over the BioWare logo in MOVIES.
    String? legalZip;
    String? legalEntry;
    zips.forEach((path, entries) {
      for (final e in entries) {
        if (e.name.toLowerCase() == 'movies/legal.bik') {
          legalZip = path;
          legalEntry = e.name;
        }
      }
    });
    if (legalZip != null) {
      progress('Copying legal.bik from the OBB');
      final local = File('${store.root}/folder_test/legal.bik');
      await bridge.zipExtract(legalZip!, legalEntry!, local.path);
      final bytes = await local.readAsBytes();
      await local.delete();
      await put('movies/aspyr.bik', bytes);
      await put('MOVIES/biologo.bik', bytes);
      result.notes.add('Movie test: the legal notice replaces the Aspyr logo if the movies folder works, and the '
          'BioWare logo if the MOVIES folder works.');
    } else {
      result.notes.add('legal.bik wasn\'t found in the OBB, so the movie test was skipped.');
    }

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
      'written': {...before, ...result.written}.toList(),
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

  /// A soft 440 Hz tone, 2 seconds, 22050 Hz mono 16-bit PCM. With
  /// [beeps] it sounds in short bursts instead of steadily.
  static Uint8List toneWav({double seconds = 2, int rate = 22050, bool beeps = false}) {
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
      final on = !beeps || (i * 5 ~/ rate).isEven;
      final v = on ? sin(2 * pi * (beeps ? 880 : 440) * i / rate) * 6000 : 0.0;
      data.setInt16(44 + i * 2, v.round(), Endian.little);
    }
    return data.buffer.asUint8List();
  }

  /// Facts for working out where the game reads its files: the exact
  /// spelling of the OBB's folders, the format of its music, what's in the
  /// game's files folder, and path text inside the game's own code. Only
  /// reads; nothing is changed or kept.
  Future<String> report(void Function(String) progress) async {
    final out = StringBuffer('Game folder report\n');
    final obb = obbDir(storageRoots.first, package);
    final obbModules = <String, List<String>>{}; // modules/<name> in lower case -> 'OBB path|entry' for each OBB
    final obbModels = <({String path, String entry, int size})>[];
    for (final f in await bridge.list(obb)) {
      if (f.isDir) continue;
      final path = '$obb/${f.name}';
      List<({String name, int size})> entries;
      try {
        progress('Reading ${f.name}');
        entries = await bridge.zipList(path);
      } on Exception {
        continue;
      }
      for (final e in entries) {
        if (e.name.toLowerCase().startsWith('modules/')) (obbModules[e.name.toLowerCase()] ??= []).add('$path|${e.name}');
        if (e.name.toLowerCase().endsWith('.mdl')) obbModels.add((path: path, entry: e.name, size: e.size));
      }
      final tops = <String, int>{};
      for (final e in entries) {
        final i = e.name.indexOf('/');
        final top = i < 0 ? '(top level)' : e.name.substring(0, i);
        tops[top] = (tops[top] ?? 0) + 1;
      }
      out.writeln('\n${f.name}: ${tops.entries.map((e) => '${e.key} ${e.value}').join(', ')}');
      final music = entries.where((e) => e.name.toLowerCase().startsWith('streammusic/')).toList();
      if (music.isNotEmpty) {
        out.writeln('Music names: ${music.take(8).map((e) => e.name).join(', ')}');
        final smallest = music.reduce((a, b) => a.size <= b.size ? a : b);
        final local = File('${store.root}/folder_test/head.tmp');
        await bridge.zipExtract(path, smallest.name, local.path);
        final bytes = await local.readAsBytes();
        await local.delete();
        out.writeln('${smallest.name} (${bytes.length} bytes): ${describeAudio(bytes)}');
        out.writeln('Starts with: ${_hex(bytes, 48)}');
      }
      for (final folder in tops.keys) {
        final low = folder.toLowerCase();
        if (low == 'streammusic' || low == 'movies' || low == '(top level)') continue;
        final inside = entries.where((e) => e.name.startsWith('$folder/') && !e.name.endsWith('/')).toList();
        if (inside.isEmpty) continue;
        final exts = <String, int>{};
        for (final e in inside) {
          final dot = e.name.lastIndexOf('.');
          final ext = dot < 0 ? '(none)' : e.name.substring(dot).toLowerCase();
          exts[ext] = (exts[ext] ?? 0) + 1;
        }
        final subs = <String>{
          for (final e in inside)
            if (e.name.indexOf('/', folder.length + 1) > 0) e.name.substring(folder.length + 1, e.name.indexOf('/', folder.length + 1)),
        };
        out.writeln('$folder: ${inside.length} files (${exts.entries.map((e) => '${e.key} ${e.value}').join(', ')})'
            '${subs.isEmpty ? '' : ', folders: ${subs.take(12).join(', ')}${subs.length > 12 ? ' …' : ''}'}');
        out.writeln('  e.g. ${inside.take(5).map((e) => '${e.name.substring(folder.length + 1)} ${e.size}').join(', ')}');
        final audio = inside.where((e) => RegExp(r'\.(wav|mp3|ogg)$', caseSensitive: false).hasMatch(e.name)).toList()
          ..sort((a, b) => a.size.compareTo(b.size));
        if (audio.isEmpty) continue;
        final picks = <({String name, int size})>{
          audio.firstWhere((e) => e.size > 2000, orElse: () => audio.first),
          audio[audio.length ~/ 2],
          audio.last,
        };
        for (final pick in picks) {
          if (pick.size > 8 * 1024 * 1024) continue;
          progress('Reading ${pick.name}');
          try {
            final local = File('${store.root}/folder_test/head.tmp');
            await local.parent.create(recursive: true);
            await bridge.zipExtract(path, pick.name, local.path);
            final bytes = await local.readAsBytes();
            await local.delete();
            out.writeln('  ${pick.name} (${bytes.length} bytes): ${describeAudio(bytes)}'
                '${AudioFix.mp3Start(bytes.length > AudioFix.headBytes ? bytes.sublist(0, AudioFix.headBytes) : bytes) != null ? ', MP3 behind a WAV header' : ''}');
            out.writeln('  starts with: ${_hex(bytes, 48)}');
          } on Exception catch (e) {
            out.writeln('  ${pick.name}: couldn\'t read it ($e)');
          }
        }
      }
      final movies = entries.where((e) => e.name.toLowerCase().startsWith('movies/'));
      if (movies.isNotEmpty) out.writeln('Movies: ${movies.map((e) => '${e.name.substring(7)} ${e.size ~/ 1024}K').join(', ')}');
      final top = entries.where((e) => !e.name.contains('/'));
      if (top.isNotEmpty) out.writeln('Top level: ${top.map((e) => e.name).join(', ')}');
    }
    out.writeln('\nEverything under the game\'s data folder (saves left out):');
    await _tree(_files.substring(0, _files.lastIndexOf('/')), out, progress, 0);
    await _areaCheck(out, progress, obbModules);
    await _modelCheck(out, progress, obbModels);
    await _menuCheck(out, progress);
    await _shopCheck(out, progress, obbModules);
    out.writeln('\nGame files folder: ${(await bridge.list(_files)).map((e) => e.isDir ? '${e.name}/' : e.name).join(', ')}');
    for (final d in ['STREAMMUSIC', 'streammusic', 'modules', 'movies', 'MOVIES', game.modFolder, 'logs']) {
      try {
        final list = await bridge.list('$_files/$d');
        out.writeln('files/$d: ${list.length} files, e.g. ${list.take(3).map((e) => e.name).join(', ')}');
      } on Exception {
        out.writeln('files/$d: not there');
      }
    }

    try {
      final ini = await bridge.readText('$_files/swkotor.ini');
      out.writeln('\nswkotor.ini:\n${ini.length > 6000 ? '${ini.substring(0, 6000)}…' : ini}');
    } on Exception catch (e) {
      out.writeln('\nswkotor.ini: couldn\'t read it ($e)');
    }
    try {
      final logs = (await bridge.list('$_files/logs')).where((e) => !e.isDir).toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      for (final l in logs.reversed.take(3)) {
        progress('Reading log ${l.name}');
        final lines = const LineSplitter().convert(await bridge.readText('$_files/logs/${l.name}'));
        final hits = logLines(lines);
        out.writeln('\nLog ${l.name} (${l.size} bytes, ${lines.length} lines), matching lines:');
        hits.take(80).forEach(out.writeln);
        out.writeln('Last lines:');
        lines.skip(max(0, lines.length - 25)).forEach(out.writeln);
      }
    } on Exception catch (e) {
      out.writeln('\nLogs: couldn\'t read them ($e)');
    }

    final apk = await bridge.apkInfo(package);
    if (apk == null) {
      out.writeln('\nCouldn\'t find the game\'s app files.');
      return out.toString();
    }
    final libs = <({String zip, String entry, String name})>[];
    for (final a in [apk.apk, ...apk.splits]) {
      try {
        for (final e in await bridge.zipList(a)) {
          if (e.name.startsWith('lib/') && e.name.endsWith('.so') && e.size > 1000000) {
            libs.add((zip: a, entry: e.name, name: e.name));
          }
        }
      } on Exception {
        // Not readable.
      }
    }
    final strings = <String>{};
    final local = File('${store.root}/folder_test/lib.tmp');
    if (libs.isEmpty && apk.libDir.isNotEmpty) {
      try {
        for (final e in await bridge.list(apk.libDir)) {
          if (e.name.endsWith('.so') && e.size > 1000000) {
            progress('Reading ${e.name}');
            await bridge.copyOut('${apk.libDir}/${e.name}', local.path);
            out.writeln('\nCode file: ${e.name} (${e.size} bytes)');
            strings.addAll(await _scanFile(local.path));
          }
        }
      } on Exception catch (e) {
        out.writeln('Couldn\'t read the game\'s code files: $e');
      }
    }
    for (final l in libs) {
      progress('Reading ${l.name}');
      await bridge.zipExtract(l.zip, l.entry, local.path);
      out.writeln('\nCode file: ${l.name} (${await local.length()} bytes)');
      strings.addAll(await _scanFile(local.path));
    }
    if (await local.exists()) await local.delete();
    final sorted = strings.toList()..sort((a, b) => pathRank(a) - pathRank(b));
    out.writeln('\nPath text in the game\'s code (${strings.length}, best 500):');
    for (final s in sorted.take(500)) {
      out.writeln(s);
    }
    return out.toString();
  }

  /// Folders with file counts, and every game-type file with its size,
  /// so movies or lips the game copies out of the OBB turn up.
  /// Compares the game's working copy of each area (files/currentgame)
  /// with the copy in files/modules and the game's own copy in the OBB, to
  /// show which one the game loaded.
  /// The shops in the game's Taris areas and the medpac's value, for
  /// shop and price mods: which file each shop is in, and its rates.
  Future<void> _shopCheck(StringBuffer out, void Function(String) progress, Map<String, List<String>> obbModules) async {
    out.writeln('\nShop check (Taris):');
    final base = BaseFiles(bridge, store.root, game, package);
    Tlk? tlk;
    try {
      if (await base.tlkFile.exists()) tlk = Tlk.read(await base.tlkFile.readAsBytes());
    } catch (_) {
      tlk = null;
    }
    String text(Object? v) {
      if (v is! LocString) return '';
      final own = v.strings.values.where((s) => s.isNotEmpty).firstOrNull;
      if (own != null) return own;
      if (tlk != null && v.strRef >= 0 && v.strRef < tlk.entries.length) return tlk.entries[v.strRef].text;
      return v.strRef >= 0 ? 'line ${v.strRef}' : '';
    }

    for (final name in ['g_i_medeqpmnt01.uti', 'g_i_medeqpmnt02.uti', 'g_i_medeqpmnt03.uti']) {
      try {
        final bytes = await base.resource(name);
        if (bytes == null) {
          out.writeln('  $name: not in the base files');
          continue;
        }
        final g = Gff.read(bytes).root;
        out.writeln('  $name "${text(g['LocalizedName'])}": BaseItem ${g['BaseItem']}, Cost ${g['Cost']}, AddCost ${g['AddCost']}, '
            'Stack ${g['StackSize']}');
      } catch (e) {
        out.writeln('  $name: couldn\'t read it ($e)');
      }
    }

    // The engine routine number of OpenStore, from the game's nwscript.nss,
    // to find the scripts that open a store.
    int? openStore;
    var why = '';
    try {
      final f = File('${base.dir}/nss/nwscript.nss');
      // The game's nwscript.nss isn't plain UTF-8 text.
      final bytes = await f.exists() ? await f.readAsBytes() : await base.resource('nwscript.nss');
      if (bytes == null) {
        why = 'no nwscript.nss in the base files';
      } else {
        var i = 0;
        for (final top in parseScript(latin1.decode(bytes), 'nwscript.nss')) {
          if (top is! FuncDecl) continue;
          if (top.name == 'OpenStore') openStore = i;
          i++;
        }
        if (openStore == null) why = 'nwscript.nss has $i functions, none named OpenStore';
      }
    } catch (e) {
      why = 'couldn\'t read nwscript.nss ($e)';
    }
    out.writeln('  OpenStore routine: ${openStore ?? 'not found: $why'}');

    final tmp = File('${store.root}/folder_test/shop.tmp');
    await tmp.parent.create(recursive: true);
    // The game uses a .mod in files/modules over its own .rim files.
    final names = <String>{
      for (final k in obbModules.keys)
        if (k.startsWith('modules/tar_') && k.endsWith('_s.rim')) k.substring(8, k.length - 6),
    }.toList()
      ..sort();
    for (final area in names) {
      Map<ResKey, Uint8List>? files;
      var from = '';
      try {
        final mod = '$_files/modules/$area.mod';
        if ((await bridge.stat(mod))['exists'] == true) {
          await bridge.copyOut(mod, tmp.path);
          files = readModuleArchive(await tmp.readAsBytes());
          from = 'files/modules/$area.mod';
        } else {
          final spot = obbModules['modules/${area}_s.rim']!.first.split('|');
          await bridge.zipExtract(spot[0], spot[1], tmp.path);
          files = readModuleArchive(await tmp.readAsBytes());
          from = 'OBB ${spot[1]}';
        }
      } catch (e) {
        out.writeln('  $area: couldn\'t read it ($e)');
        continue;
      }
      progress('Reading shops in $area');
      for (final e in files.entries) {
        if (ResType.extension(e.key.type) != 'utm') continue;
        try {
          final g = Gff.read(e.value).root;
          final items = g['ItemList'];
          out.writeln('  $area: ${e.key.fileName} "${text(g['LocName'])}" tag ${g['Tag']}, MarkUp ${g['MarkUp']}, '
              'MarkDown ${g['MarkDown']}, BuySellFlag ${g['BuySellFlag']}, OnOpenStore ${g['OnOpenStore']}, '
              '${items is List ? items.length : 0} items (from $from)');
        } catch (err) {
          out.writeln('  $area: ${e.key.fileName}: couldn\'t read it ($err)');
        }
      }
      if (files.keys.any((k) => ResType.extension(k.type) == 'utm')) {
        describeStoreScripts(files, openStore ?? -1, out, area);
      }
    }
    if (await tmp.exists()) await tmp.delete();
  }

  /// Lists the scripts in one area that call OpenStore (with their text
  /// constants and call arguments), and the dialog lines that run them.
  static void describeStoreScripts(Map<ResKey, Uint8List> files, int openStore, StringBuffer out, String area) {
    final openers = <String>{};
    for (final e in files.entries) {
      if (ResType.extension(e.key.type) != 'ncs') continue;
      try {
        final code = disassemble(e.value);
        final calls = <String>[];
        for (var i = 0; i < code.length; i++) {
          final c = code[i];
          if (c.op != Op.action || c.args[0] != openStore) continue;
          // The pushes just before the call are its arguments, last first.
          final before = [
            for (var j = max(0, i - 6); j < i; j++)
              if (code[j].op == Op.constant) code[j].args.first,
          ];
          calls.add('args ${c.args[1]}, constants before it: ${before.join(' ')}');
        }
        if (calls.isEmpty) continue;
        final name = e.key.fileName.substring(0, e.key.fileName.length - 4).toLowerCase();
        openers.add(name);
        final texts = [
          for (final c in code)
            if (c.op == Op.constant && c.type == Ty.string_) c.args.first,
        ];
        out.writeln('  $area: script $name opens a store (${e.value.length} bytes, ${code.length} steps, '
            'text: ${texts.join(' ')}); ${calls.join('; ')}');
        if (code.length <= 80) {
          for (final c in code) {
            out.writeln('      $c');
          }
        }
      } catch (err) {
        out.writeln('  $area: ${e.key.fileName}: couldn\'t read it ($err)');
      }
    }
    if (openers.isEmpty) {
      out.writeln(openStore < 0 ? '  $area: scripts not checked' : '  $area: no script here opens a store');
      // Show the scripts that the shopkeepers' dialogs run, by the store's name.
      final stems = [
        for (final k in files.keys)
          if (ResType.extension(k.type) == 'utm') k.resref.toLowerCase().replaceAll(RegExp(r'(store|shop)?\d*$'), ''),
      ].where((s) => s.length >= 3).toSet();
      for (final e in files.entries) {
        if (ResType.extension(e.key.type) != 'dlg') continue;
        final n = e.key.fileName.toLowerCase();
        if (!stems.any(n.contains)) continue;
        try {
          final g = Gff.read(e.value).root;
          final scripts = <String>{};
          for (final list in ['EntryList', 'ReplyList']) {
            final nodes = g[list];
            if (nodes is! List) continue;
            for (final node in nodes.cast<GffStruct>()) {
              for (final field in ['Script', 'Active']) {
                final v = node[field];
                if (v is String && v.isNotEmpty) scripts.add(v.toLowerCase());
              }
            }
          }
          out.writeln('  $area: ${e.key.fileName} runs: ${scripts.join(', ')}');
          for (final name in scripts) {
            final ncs = files[ResKey(name, ResType.fromExtension('ncs')!)];
            if (ncs == null) continue;
            try {
              final code = disassemble(ncs);
              out.writeln('    $name.ncs, ${code.length} steps');
              if (code.length <= 80) {
                for (final c in code) {
                  out.writeln('      $c');
                }
              }
            } catch (_) {}
          }
        } catch (_) {}
      }
      return;
    }
    for (final e in files.entries) {
      if (ResType.extension(e.key.type) != 'dlg') continue;
      try {
        final g = Gff.read(e.value).root;
        for (final list in ['EntryList', 'ReplyList']) {
          final nodes = g[list];
          if (nodes is! List) continue;
          for (var i = 0; i < nodes.length; i++) {
            final n = nodes[i] as GffStruct;
            for (final field in ['Script', 'Script2', 'Active', 'Active2']) {
              final v = n[field];
              if (v is String && openers.contains(v.toLowerCase())) {
                out.writeln('  $area: ${e.key.fileName} $list $i $field = $v');
              }
            }
          }
        }
      } catch (_) {}
    }
  }

  /// One line for each control of a menu layout: tag, type, place and text.
  static List<String> describeGui(Gff gui) {
    int n(GffStruct? s, String l) => (s?[l] as num?)?.toInt() ?? 0;
    String ext(GffStruct c) {
      final e = c['EXTENT'] as GffStruct?;
      return '${n(e, 'LEFT')},${n(e, 'TOP')} ${n(e, 'WIDTH')}x${n(e, 'HEIGHT')}';
    }

    final root = gui.root;
    final out = ['layout ${(root['TAG'] as String?) ?? ''} ${ext(root)}'];
    for (final c in MenuNote.controls(root)) {
      final t = c['TEXT'] as GffStruct?;
      final text = (t?['TEXT'] as String?) ?? '';
      out.add('  ${(c['TAG'] as String?) ?? '?'} type ${n(c, 'CONTROLTYPE')} at ${ext(c)}'
          '${t == null ? '' : ', font ${t['FONT']}, strref ${t['STRREF']}${text.isEmpty ? '' : ', text "${text.length > 40 ? '${text.substring(0, 40)}…' : text}"'}'}'
          '${c['BORDER'] is GffStruct ? ', border ${(c['BORDER'] as GffStruct)['FILL'] ?? ''}' : ''}');
    }
    return out;
  }

  /// What the app did for the mod line on the main menu, and what the
  /// patch OBB holds now.
  Future<void> _menuCheck(StringBuffer out, void Function(String) progress) async {
    out.writeln('\nMenu line check:');
    final rec = File('${store.root}/menu_note/${game.id}.json');
    final r = await rec.exists() ? jsonDecode(await rec.readAsString()) as Map<String, dynamic> : <String, dynamic>{};
    final menus = ((r['menus'] as List?) ?? []).cast<String>();
    out.writeln('  Main menu layouts found: ${menus.isEmpty ? 'none' : menus.join(', ')}');
    final obbRec = File('${store.root}/obb_mods/${game.id}/record.json');
    if (await obbRec.exists()) {
      final o = jsonDecode(await obbRec.readAsString()) as Map<String, dynamic>;
      final entries = (o['entries'] as Map).cast<String, String>();
      final menuEntries = entries.entries.where((e) => e.value.startsWith('menu:')).map((e) => e.key).toList();
      out.writeln('  Patch OBB as the app wrote it: ${entries.length} mod files, menu layouts: '
          '${menuEntries.isEmpty ? 'none' : menuEntries.join(', ')}');
    } else {
      out.writeln('  The app hasn\'t changed the patch OBB.');
    }
    final dir = obbDir(storageRoots.first, package);
    String? patch;
    for (final f in await bridge.list(dir)) {
      if (!f.isDir && f.name.startsWith('patch.') && f.name.endsWith('.obb')) patch = '$dir/${f.name}';
    }
    if (patch == null) return;
    final guis = [
      for (final e in await bridge.zipList(patch))
        if (e.name.toLowerCase().endsWith('.gui') && e.name.toLowerCase().contains('main')) e,
    ];
    out.writeln('  Patch OBB layouts named like a main menu: ${guis.map((e) => '${e.name} ${e.size}').join(', ')}');
    final tmp = File('${store.root}/folder_test/menu.tmp');
    await tmp.parent.create(recursive: true);
    for (final e in guis.take(6)) {
      try {
        progress('Reading ${e.name}');
        await bridge.zipExtract(patch, e.name, tmp.path);
        final gui = Gff.read(await tmp.readAsBytes());
        final has = MenuNote.controls(gui.root).any((c) => ((c['TAG'] as String?) ?? '').toUpperCase() == MenuNote.tag);
        out.writeln('  ${e.name}: ${has ? 'HAS the mod line' : 'no mod line'}, main menu: ${MenuNote.isMainMenu(gui)}');
        for (final l in describeGui(gui).take(40)) {
          out.writeln('    $l');
        }
      } catch (err) {
        out.writeln('  ${e.name}: couldn\'t read it ($err)');
      }
    }
    // The buttons in every menu layout, to find the one the phone shows.
    out.writeln('  Buttons in every patch OBB layout:');
    for (final e in await bridge.zipList(patch)) {
      if (!e.name.toLowerCase().endsWith('.gui')) continue;
      try {
        await bridge.zipExtract(patch, e.name, tmp.path);
        final gui = Gff.read(await tmp.readAsBytes());
        final ext = gui.root['EXTENT'] as GffStruct?;
        final tags = [
          for (final c in MenuNote.controls(gui.root))
            if (((c['TAG'] as String?) ?? '').toUpperCase().startsWith('BTN')) c['TAG'] as String,
        ];
        out.writeln('    ${e.name.substring(e.name.lastIndexOf('/') + 1)} ${ext?['WIDTH']}x${ext?['HEIGHT']}: '
            '${tags.isEmpty ? 'no buttons' : tags.join(' ')}');
      } catch (err) {
        out.writeln('    ${e.name}: couldn\'t read it ($err)');
      }
    }
    if (await tmp.exists()) await tmp.delete();
  }

  /// PC KOTOR 1 binary models start with these two numbers after the
  /// 12-byte file header (the game's own routine addresses).
  static const pcModelMarks = (4273776, 4216096);

  /// One line about a binary model: its header numbers and whether they
  /// match the PC KOTOR 1 layout. [mdxSize] is the size of its .mdx, if known.
  static String describeModel(Uint8List mdl, {int? mdxSize}) {
    if (mdl.length < 52) return '${mdl.length} bytes, too short for a model';
    final d = ByteData.sublistView(mdl);
    final zero = d.getUint32(0, Endian.little);
    final mdlSize = d.getUint32(4, Endian.little);
    final mdxHead = d.getUint32(8, Endian.little);
    final f1 = d.getUint32(12, Endian.little);
    final f2 = d.getUint32(16, Endian.little);
    final nameBytes = mdl.sublist(20, 52);
    final end = nameBytes.indexOf(0);
    final name = String.fromCharCodes((end < 0 ? nameBytes : nameBytes.sublist(0, end)).where((b) => b >= 32 && b < 127));
    final pc = zero == 0 && f1 == pcModelMarks.$1 && f2 == pcModelMarks.$2;
    final sizesOk = mdlSize + 12 == mdl.length;
    return '${mdl.length} bytes, header $zero/$mdlSize/$mdxHead, routines $f1/$f2, name "$name"'
        '${mdxSize == null ? '' : ', .mdx $mdxSize bytes${mdxSize == mdxHead ? ' (matches)' : ' (header says $mdxHead)'}'}'
        ' -> ${pc ? 'same layout as PC KOTOR 1' : 'NOT the PC KOTOR 1 layout'}${sizesOk ? '' : ', sizes differ from PC'}';
  }

  /// Compares the phone game's own models with the PC model format, to
  /// learn whether PC model mods can load as they are.
  Future<void> _modelCheck(StringBuffer out, void Function(String) progress, List<({String path, String entry, int size})> obbModels) async {
    out.writeln('\nModel check (are the phone\'s models in the PC format?):');
    out.writeln('  Models loose in the OBBs: ${obbModels.length}'
        '${obbModels.isEmpty ? '' : ', e.g. ${obbModels.take(4).map((m) => '${m.entry} ${m.size}').join(', ')}'}');
    for (final m in obbModels.take(2)) {
      try {
        progress('Reading ${m.entry}');
        final tmp = File('${store.root}/folder_test/model.tmp');
        await tmp.parent.create(recursive: true);
        await bridge.zipExtract(m.path, m.entry, tmp.path);
        out.writeln('  ${m.entry}: ${describeModel(await tmp.readAsBytes())}');
        await tmp.delete();
      } catch (e) {
        out.writeln('  ${m.entry}: couldn\'t read it ($e)');
      }
    }
    final base = BaseFiles(bridge, store.root, game, package);
    final keyFile = File('${base.dir}/chitin.key');
    if (!await keyFile.exists()) {
      out.writeln('  The game\'s packed models need the base game files. Copy them in (menu > Base game files), then make the report again.');
      return;
    }
    try {
      final key = KeyFile.read(await keyFile.readAsBytes());
      final models = key.ofType(ResType.fromExtension('mdl')!).toList();
      out.writeln('  Models listed in chitin.key: ${models.length}');
      if (models.isEmpty) return;
      final picks = {for (final f in [0.0, 0.25, 0.5, 0.75, 1.0]) models[((models.length - 1) * f).round()]};
      for (final e in picks) {
        final name = e.key.fileName;
        progress('Reading $name');
        final mdl = await base.resource(name);
        if (mdl == null) {
          out.writeln('  $name: couldn\'t read it from its archive');
          continue;
        }
        final mdx = await base.resource('${e.key.resref}.mdx');
        out.writeln('  $name: ${describeModel(mdl, mdxSize: mdx?.length)}');
      }
    } catch (e) {
      out.writeln('  Couldn\'t read the packed models: $e');
    }
  }

  Future<void> _areaCheck(StringBuffer out, void Function(String) progress, Map<String, List<String>> obbModules) async {
    out.writeln('\nArea check (which copy the game loaded):');
    List<FsEntry> working;
    try {
      working = [for (final e in await bridge.list('$_files/currentgame')) if (!e.isDir) e];
    } on Exception {
      out.writeln('  No currentgame folder. Start a new game, walk a few steps, then make the report again.');
      return;
    }
    if (working.isEmpty) out.writeln('  currentgame is empty. Start a new game, then make the report again.');
    final tmp = File('${store.root}/folder_test/area.tmp');
    await tmp.parent.create(recursive: true);
    Future<Map<String, String>?> hashes(Future<void> Function() fetch) async {
      try {
        await fetch();
        final bytes = await tmp.readAsBytes();
        await tmp.delete();
        final entries = bytes.length > 4 && ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIM '
            ? Rim.read(bytes).entries
            : Erf.read(bytes).entries;
        return {for (final e in entries) e.key.fileName: _hash(e.data)};
      } on Object {
        if (await tmp.exists()) await tmp.delete();
        return null;
      }
    }

    for (final w in working) {
      final name = w.name.toLowerCase();
      progress('Checking $name');
      out.writeln('  currentgame/${w.name} ${w.size}');
      final now = await hashes(() => bridge.copyOut('$_files/currentgame/${w.name}', tmp.path));
      final copies = <String, Map<String, String>>{};
      final mod = await hashes(() => bridge.copyOut('$_files/modules/$name', tmp.path));
      if (mod != null) copies['the files/modules .rim copy'] = mod;
      final modFile = await hashes(() => bridge.copyOut('$_files/modules/${name.replaceAll(RegExp(r'\.rim$'), '.mod')}', tmp.path));
      if (modFile != null) copies['the files/modules .mod copy'] = modFile;
      for (final spot in obbModules['modules/$name'] ?? const <String>[]) {
        final obb = spot.split('|').first;
        final label = 'the ${obb.split('/').last.split('.').first} OBB copy';
        final h = await hashes(() => bridge.zipExtract(obb, spot.split('|').last, tmp.path));
        if (h != null) copies[label] = h;
      }
      if (now == null) {
        out.writeln('    couldn\'t read it');
        continue;
      }
      out.writeln('    copies: ${copies.isEmpty ? 'none' : copies.entries.map((c) => '${c.key} (${c.value.length} files)').join(', ')}');
      for (final e in now.entries) {
        final same = [for (final c in copies.entries) if (c.value[e.key] == e.value) c.key];
        try {
          await bridge.copyOut('$_files/${game.modFolder}/${e.key}', tmp.path);
          final bytes = await tmp.readAsBytes();
          await tmp.delete();
          if (_hash(bytes) == e.value) same.add('the override copy');
        } on Object {
          if (await tmp.exists()) await tmp.delete();
        }
        out.writeln('    ${e.key}: ${same.isEmpty ? 'matches no copy (changed while playing)' : 'matches ${same.join(' and ')}'}');
      }
    }
    try {
      final saved = await bridge.list('$_files/gameinprogress');
      out.writeln('  gameinprogress: ${saved.map((e) => '${e.name} ${e.size}').join(', ')}');
    } on Exception {
      // Not there.
    }
  }

  static String _hash(Uint8List data) {
    var h = 0x811c9dc5;
    for (final b in data) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return '${data.length}:$h';
  }

  Future<void> _tree(String dir, StringBuffer out, void Function(String) progress, int depth) async {
    if (depth > 5) return;
    List<FsEntry> list;
    try {
      list = await bridge.list(dir);
    } on Exception catch (e) {
      out.writeln('${'  ' * depth}$dir: couldn\'t list it ($e)');
      return;
    }
    progress('Listing ${dir.split('/').last}');
    final files = list.where((e) => !e.isDir).toList();
    final total = files.fold<int>(0, (a, e) => a + e.size);
    out.writeln('${'  ' * depth}${dir.split('/').last}/  ${files.length} files, ${total ~/ 1024}K');
    final shown = files.where((e) => _gameExt.hasMatch(e.name)).toList();
    for (final f in shown.take(40)) {
      out.writeln('${'  ' * (depth + 1)}${f.name} ${f.size ~/ 1024}K');
    }
    if (shown.length > 40) out.writeln('${'  ' * (depth + 1)}… ${shown.length - 40} more');
    for (final d in list.where((e) => e.isDir)) {
      if (d.name.toLowerCase() == 'saves') {
        out.writeln('${'  ' * (depth + 1)}saves/  (not listed)');
        continue;
      }
      await _tree('$dir/${d.name}', out, progress, depth + 1);
    }
  }

  static final _gameExt = RegExp(r'\.(bik|mov|mp4|webm|wav|mp3|ogg|lip|mod|rim|erf|bif|key|tlk|2da|obb|zip|ini|txt|log|dat)$',
      caseSensitive: false);

  static String _hex(Uint8List b, int n) =>
      b.take(n).map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');

  /// What kind of audio a music file holds, from its first bytes.
  static String describeAudio(Uint8List b) {
    if (b.length < 12) return 'too short';
    final tag = String.fromCharCodes(b.sublist(0, 4));
    if (tag == 'RIFF' && String.fromCharCodes(b.sublist(8, 12)) == 'WAVE') {
      final d = ByteData.sublistView(b);
      var at = 12;
      while (at + 8 <= b.length) {
        final id = String.fromCharCodes(b.sublist(at, at + 4));
        final size = d.getUint32(at + 4, Endian.little);
        if (id == 'fmt ' && at + 24 <= b.length) {
          final fmt = d.getUint16(at + 8, Endian.little);
          final name = {1: 'PCM', 2: 'MS ADPCM', 0x11: 'IMA ADPCM', 0x55: 'MP3'}[fmt] ?? 'format $fmt';
          return 'WAV, $name, ${d.getUint16(at + 10, Endian.little)} channels, ${d.getUint32(at + 12, Endian.little)} Hz, '
              '${d.getUint16(at + 22, Endian.little)} bits';
        }
        at += 8 + size + (size & 1);
      }
      return 'WAV with no format block';
    }
    if (tag.startsWith('ID3') || (b[0] == 0xff && (b[1] & 0xe0) == 0xe0)) return 'MP3';
    if (tag == 'OggS') return 'Ogg';
    return 'unknown';
  }

  /// Log lines that mention files, folders or failures.
  static List<String> logLines(List<String> lines) {
    const words = ['stream', 'music', 'obb', 'alias', 'override', 'module', 'movie', 'lips', 'fail', 'error',
      'not found', 'missing', 'mount', '.wav', '.bik', 'open'];
    return [for (final l in lines) if (words.any(l.toLowerCase().contains)) l];
  }

  /// Sort order for path text: real paths and format strings first, then
  /// folder names, then the rest.
  static int pathRank(String s) {
    final l = s.toLowerCase();
    if (s.contains('/') || s.contains('%s') || s.contains(':')) return 0;
    if (l.contains('stream') || l.contains('alias') || l.contains('.ini')) return 1;
    return 2;
  }

  /// Readable text in a code file that looks like a path or a game folder.
  /// C++ and Java symbol names are left out.
  static List<String> pathStrings(Uint8List bytes, {int max = 5000}) {
    const words = [
      'stream', 'music', 'override', 'module', 'movie', 'lips', 'obb', '/files', '%s/', '.wav', '.bik', '.mp3',
      'chitin', 'dialog.tlk', 'patch.', 'main.', 'data/', 'sounds', 'voice', 'alias', '.ini',
    ];
    final found = <String>[];
    final seen = <String>{};
    var start = -1;
    for (var i = 0; i <= bytes.length; i++) {
      final c = i < bytes.length ? bytes[i] : 0;
      if (c >= 0x20 && c < 0x7f) {
        if (start < 0) start = i;
        continue;
      }
      if (start >= 0 && i - start >= 4 && i - start <= 200) {
        final s = String.fromCharCodes(bytes, start, i);
        final lower = s.toLowerCase();
        final symbol = s.startsWith('_Z') || s.startsWith('g_') || s.startsWith('Java_') || s.startsWith('_ZT');
        if (!symbol && words.any(lower.contains) && seen.add(s)) {
          found.add(s);
          if (found.length >= max) break;
        }
      }
      start = -1;
    }
    found.sort((a, b) => pathRank(a) - pathRank(b));
    return found;
  }
}

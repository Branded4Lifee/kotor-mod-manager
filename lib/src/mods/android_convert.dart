import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../nwscript/compile_source.dart';
import '../nwscript/compiler.dart';
import '../patcher/formats/binary.dart';
import '../patcher/formats/tpc.dart';
import '../patcher/patch_runner.dart';
import 'layout.dart';
import 'mod.dart';
import 'mod_store.dart';

/// What converting one mod's files for the phone gave.
class ModConversion {
  ModConversion(this.mod);

  final Mod mod;

  /// New or changed files, installed after the mod's own files so they win.
  final files = <PatchedFile>[];

  /// Install keys of the mod's own files that are left out, such as a
  /// .tpc texture that now goes in as a .tga.
  final dropped = <String>{};

  /// One line for each thing that was converted or couldn't be.
  final notes = <String>[];

  bool get isEmpty => files.isEmpty && dropped.isEmpty && notes.isEmpty;
}

/// Turns PC-only files in a mod into ones the Android game reads:
///
/// - `.tpc` textures become uncompressed `.tga` files, with their TXI
///   settings in a `.txi` file next to them. A TGA in override is proven
///   to load on the phone; DXT-packed textures aren't.
/// - Run-length coded `.tga` files are unpacked.
/// - Loose `.nss` scripts that come without a ready `.ncs` are compiled
///   with our own compiler. Include files (no `main` or
///   `StartingConditional`) are left alone.
///
/// Converted files are kept under `<app files>/android/<game>/` and reused
/// while their source is unchanged.
class AndroidConvert {
  AndroidConvert(this.store, this.gameId);

  final ModStore store;
  final String gameId;

  String get dir => '${store.root}/android/$gameId';

  File get _last => File('$dir/last.json');

  /// Keeps what the last Apply converted, so the mod list can count
  /// changes the same way Apply does without converting again.
  Future<void> saveLast(List<ModConversion> list) async {
    await Directory(dir).create(recursive: true);
    await _last.writeAsString(jsonEncode({
      for (final c in list)
        c.mod.id: {
          'files': [
            for (final f in c.files) {'name': f.name, 'path': f.path, 'size': f.size, 'sha1': f.sha1},
          ],
          'dropped': c.dropped.toList(),
        },
    }));
  }

  /// What the last Apply converted, by mod id. Files that are gone are left out.
  Future<({Map<String, List<PatchedFile>> files, Map<String, Set<String>> dropped})> loadLast() async {
    final files = <String, List<PatchedFile>>{};
    final dropped = <String, Set<String>>{};
    if (await _last.exists()) {
      try {
        final j = jsonDecode(await _last.readAsString()) as Map<String, dynamic>;
        for (final e in j.entries) {
          final m = e.value as Map<String, dynamic>;
          files[e.key] = [
            for (final f in (m['files'] as List).cast<Map<String, dynamic>>())
              if (File(f['path'] as String).existsSync())
                PatchedFile(f['name'] as String, f['path'] as String, (f['size'] as num).toInt(), f['sha1'] as String),
          ];
          dropped[e.key] = (m['dropped'] as List).cast<String>().toSet();
        }
      } on FormatException {
        // An unreadable record only makes the counts less exact.
      }
    }
    return (files: files, dropped: dropped);
  }
  String get _baseNss => '${store.root}/base/$gameId/nss';

  /// [sources] are the mod's files by install key (its own loose files,
  /// then its installer's output), with their paths in app storage.
  Future<ModConversion> run(Mod mod, Map<String, String> sources) async {
    final out = ModConversion(mod);
    var textures = 0;
    for (final e in sources.entries.toList()) {
      final key = e.key;
      if (key.contains('/')) continue;
      final ext = extOf(key);
      final stem = key.substring(0, key.length - ext.length - 1);
      if (ext == 'tpc') {
        out.dropped.add(key);
        if (sources.containsKey('$stem.tga')) {
          out.notes.add('$key left out: the mod has $stem.tga too, which the phone reads');
          continue;
        }
        try {
          final made = await _texture(e.value);
          out.files.add(PatchedFile('$stem.tga', made.tga, await File(made.tga).length(), made.sha1));
          if (made.txi != null && !sources.containsKey('$stem.txi')) {
            out.files.add(PatchedFile('$stem.txi', made.txi!, await File(made.txi!).length(), made.txiSha1!));
          }
          textures++;
        } on FormatException catch (err) {
          out.dropped.remove(key);
          out.notes.add('$key couldn\'t be converted, so it goes in as it is: ${err.message}');
        }
      } else if (ext == 'tga') {
        final made = await _unpackedTga(e.value);
        if (made != null) {
          out.files.add(PatchedFile(key, made.path, await File(made.path).length(), made.sha1));
          out.notes.add('$key unpacked (it was run-length coded)');
        }
      }
    }
    if (textures > 0) out.notes.insert(0, '$textures PC texture${textures == 1 ? '' : 's'} (.tpc) turned into .tga');
    await _scripts(mod, sources, out);
    return out;
  }

  // ---- textures ----

  Future<({String tga, String sha1, String? txi, String? txiSha1})> _texture(String path) async {
    final bytes = await File(path).readAsBytes();
    final id = sha1.convert(bytes).toString();
    final tgaFile = File('$dir/tex/$id.tga');
    final txiFile = File('$dir/tex/$id.txi');
    final info = File('$dir/tex/$id.json');
    if (await info.exists() && await tgaFile.exists()) {
      final j = jsonDecode(await info.readAsString()) as Map<String, dynamic>;
      return (tga: tgaFile.path, sha1: j['tga'] as String, txi: j['txi'] == null ? null : txiFile.path, txiSha1: j['txi'] as String?);
    }
    // Decoding is heavy, so it runs off the screen's thread.
    final (tga, txiText) = await Isolate.run(() {
      final image = TpcImage.read(bytes);
      return (image.toTga(), image.txi);
    });
    await tgaFile.parent.create(recursive: true);
    await tgaFile.writeAsBytes(tga, flush: true);
    String? txiSha;
    if (txiText.isNotEmpty) {
      final txi = latin1.encode('${txiText.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n')}\r\n');
      await txiFile.writeAsBytes(txi, flush: true);
      txiSha = sha1.convert(txi).toString();
    }
    final tgaSha = sha1.convert(tga).toString();
    await info.writeAsString(jsonEncode({'tga': tgaSha, 'txi': txiSha}));
    return (tga: tgaFile.path, sha1: tgaSha, txi: txiSha == null ? null : txiFile.path, txiSha1: txiSha);
  }

  Future<({String path, String sha1})?> _unpackedTga(String path) async {
    final raf = await File(path).open();
    final head = await raf.read(3);
    await raf.close();
    if (head.length < 3 || (head[2] != 9 && head[2] != 10 && head[2] != 11)) return null;
    final bytes = await File(path).readAsBytes();
    final id = sha1.convert(bytes).toString();
    final f = File('$dir/tga/$id.tga');
    if (!await f.exists()) {
      final flat = Tga.unpackRle(bytes);
      if (flat == null) return null;
      await f.parent.create(recursive: true);
      await f.writeAsBytes(flat, flush: true);
    }
    return (path: f.path, sha1: sha1.convert(await f.readAsBytes()).toString());
  }

  // ---- scripts ----

  /// Loose .nss files in the mod's chosen folders, by lower-case file name.
  static Map<String, ModFile> looseScripts(Mod mod) {
    if (!mod.hasLooseFiles) return const {};
    final roots = mod.roots.toSet();
    final out = <String, ModFile>{};
    for (final f in mod.files) {
      if (extOf(f.path) != 'nss') continue;
      final d = dirOf(f.path);
      if (isIgnoredDir(d)) continue;
      // Override files sit right in a root; also take a scripts or source
      // folder inside one.
      final parent = dirOf(d);
      if (roots.contains(d) || (d.isNotEmpty && roots.contains(parent))) out[baseOf(f.path).toLowerCase()] = f;
    }
    return out;
  }

  Future<void> _scripts(Mod mod, Map<String, String> sources, ModConversion out) async {
    final scripts = looseScripts(mod);
    if (scripts.isEmpty) return;
    final all = <String, ModFile>{
      for (final f in mod.files)
        if (extOf(f.path) == 'nss' && !isIgnoredDir(dirOf(f.path))) baseOf(f.path).toLowerCase(): f,
    };
    final base = Directory(_baseNss);
    final haveBase = await File('${base.path}/nwscript.nss').exists() || all.containsKey('nwscript.nss');
    Future<String?> fetch(String file) async {
      final mine = all[file.toLowerCase()];
      if (mine != null) return decodeText(await File(store.filePath(mod, mine)).readAsBytes());
      final f = File('${base.path}/${file.toLowerCase()}');
      return await f.exists() ? decodeText(await f.readAsBytes()) : null;
    }

    var compiled = 0;
    final failed = <String>[];
    for (final e in scripts.entries) {
      final name = e.key;
      if (name == 'nwscript.nss') continue;
      final ncs = '${name.substring(0, name.length - 4)}.ncs';
      if (sources.containsKey(ncs)) continue;
      final text = decodeText(await File(store.filePath(mod, e.value)).readAsBytes());
      if (!hasEntryPoint(text)) continue;
      if (!haveBase) {
        failed.add('$name (copy the base game files first: it needs nwscript.nss)');
        continue;
      }
      try {
        final cached = File('$dir/ncs/${mod.id}/$ncs');
        final code = await compileWithIncludes(text, name, fetch);
        await cached.parent.create(recursive: true);
        await cached.writeAsBytes(code, flush: true);
        out.files.add(PatchedFile(ncs, cached.path, code.length, sha1.convert(code).toString()));
        compiled++;
      } on CompileError catch (err) {
        failed.add('$name ($err)');
      } on FormatException catch (err) {
        failed.add('$name (${err.message})');
      }
    }
    if (compiled > 0) out.notes.add('$compiled script${compiled == 1 ? '' : 's'} (.nss) compiled to .ncs');
    for (final f in failed) {
      out.notes.add('Couldn\'t compile $f, so it was left out');
    }
  }
}

/// What a mod will have converted on Apply, worked out from its file list.
({int textures, int scripts}) plannedConversions(Mod mod) {
  final keys = mod.installFiles.keys.toSet();
  final textures = keys.where((k) => !k.contains('/') && extOf(k) == 'tpc').length;
  final scripts = AndroidConvert.looseScripts(mod)
      .keys
      .where((n) => n != 'nwscript.nss' && !keys.contains('${n.substring(0, n.length - 4)}.ncs'))
      .length;
  return (textures: textures, scripts: scripts);
}

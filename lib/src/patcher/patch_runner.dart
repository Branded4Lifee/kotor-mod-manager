import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../mods/mod.dart';
import '../mods/mod_store.dart';
import 'formats/erf.dart';
import 'formats/res_type.dart';
import 'formats/tlk.dart';
import 'ini.dart';
import 'installer_summary.dart';
import 'namespaces.dart';
import 'patcher.dart';

/// A file an installer made, ready to copy into the game.
class PatchedFile {
  const PatchedFile(this.name, this.path, this.size, this.sha1);

  /// Lower-case name for override, or a path such as `modules/x.mod` for
  /// the game's other folders.
  final String name;

  /// Where the file is in app storage.
  final String path;
  final int size;
  final String sha1;
}

/// What running one mod's installer gave.
class ModPatchRun {
  ModPatchRun(this.mod, this.option);

  final Mod mod;
  final PatchOption option;
  final files = <PatchedFile>[];
  final log = <PatchLog>[];

  /// Module archives the mod made or changed; installed to modules.
  final modules = <String>[];
  final uncompiled = <String>[];

  bool get failed => log.any((l) => l.level == PatchLevel.error);

  Map<String, dynamic> toJson() => {
        'option': option.toJson(),
        'failed': failed,
        'files': [for (final f in files) f.name],
        // Size and hash, so the mod list can plan without reading every file.
        'fileInfo': [
          for (final f in files) {'name': f.name, 'size': f.size, 'sha1': f.sha1},
        ],
        'modules': modules,
        'uncompiled': uncompiled,
        'log': [
          for (final l in log) {'level': l.level.name, 'text': l.text},
        ],
      };
}

/// The installer log saved with a mod's output, for the details page.
class SavedPatchLog {
  SavedPatchLog(this.json);

  final Map<String, dynamic> json;

  bool get failed => json['failed'] == true;
  String get optionName => (json['option'] as Map)['name'] as String;
  List<String> get files => (json['files'] as List).cast<String>();
  List<String> get modules => (json['modules'] as List).cast<String>();
  List<String> get uncompiled => (json['uncompiled'] as List).cast<String>();
  List<PatchLog> get log => [
        for (final l in (json['log'] as List).cast<Map<String, dynamic>>())
          PatchLog(PatchLevel.values.byName(l['level'] as String), l['text'] as String),
      ];
}

/// Runs every enabled installer mod in load order, each time from the
/// clean base files, so turning a mod off or moving it gives the same
/// result as a fresh install.
///
/// Each installer sees what earlier mods put in override (their loose
/// files and their installer output), then the base 2DAs.
///
/// Output goes to `<app files>/patched/<game>/<mod id>/`.
class PatchRunner {
  PatchRunner(this.store, this.gameId, {this.baseModule, this.baseResource});

  final ModStore store;
  final String gameId;

  /// Reads one of the game's own module archives (.rim, .mod, .erf) by
  /// file name, or gives null. Set when the app can reach the game's files.
  final Future<Uint8List?> Function(String archive)? baseModule;
  final _modules = <String, Map<ResKey, Uint8List>?>{};

  /// Reads any of the game's untouched base files by name (from its BIFs),
  /// or gives null.
  final Future<Uint8List?> Function(String name)? baseResource;

  Future<Uint8List?> _baseModuleFile(String archive, String name) async {
    final key = ResKey.fromFileName(name);
    if (key == null || baseModule == null) return null;
    final a = archive.toLowerCase();
    if (!_modules.containsKey(a)) {
      final bytes = await baseModule!(a);
      _modules[a] = bytes == null ? null : readModuleArchive(bytes);
    }
    return _modules[a]?[key];
  }

  String get outDir => '${store.root}/patched/$gameId';
  String get _baseDir => '${store.root}/base/$gameId';

  String modOutDir(String modId) => '$outDir/$modId';

  /// The saved log from the last apply, or null.
  Future<SavedPatchLog?> savedLog(Mod mod) async {
    final f = File('${modOutDir(mod.id)}/log.json');
    if (!await f.exists()) return null;
    return SavedPatchLog(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
  }

  /// The output of the last apply, by mod id, for mods that are still
  /// enabled installers. Used to preview changes before the next apply.
  Future<Map<String, List<PatchedFile>>> lastOutputs(List<Mod> mods) async {
    final out = <String, List<PatchedFile>>{};
    for (final mod in mods) {
      if (!mod.enabled || mod.patcherDir == null) continue;
      final log = await savedLog(mod);
      if (log == null || log.failed) continue;
      final dir = modOutDir(mod.id);
      final info = log.json['fileInfo'];
      if (info is List) {
        out[mod.id] = [
          for (final f in info.cast<Map<String, dynamic>>())
            PatchedFile(f['name'] as String, '$dir/${f['name']}', (f['size'] as num).toInt(), f['sha1'] as String),
        ];
        continue;
      }
      // Logs from older builds have no hashes: work them out off the screen's thread.
      final names = log.files;
      out[mod.id] = await Isolate.run(() => [
            for (final name in names)
              if (File('$dir/$name') case final f when f.existsSync())
                PatchedFile(name, f.path, f.lengthSync(), sha1.convert(f.readAsBytesSync()).toString()),
          ]);
    }
    return out;
  }

  /// True when the game's base files have been copied in.
  Future<bool> get haveBase => File('$_baseDir/manifest.json').exists();

  /// The install options in [mod]'s namespaces.ini; empty when it has none.
  Future<List<PatchOption>> options(Mod mod) async {
    final dirs = mod.installerDirs;
    final out = <PatchOption>[];
    for (final dir in dirs) {
      final bytes = await _modBytes(mod, 'namespaces.ini', root: dir);
      if (bytes != null) {
        final list = PatchOption.listFrom(IniFile.fromBytes(bytes));
        out.addAll(dirs.length == 1 ? list : list.map((o) => o.inFolder(dir)));
      } else if (dirs.length > 1) {
        out.add(PatchOption(
            id: '$dir|', name: dir.isEmpty ? 'Main installer' : dir, description: '', iniName: 'changes.ini', dataPath: '', root: dir));
      }
    }
    return out;
  }

  /// What the chosen option's installer will change, or null when it can't be read.
  Future<InstallerSummary?> summary(Mod mod) async {
    final option = await chosenOption(mod);
    final bytes = await _modBytes(mod, option.iniName, dataPath: option.dataPath, root: option.root);
    return bytes == null ? null : InstallerSummary.of(IniFile.fromBytes(bytes));
  }

  /// The option that will be used for [mod].
  Future<PatchOption> chosenOption(Mod mod) async {
    final list = await options(mod);
    if (list.isEmpty) return PatchOption.plain;
    return list.firstWhere((o) => o.id == mod.patchOption, orElse: () => list.first);
  }

  Future<List<ModPatchRun>> run(List<Mod> mods, {void Function(String message)? onProgress}) async {
    final out = Directory(outDir);
    if (await out.exists()) await out.delete(recursive: true);
    final current = <String, String>{};
    String? tlkPath;
    final runs = <ModPatchRun>[];
    for (final mod in mods) {
      if (!mod.enabled || !mod.installable) continue;
      if (mod.hasLooseFiles) {
        // Keys are override names or folder paths such as modules/x.mod.
        mod.installFiles.forEach((name, file) => current[name] = store.filePath(mod, file));
      }
      if (mod.patcherDir == null) continue;
      onProgress?.call('Running the installer for ${mod.name}');
      final option = await chosenOption(mod);
      final run = ModPatchRun(mod, option);
      runs.add(run);
      final dir = modOutDir(mod.id);
      await Directory(dir).create(recursive: true);
      try {
        final iniBytes = await _modBytes(mod, option.iniName, dataPath: option.dataPath, root: option.root);
        if (iniBytes == null) {
          final inis = [for (final f in mod.files) if (f.path.toLowerCase().endsWith('.ini')) f.path];
          throw PatchError('${option.iniName} is missing from the mod (looked in '
              '"${[option.root, option.dataPath].where((p) => p != null && p.isNotEmpty).join('/')}"). '
              'Its .ini files: ${inis.isEmpty ? 'none' : inis.take(12).join(', ')}');
        }
        final io = _RunIO(this, mod, option.dataPath, current, tlkPath, root: option.root);
        final result = await Patcher(IniFile.fromBytes(iniBytes), io).run();
        run.log.addAll(result.log);
        run.uncompiled.addAll(result.uncompiled);
        for (final e in result.override.entries) {
          run.files.add(await _write(dir, e.key, e.value));
          current[e.key] = '$dir/${e.key}';
        }
        if (result.tlk case final tlk?) {
          run.files.add(await _write(dir, 'dialog.tlk', tlk.write()));
          tlkPath = '$dir/dialog.tlk';
          current['dialog.tlk'] = tlkPath;
          run.log.add(const PatchLog(PatchLevel.info,
              'dialog.tlk also goes into override; the new lines are written into the files that use them too.'));
        }
        for (final e in result.modules.entries) {
          final key = 'modules/${e.key}';
          run.files.add(await _write(dir, key, e.value));
          current[key] = '$dir/$key';
          run.modules.add(e.key);
        }
        for (final e in result.folders.entries) {
          run.files.add(await _write(dir, e.key, e.value));
          current[e.key] = '$dir/${e.key}';
        }
        if (run.uncompiled.isNotEmpty) {
          run.log.add(PatchLevel.warning.line('Scripts that need compiling were skipped: ${run.uncompiled.join(', ')}'));
        }
      } on PatchError catch (e) {
        run.log.add(PatchLevel.error.line(e.message));
      } on FormatException catch (e) {
        run.log.add(PatchLevel.error.line(e.message));
      }
      if (run.failed) {
        // A failed install leaves nothing behind, so the game never gets
        // half of a mod.
        for (final f in run.files) {
          if (current[f.name] == f.path) current.remove(f.name);
        }
        run.files.clear();
      }
      await File('$dir/log.json').writeAsString(jsonEncode(run.toJson()));
    }
    return runs;
  }

  Future<PatchedFile> _write(String dir, String name, Uint8List bytes) async {
    final f = File('$dir/$name');
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes);
    return PatchedFile(name, f.path, bytes.length, sha1.convert(bytes).toString());
  }

  /// Finds a file in the mod's installer folder, ignoring case. Looks in
  /// the option's folder first, then the installer folder itself.
  Future<Uint8List?> _modBytes(Mod mod, String name, {String dataPath = '', String? root}) async {
    root ??= mod.patcherDir;
    if (root == null) return null;
    final prefix = root.isEmpty ? '' : '$root/';
    final wanted = [
      if (dataPath.isNotEmpty) '$prefix$dataPath/$name'.toLowerCase(),
      '$prefix$name'.toLowerCase(),
    ];
    for (final w in wanted) {
      for (final f in mod.files) {
        if (f.path.toLowerCase() == w) return File(store.filePath(mod, f)).readAsBytes();
      }
    }
    // Some installers keep an option's file somewhere else in their folder
    // (or one level up). Look under the installer's parent folder, nearest
    // first.
    final base = name.toLowerCase().split(RegExp(r'[\\/]')).last;
    final top = root.contains('/') ? root.substring(0, root.lastIndexOf('/')) : '';
    final near = [
      for (final f in mod.files)
        if (f.path.toLowerCase().split('/').last == base &&
            (top.isEmpty || f.path.toLowerCase().startsWith('${top.toLowerCase()}/')))
          f,
    ]..sort((a, b) => a.path.split('/').length.compareTo(b.path.split('/').length));
    // An option's .ini can be taken from anywhere; another file only when
    // the mod has just one of that name, so no other option's file is used.
    if (near.isNotEmpty && (base.endsWith('.ini') || near.length == 1)) {
      return File(store.filePath(mod, near.first)).readAsBytes();
    }
    return null;
  }
}

extension on PatchLevel {
  PatchLog line(String text) => PatchLog(this, text);
}

class _RunIO implements PatchIO {
  _RunIO(this.runner, this.mod, this.dataPath, this.current, this.tlkPath, {this.root});

  final String? root;

  final PatchRunner runner;
  final Mod mod;
  final String dataPath;
  final Map<String, String> current;
  final String? tlkPath;

  @override
  Future<Uint8List?> inOverride(String name) async {
    final path = current[name.toLowerCase()];
    return path == null ? null : File(path).readAsBytes();
  }

  @override
  Future<Uint8List?> base(String name) async {
    final f = File('${runner._baseDir}/2da/${name.toLowerCase()}');
    if (await f.exists()) return f.readAsBytes();
    try {
      return await runner.baseResource?.call(name);
    } on Exception {
      return null;
    }
  }

  @override
  Future<Uint8List?> modFile(String name) => runner._modBytes(mod, name, dataPath: dataPath, root: root);

  @override
  Future<Uint8List?> baseScript(String name) async {
    final f = File('${runner._baseDir}/nss/${name.toLowerCase()}');
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<Uint8List?> baseModuleFile(String archive, String name) => runner._baseModuleFile(archive, name);

  @override
  Future<Tlk?> dialogTlk() async {
    final f = File(tlkPath ?? '${runner._baseDir}/dialog.tlk');
    return await f.exists() ? Tlk.read(await f.readAsBytes()) : null;
  }
}

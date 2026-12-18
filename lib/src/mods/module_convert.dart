import 'dart:typed_data';

import '../patcher/formats/erf.dart';

/// How a PC-style game area (`modules/<name>.mod`) gets into the Android
/// game, from the Dec 18 phone tests:
/// - `files/modules/<name>_s.rim` wins over the game's own copy (a test
///   dialog line showed in game), so the area's scripts, dialogs and
///   characters go there.
/// - The area's own files (module.ifo, .are, .git) came from the main OBB
///   even with copies in the patch OBB or in override (area check). The
///   main OBB can't be changed: the game downloads a fresh copy.
/// - Being tested: the whole area in files/modules, both as the `.rim` pair
///   and as the PC-style `.mod`.

/// The files (under the game's files folder) a `modules/<name>.mod` key is
/// installed as.
List<String> moduleInstallKeys(String key) {
  final base = key.substring(0, key.length - '.mod'.length);
  return ['$base.rim', '${base}_s.rim', key];
}

/// True for an install key like `modules/danm13.mod`.
bool isModuleModKey(String key) => key.startsWith('modules/') && key.endsWith('.mod') && !key.contains('/', 8);

/// The two files a `modules/<name>.mod` key is installed as.
List<String> rimKeysOf(String key) {
  final base = key.substring(0, key.length - '.mod'.length);
  return ['$base.rim', '${base}_s.rim'];
}

/// Splits a `.mod` (ERF) into the main `.rim` and the `_s.rim`, the way
/// the game's own areas are split: the main `.rim` holds the area's own
/// files (module.ifo, .are, .git), and the `_s.rim` everything else. The
/// game's working copy of an area (files/currentgame) holds just those
/// three, which shows that's what it reads from the main `.rim`.
({Uint8List main, Uint8List s}) splitModule(Uint8List modBytes) {
  final erf = Erf.read(modBytes);
  const areaTypes = {2014, 2012, 2023}; // ifo, are, git
  final main = Rim([for (final e in erf.entries) if (areaTypes.contains(e.key.type)) ArchiveEntry(e.key, e.data)]);
  final s = Rim([for (final e in erf.entries) if (!areaTypes.contains(e.key.type)) ArchiveEntry(e.key, e.data)]);
  return (main: main.write(), s: s.write());
}

/// The parts of a `.mod` as they get installed: [area] holds the area's own
/// files by file name (module.ifo, .are, .git), [rest] the `_s.rim` with
/// everything else.
({Map<String, Uint8List> area, Uint8List rest}) moduleParts(Uint8List modBytes) {
  final erf = Erf.read(modBytes);
  const areaTypes = {2014, 2012, 2023}; // ifo, are, git
  return (
    area: {for (final e in erf.entries) if (areaTypes.contains(e.key.type)) e.key.fileName: e.data},
    rest: Rim([for (final e in erf.entries) if (!areaTypes.contains(e.key.type)) ArchiveEntry(e.key, e.data)]).write(),
  );
}

import 'dart:typed_data';

import '../patcher/formats/erf.dart';

/// The Android game reads a game area from `modules/<name>.rim` and
/// `modules/<name>_s.rim` (the phone test showed a `_s.rim` in the files
/// folder wins over the OBB's copy), but there's no sign it reads PC-style
/// `.mod` files. So a `.mod` is installed as those two `.rim` files.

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

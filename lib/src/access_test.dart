import 'games.dart';
import 'shizuku_bridge.dart';

enum LineKind { info, pass, warn, fail }

class TestLine {
  const TestLine(this.kind, this.text);

  final LineKind kind;
  final String text;

  String get tag => switch (kind) {
        LineKind.info => '  ',
        LineKind.pass => 'OK',
        LineKind.warn => '!!',
        LineKind.fail => 'XX',
      };

  @override
  String toString() => '[$tag] $text';
}

/// What one game's access test found.
class AccessResult {
  AccessResult(this.game, this.package);

  final KotorGame game;
  final String package;
  String? workingFilesDir;
  bool modFolderFound = false;
  bool writeWorks = false;
  final obbFiles = <FsEntry>[];

  bool get passed => workingFilesDir != null && writeWorks;

  String get summary {
    if (workingFilesDir == null) return '${game.title}: could not open the game folder';
    if (!writeWorks) return '${game.title}: can read the game folder but not write to it';
    final mods = modFolderFound ? '${game.modFolder} folder found' : 'no ${game.modFolder} folder yet';
    return '${game.title}: read and write work ($mods)';
  }
}

/// Stage 1 check: can the app reach, list and write to a game's folder
/// through Shizuku, and can it see the OBB?
///
/// It writes one small text file into the game's `files` folder, reads it
/// back and deletes it. Nothing else in the game folder is changed.
class AccessTest {
  AccessTest(this.bridge);

  final ShizukuBridge bridge;

  Future<AccessResult> run(KotorGame game, String package, void Function(TestLine) log) async {
    final result = AccessResult(game, package);
    log(TestLine(LineKind.info, '--- ${game.title} ($package) ---'));

    for (final root in storageRoots) {
      final dir = filesDir(root, package);
      try {
        final entries = await bridge.list(dir);
        log(TestLine(LineKind.pass, 'Opened $dir (${entries.length} items)'));
        for (final e in entries.take(25)) {
          log(TestLine(LineKind.info, '    ${e.isDir ? '[dir] ' : ''}${e.name}${e.isDir ? '' : '  ${formatBytes(e.size)}'}'));
        }
        if (entries.length > 25) log(TestLine(LineKind.info, '    ...and ${entries.length - 25} more'));
        result.workingFilesDir ??= dir;
        if (entries.any((e) => e.isDir && e.name.toLowerCase() == game.modFolder)) {
          result.modFolderFound = true;
        }
      } on FsException catch (e) {
        log(TestLine(LineKind.warn, 'Could not open $dir: $e'));
      }
    }

    final dir = result.workingFilesDir;
    if (dir == null) {
      log(const TestLine(LineKind.fail, 'No route into the game folder. Has the game been opened at least once?'));
    } else {
      log(TestLine(
        result.modFolderFound ? LineKind.pass : LineKind.warn,
        result.modFolderFound
            ? '${game.modFolder} folder is there'
            : '${game.modFolder} folder not found (normal before any mods; the app will create it later)',
      ));
      await _writeTest(dir, result, log);
    }

    for (final root in storageRoots) {
      final dir = obbDir(root, package);
      try {
        final entries = await bridge.list(dir);
        final files = entries.where((e) => !e.isDir).toList();
        log(TestLine(LineKind.pass, 'Opened $dir (${files.length} files)'));
        for (final f in files) {
          log(TestLine(LineKind.info, '    ${f.name}  ${formatBytes(f.size)}'));
        }
        if (result.obbFiles.isEmpty) result.obbFiles.addAll(files);
      } on FsException catch (e) {
        log(TestLine(LineKind.warn, 'Could not open $dir: $e'));
      }
    }

    log(TestLine(result.passed ? LineKind.pass : LineKind.fail, result.summary));
    return result;
  }

  Future<void> _writeTest(String dir, AccessResult result, void Function(TestLine) log) async {
    final path = '$dir/$accessTestFileName';
    final text = 'KOTOR Mod Manager access test ${DateTime.now().toIso8601String()}';
    try {
      await bridge.writeText(path, text);
      final back = await bridge.readText(path);
      if (back != text) {
        log(TestLine(LineKind.fail, 'Wrote $accessTestFileName but read back different text'));
        return;
      }
      log(const TestLine(LineKind.pass, 'Wrote and read back a test file'));
      final deleted = await bridge.delete(path);
      log(TestLine(deleted ? LineKind.pass : LineKind.warn,
          deleted ? 'Deleted the test file' : 'Could not delete the test file; it is safe to leave'));
      result.writeWorks = true;
    } on FsException catch (e) {
      log(TestLine(LineKind.fail, 'Write test failed: $e'));
    }
  }
}

import 'dart:typed_data';

import 'compiler.dart';

/// True when [text] has an entry point (`main` or `StartingConditional`),
/// so it's a script of its own and not an include file.
bool hasEntryPoint(String text) =>
    RegExp(r'\b(void|int)\s+(main|StartingConditional)\s*\(', caseSensitive: false).hasMatch(_noComments(text));

String _noComments(String s) => s.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '').replaceAll(RegExp(r'//[^\n]*'), '');

/// Compiles [text] with our own compiler. [fetch] gives the text of
/// nwscript.nss and each include file by file name (`x.nss`), or null.
Future<Uint8List> compileWithIncludes(String text, String name, Future<String?> Function(String file) fetch) async {
  final nwscript = await fetch('nwscript.nss');
  if (nwscript == null) throw CompileError('nwscript.nss isn\'t in the mod or the base game files');
  final sources = <String, String>{};
  final queue = [text];
  final includeRe = RegExp(r'^\s*#include\s*[<"]([^">]+)[">]', multiLine: true);
  while (queue.isNotEmpty) {
    for (final m in includeRe.allMatches(queue.removeLast())) {
      final key = m.group(1)!.toLowerCase().replaceAll(RegExp(r'\.nss$'), '');
      if (key == 'nwscript' || sources.containsKey(key)) continue;
      final inc = await fetch('$key.nss');
      if (inc == null) continue;
      sources[key] = inc;
      queue.add(inc);
    }
  }
  try {
    return NwCompiler(nwscript: nwscript, include: (n) => sources[n]).compile(text, name);
  } on CompileError catch (e) {
    // Name the line itself, so a report shows what the compiler tripped on.
    final src = e.file == 'nwscript.nss'
        ? nwscript
        : e.file.toLowerCase() == name.toLowerCase()
            ? text
            : sources[e.file.toLowerCase().replaceAll(RegExp(r'\.nss$'), '')];
    final lines = src?.split('\n');
    if (lines == null || e.line < 1 || e.line > lines.length) rethrow;
    final shown = lines[e.line - 1].trim();
    throw CompileError('${e.message} (the line reads: ${shown.length > 120 ? '${shown.substring(0, 120)}…' : shown})', e.file, e.line);
  }
}

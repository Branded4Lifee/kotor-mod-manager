/// Splits NWScript source into tokens. `#include` lines become include
/// tokens; other `#` lines (such as `#define`) are skipped.
class CompileError implements Exception {
  CompileError(this.message, [this.file = '', this.line = 0]);

  final String message;
  final String file;
  final int line;

  @override
  String toString() => file.isEmpty ? message : '$file line $line: $message';
}

enum Tok { ident, intLit, floatLit, stringLit, punct, include, eof }

class Token {
  const Token(this.kind, this.text, this.line, {this.intValue = 0, this.floatValue = 0});

  final Tok kind;
  final String text;
  final int line;
  final int intValue;
  final double floatValue;

  bool isPunct(String p) => kind == Tok.punct && text == p;
  bool isWord(String w) => kind == Tok.ident && text == w;

  @override
  String toString() => kind == Tok.eof ? 'end of file' : '"$text"';
}

const _puncts = [
  '>>>=', '>>>', '<<=', '>>=', '==', '!=', '<=', '>=', '&&', '||', '++', '--', '+=', '-=', '*=', '/=', '%=',
  '&=', '|=', '^=', '<<', '>>', '{', '}', '(', ')', '[', ']', ';', ',', '.', '?', ':', '=', '<', '>', '+', '-',
  '*', '/', '%', '!', '~', '&', '|', '^',
];

List<Token> tokenize(String src, String file) {
  final out = <Token>[];
  var i = 0;
  var line = 1;
  var lineStart = true;
  bool isIdStart(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
  bool isDigit(int c) => c >= 48 && c <= 57;
  while (i < src.length) {
    final c = src.codeUnitAt(i);
    if (c == 10) {
      line++;
      i++;
      lineStart = true;
      continue;
    }
    if (c == 32 || c == 9 || c == 13 || c == 12 || c == 11) {
      i++;
      continue;
    }
    if (src.startsWith('//', i)) {
      while (i < src.length && src.codeUnitAt(i) != 10) {
        i++;
      }
      continue;
    }
    if (src.startsWith('/*', i)) {
      final end = src.indexOf('*/', i + 2);
      final stop = end < 0 ? src.length : end + 2;
      line += '\n'.allMatches(src.substring(i, stop)).length;
      i = stop;
      continue;
    }
    if (c == 35 && lineStart) {
      var end = src.indexOf('\n', i);
      if (end < 0) end = src.length;
      final directive = src.substring(i + 1, end).trim();
      final m = RegExp(r'^include\s*[<"]([^">]+)[">]').firstMatch(directive);
      if (m != null) out.add(Token(Tok.include, m.group(1)!, line));
      i = end;
      continue;
    }
    lineStart = false;
    if (isIdStart(c)) {
      final s = i;
      while (i < src.length && (isIdStart(src.codeUnitAt(i)) || isDigit(src.codeUnitAt(i)))) {
        i++;
      }
      out.add(Token(Tok.ident, src.substring(s, i), line));
      continue;
    }
    if (isDigit(c) || (c == 46 && i + 1 < src.length && isDigit(src.codeUnitAt(i + 1)))) {
      final s = i;
      if (src.startsWith(RegExp(r'0[xX]'), i)) {
        i += 2;
        while (i < src.length && RegExp(r'[0-9a-fA-F]').hasMatch(src[i])) {
          i++;
        }
        final v = int.parse(src.substring(s + 2, i), radix: 16);
        out.add(Token(Tok.intLit, src.substring(s, i), line, intValue: v.toSigned(32)));
        continue;
      }
      var isFloat = false;
      while (i < src.length && (isDigit(src.codeUnitAt(i)) || src.codeUnitAt(i) == 46)) {
        if (src.codeUnitAt(i) == 46) isFloat = true;
        i++;
      }
      final text = src.substring(s, i);
      if (i < src.length && (src[i] == 'f' || src[i] == 'F')) {
        isFloat = true;
        i++;
      }
      if (isFloat) {
        final v = double.tryParse(text.endsWith('.') ? '${text}0' : text);
        if (v == null) throw CompileError('Bad number $text', file, line);
        out.add(Token(Tok.floatLit, text, line, floatValue: v));
      } else {
        out.add(Token(Tok.intLit, text, line, intValue: int.parse(text).toSigned(32)));
      }
      continue;
    }
    if (c == 34) {
      final buf = StringBuffer();
      i++;
      while (i < src.length && src.codeUnitAt(i) != 34) {
        var ch = src[i];
        if (ch == '\n') throw CompileError('Text in quotes runs past the end of the line', file, line);
        if (ch == '\\' && i + 1 < src.length) {
          i++;
          ch = switch (src[i]) { 'n' => '\n', 't' => '\t', 'r' => '\r', final o => o };
        }
        buf.write(ch);
        i++;
      }
      if (i >= src.length) throw CompileError('Text in quotes is never closed', file, line);
      i++;
      out.add(Token(Tok.stringLit, buf.toString(), line));
      continue;
    }
    final p = _puncts.firstWhere((p) => src.startsWith(p, i), orElse: () => '');
    if (p.isEmpty) throw CompileError('Unexpected character "${src[i]}"', file, line);
    out.add(Token(Tok.punct, p, line));
    i += p.length;
  }
  out.add(Token(Tok.eof, '', line));
  return out;
}

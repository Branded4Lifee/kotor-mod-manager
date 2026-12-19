import 'ast.dart';
import 'lexer.dart';

const builtinTypes = {
  'void', 'int', 'float', 'string', 'object', 'vector', 'effect', 'event', 'location', 'talent', 'action',
};

/// The built-in type a word names, or null. The game's own nwscript.nss
/// spells a few in capitals (`INT`), so all-capital names count too.
String? builtinType(String word) {
  if (builtinTypes.contains(word)) return word;
  final lower = word.toLowerCase();
  if (word != word.toUpperCase()) return null;
  if (builtinTypes.contains(lower)) return lower;
  return internalTypes[lower];
}

/// BioWare's own names for types, as the game's nwscript.nss uses on a few
/// lines (`void SetAvailableNPCId(INT nNPC, OBJECT_ID oidNPC);`).
const internalTypes = {
  'object_id': 'object',
  'objectid': 'object',
  'oid': 'object',
  'integer': 'int',
  'bool': 'int',
  'boolean': 'int',
  'dword': 'int',
  'short': 'int',
  'real': 'float',
  'double': 'float',
  'cexostring': 'string',
  'exostring': 'string',
  'resref': 'string',
};

/// Turns tokens into top-level declarations.
class Parser {
  Parser(this.tokens, this.file);

  final List<Token> tokens;
  final String file;
  var _i = 0;

  Token get _t => tokens[_i];
  Token _next() => tokens[_i++];

  CompileError _err(String message, [Token? at]) => CompileError(message, file, (at ?? _t).line);

  Token _expect(String punct) {
    if (!_t.isPunct(punct)) throw _err('Expected "$punct" but found $_t');
    return _next();
  }

  String _ident() {
    if (_t.kind != Tok.ident) throw _err('Expected a name but found $_t');
    return _next().text;
  }

  bool _accept(String punct) {
    if (_t.isPunct(punct)) {
      _i++;
      return true;
    }
    return false;
  }

  bool get _atType =>
      (_t.kind == Tok.ident && builtinType(_t.text) != null) ||
      (_t.isWord('struct') && tokens[_i + 1].kind == Tok.ident && tokens[_i + 2].kind == Tok.ident);

  TypeRef _type() {
    if (_t.isWord('struct')) {
      _i++;
      return TypeRef(_ident(), isStruct: true);
    }
    final name = _ident();
    final type = builtinType(name);
    if (type == null) throw _err('Unknown type $name');
    return TypeRef(type);
  }

  List<TopLevel> parseFile() {
    final out = <TopLevel>[];
    while (_t.kind != Tok.eof) {
      final line = _t.line;
      if (_t.kind == Tok.include) {
        out.add(IncludeDirective(file, line, _next().text));
        continue;
      }
      if (_accept(';')) continue;
      if (_t.isWord('struct') && tokens[_i + 2].isPunct('{')) {
        _i++;
        final name = _ident();
        _expect('{');
        final fields = <(TypeRef, String)>[];
        while (!_accept('}')) {
          final type = _type();
          do {
            fields.add((type, _ident()));
          } while (_accept(','));
          _expect(';');
        }
        _expect(';');
        out.add(StructDef(file, line, name, fields));
        continue;
      }
      final isConst = _t.isWord('const');
      if (isConst) _i++;
      final type = _type();
      final nameTok = _t;
      final name = _ident();
      if (_accept('(')) {
        final params = <Param>[];
        if (!_t.isPunct(')')) {
          do {
            if (_t.isWord('void') && tokens[_i + 1].isPunct(')')) {
              _i++;
              break;
            }
            final pt = _type();
            final pn = _ident();
            params.add(Param(pt, pn, _accept('=') ? _expr() : null));
          } while (_accept(','));
        }
        _expect(')');
        final body = _accept(';') ? null : _block();
        out.add(FuncDecl(file, nameTok.line, type, name, params, body));
        continue;
      }
      out.add(GlobalDecl(file, line, _declRest(type, name, nameTok.line, isConst)));
    }
    return out;
  }

  VarDecl _declRest(TypeRef type, String first, int line, bool isConst) {
    final vars = <Declarator>[Declarator(first, _accept('=') ? _expr() : null, line)];
    while (_accept(',')) {
      final l = _t.line;
      final n = _ident();
      vars.add(Declarator(n, _accept('=') ? _expr() : null, l));
    }
    _expect(';');
    return VarDecl(line, type, vars, isConst: isConst);
  }

  Block _block() {
    final line = _expect('{').line;
    final body = <Stmt>[];
    while (!_accept('}')) {
      if (_t.kind == Tok.eof) throw _err('Missing "}"');
      body.add(_stmt());
    }
    return Block(line, body);
  }

  Stmt _stmt() {
    final t = _t;
    final line = t.line;
    if (t.isPunct('{')) return _block();
    if (_accept(';')) return Empty(line);
    if (t.isWord('const') || _atType) {
      final isConst = t.isWord('const');
      if (isConst) _i++;
      final type = _type();
      final nl = _t.line;
      return _declRest(type, _ident(), nl, isConst);
    }
    if (t.kind == Tok.ident) {
      switch (t.text) {
        case 'if':
          _i++;
          _expect('(');
          final c = _expr();
          _expect(')');
          final then = _stmt();
          Stmt? otherwise;
          if (_t.isWord('else')) {
            _i++;
            otherwise = _stmt();
          }
          return If(line, c, then, otherwise);
        case 'while':
          _i++;
          _expect('(');
          final c = _expr();
          _expect(')');
          return While(line, c, _stmt());
        case 'do':
          _i++;
          final body = _stmt();
          if (!_t.isWord('while')) throw _err('Expected "while" after a do block');
          _i++;
          _expect('(');
          final c = _expr();
          _expect(')');
          _expect(';');
          return DoWhile(line, body, c);
        case 'for':
          _i++;
          _expect('(');
          final init = _t.isPunct(';') ? null : _expr();
          _expect(';');
          final cond = _t.isPunct(';') ? null : _expr();
          _expect(';');
          final step = _t.isPunct(')') ? null : _expr();
          _expect(')');
          return For(line, init, cond, step, _stmt());
        case 'switch':
          _i++;
          _expect('(');
          final v = _expr();
          _expect(')');
          return Switch(line, v, _block().body);
        case 'case':
          _i++;
          final v = _expr();
          _expect(':');
          return Case(line, v);
        case 'default':
          _i++;
          _expect(':');
          return Default(line);
        case 'break':
          _i++;
          _expect(';');
          return Break(line);
        case 'continue':
          _i++;
          _expect(';');
          return Continue(line);
        case 'return':
          _i++;
          final v = _t.isPunct(';') ? null : _expr();
          _expect(';');
          return Return(line, v);
      }
    }
    final e = _expr();
    _expect(';');
    return ExprStmt(line, e);
  }

  // ---- expressions, lowest precedence first ----

  Expr _expr() => _assign();

  static const _assignOps = {'=', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<=', '>>=', '>>>='};

  Expr _assign() {
    final left = _ternary();
    if (_t.kind == Tok.punct && _assignOps.contains(_t.text)) {
      final op = _next();
      return Assign(op.line, op.text, left, _assign());
    }
    return left;
  }

  Expr _ternary() {
    final c = _binary(0);
    if (_t.isPunct('?')) {
      final line = _next().line;
      final a = _assign();
      _expect(':');
      return Ternary(line, c, a, _assign());
    }
    return c;
  }

  static const _levels = [
    ['||'],
    ['&&'],
    ['|'],
    ['^'],
    ['&'],
    ['==', '!='],
    ['<', '>', '<=', '>='],
    ['<<', '>>', '>>>'],
    ['+', '-'],
    ['*', '/', '%'],
  ];

  Expr _binary(int level) {
    if (level == _levels.length) return _unary();
    var left = _binary(level + 1);
    while (_t.kind == Tok.punct && _levels[level].contains(_t.text)) {
      final op = _next();
      left = Binary(op.line, op.text, left, _binary(level + 1));
    }
    return left;
  }

  Expr _unary() {
    final t = _t;
    if (t.kind == Tok.punct && const {'-', '!', '~', '++', '--', '+'}.contains(t.text)) {
      _i++;
      final operand = _unary();
      if (t.text == '+') return operand;
      return Unary(t.line, t.text, operand);
    }
    return _postfix();
  }

  Expr _postfix() {
    var e = _primary();
    while (true) {
      if (_t.isPunct('.')) {
        final line = _next().line;
        e = Field(line, e, _ident());
      } else if (_t.isPunct('++') || _t.isPunct('--')) {
        final op = _next();
        e = Postfix(op.line, op.text, e);
      } else {
        return e;
      }
    }
  }

  Expr _primary() {
    final t = _next();
    switch (t.kind) {
      case Tok.intLit:
        return IntLit(t.line, t.intValue);
      case Tok.floatLit:
        return FloatLit(t.line, t.floatValue);
      case Tok.stringLit:
        var s = t.text;
        while (_t.kind == Tok.stringLit) {
          s += _next().text;
        }
        return StringLit(t.line, s);
      case Tok.ident:
        if (t.text == 'OBJECT_SELF') return ObjectLit(t.line, 0);
        if (t.text == 'OBJECT_INVALID') return ObjectLit(t.line, 1);
        if (_accept('(')) {
          final args = <Expr>[];
          if (!_t.isPunct(')')) {
            do {
              args.add(_expr());
            } while (_accept(','));
          }
          _expect(')');
          return Call(t.line, t.text, args);
        }
        return Name(t.line, t.text);
      case Tok.punct when t.text == '(':
        final e = _expr();
        _expect(')');
        return e;
      case Tok.punct when t.text == '[':
        final parts = <Expr>[];
        if (!_t.isPunct(']')) {
          do {
            parts.add(_expr());
          } while (_accept(','));
        }
        _expect(']');
        return VectorLit(t.line, parts);
      default:
        throw _err('Unexpected $t', t);
    }
  }
}

List<TopLevel> parseScript(String source, String file) => Parser(tokenize(source, file), file).parseFile();

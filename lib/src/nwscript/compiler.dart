import 'dart:typed_data';

import '../patcher/formats/binary.dart';
import 'ast.dart';
import 'lexer.dart';
import 'ncs.dart';
import 'parser.dart';

export 'lexer.dart' show CompileError;

const _engineTypes = ['effect', 'event', 'location', 'talent'];

/// A value type in NWScript.
class NwType {
  const NwType._(this.name, [this.struct]);

  final String name;
  final StructInfo? struct;

  static const void_ = NwType._('void');
  static const int_ = NwType._('int');
  static const float_ = NwType._('float');
  static const string_ = NwType._('string');
  static const object_ = NwType._('object');
  static const vector = NwType._('vector');
  static const action = NwType._('action');
  static const effect = NwType._('effect');
  static const event = NwType._('event');
  static const location = NwType._('location');
  static const talent = NwType._('talent');

  static const byName = {
    'void': void_, 'int': int_, 'float': float_, 'string': string_, 'object': object_, 'vector': vector,
    'action': action, 'effect': effect, 'event': event, 'location': location, 'talent': talent,
  };

  int get size => switch (name) {
        'void' || 'action' => 0,
        'vector' => 12,
        'struct' => struct!.size,
        _ => 4,
      };

  /// 0 to 3 for effect, event, location and talent; -1 otherwise.
  int get engineIndex => _engineTypes.indexOf(name);

  @override
  bool operator ==(Object other) =>
      other is NwType && other.name == name && (name != 'struct' || identical(other.struct, struct));

  @override
  int get hashCode => Object.hash(name, struct);

  @override
  String toString() => name == 'struct' ? 'struct ${struct!.name}' : name;
}

class StructInfo {
  StructInfo(this.name);
  final String name;
  final fields = <String, (NwType, int)>{};
  int size = 0;
}

class _Func {
  _Func(this.name, this.ret, this.params, this.file, {this.action});
  final String name;
  final NwType ret;
  final List<(NwType, String, Expr?)> params;
  final String file;

  /// The engine routine number, for functions from nwscript.nss.
  final int? action;
  FuncDecl? body;
  int? label;

  int get paramSize => params.fold(0, (s, p) => s + p.$1.size);
}

class _Global {
  _Global(this.name, this.type, this.pos, this.init, this.file);
  final String name;
  final NwType type;
  final int pos;
  final Expr? init;
  final String file;
}

class _LValue {
  const _LValue(this.global, this.pos, this.type);
  final bool global;
  final int pos;
  final NwType type;
}

class _Jump {
  _Jump(this.breakLabel, this.continueLabel, this.sp);
  final int breakLabel;

  /// Null for a switch, so `continue` goes to the loop around it.
  final int? continueLabel;
  final int sp;
}

/// Compiles NWScript source (.nss) to bytecode (.ncs).
///
/// Our own compiler, written from the language and format descriptions.
/// [nwscript] is the game's nwscript.nss: its function list gives the
/// engine routine numbers and its variables are constants. [include]
/// returns the source of an included file, or null when it can't be found.
class NwCompiler {
  NwCompiler({required String nwscript, required this.include}) {
    var index = 0;
    for (final top in parseScript(nwscript, 'nwscript.nss')) {
      switch (top) {
        case FuncDecl(:final name, :final returnType, :final params):
          _funcs[name] = _Func(name, _type(returnType, 'nwscript.nss', top.line),
              [for (final p in params) (_type(p.type, 'nwscript.nss', top.line), p.name, p.defaultValue)], 'nwscript.nss',
              action: index++);
        case GlobalDecl(:final decl):
          for (final v in decl.vars) {
            final value = v.init == null ? null : _tryConst(v.init!);
            if (value != null) _consts[v.name] = (_type(decl.type, 'nwscript.nss', v.line), value);
          }
        default:
          break;
      }
    }
  }

  final String? Function(String name) include;

  final _funcs = <String, _Func>{};
  final _consts = <String, (NwType, Object)>{};
  final _structs = <String, StructInfo>{};
  final _globals = <String, _Global>{};
  var _globalSize = 0;

  late NcsWriter _w;
  var _file = '';
  var _sp = 0;
  var _ret = NwType.void_;
  final _scopes = <Map<String, (NwType, int)>>[];
  final _scopeStart = <int>[];
  final _jumps = <_Jump>[];
  final _todo = <_Func>[];

  /// The number of engine routines nwscript.nss listed.
  int get actionCount => _funcs.values.where((f) => f.action != null).length;

  Uint8List compile(String source, String file) {
    final tops = <TopLevel>[];
    final seen = <String>{'nwscript'};
    void load(String src, String name) {
      for (final t in parseScript(src, name)) {
        if (t is IncludeDirective) {
          final key = t.name.toLowerCase().replaceAll(RegExp(r'\.nss$'), '');
          if (!seen.add(key)) continue;
          final text = include(key);
          if (text == null) throw CompileError('Can\'t find the included file $key.nss', t.file, t.line);
          load(text, '$key.nss');
        } else {
          tops.add(t);
        }
      }
    }

    load(source, file);
    final userFuncs = <_Func>[];
    final globalDecls = <(GlobalDecl, Declarator)>[];
    for (final t in tops) {
      _file = t.file;
      switch (t) {
        case StructDef(:final name, :final fields):
          if (_structs.containsKey(name)) throw CompileError('struct $name is defined twice', t.file, t.line);
          final info = _structs[name] = StructInfo(name);
          for (final (tr, fname) in fields) {
            final ft = _type(tr, t.file, t.line);
            info.fields[fname] = (ft, info.size);
            info.size += ft.size;
          }
        case FuncDecl(:final name):
          final f = _Func(name, _type(t.returnType, t.file, t.line),
              [for (final p in t.params) (_type(p.type, t.file, t.line), p.name, p.defaultValue)], t.file);
          final old = _funcs[name];
          if (old != null) {
            if (old.action != null) throw CompileError('$name is already a game function', t.file, t.line);
            if (old.ret != f.ret || old.params.length != f.params.length) {
              throw CompileError('$name doesn\'t match its earlier declaration', t.file, t.line);
            }
            if (t.body != null) {
              if (old.body != null) throw CompileError('$name is defined twice', t.file, t.line);
              old.body = t;
            }
          } else {
            f.body = t.body == null ? null : t;
            _funcs[name] = f;
            userFuncs.add(f);
          }
        case GlobalDecl(:final decl):
          final type = _type(decl.type, t.file, t.line);
          for (final v in decl.vars) {
            if (decl.isConst) {
              final value = v.init == null ? null : _tryConst(v.init!);
              if (value == null) throw CompileError('const ${v.name} needs a constant value', t.file, v.line);
              _consts[v.name] = (type, value);
            } else {
              if (_globals.containsKey(v.name)) throw CompileError('${v.name} is declared twice', t.file, v.line);
              _globals[v.name] = _Global(v.name, type, _globalSize, v.init, t.file);
              _globalSize += type.size;
              globalDecls.add((t, v));
            }
          }
        case IncludeDirective():
          break;
      }
    }

    final main = _funcs['main'];
    final cond = _funcs['StartingConditional'];
    final entry = (main?.body != null && main?.action == null) ? main! : cond;
    if (entry == null || entry.body == null || entry.action != null) {
      throw CompileError('The script has no main() or StartingConditional()', file, 1);
    }
    final isCond = entry.name == 'StartingConditional';
    if (isCond && entry.ret != NwType.int_) throw CompileError('StartingConditional must return int', file, 1);
    if (!isCond && entry.ret != NwType.void_) throw CompileError('main must return void', file, 1);
    if (entry.params.isNotEmpty) throw CompileError('${entry.name} can\'t take arguments', file, 1);

    _w = NcsWriter();
    final g = _globalSize;
    if (isCond) _w.op(Op.rsAdd, Ty.int_);
    if (g == 0) {
      _w.jump(Op.jsr, _labelOf(entry));
      _w.op(Op.retn);
    } else {
      final globalsLabel = _w.newLabel();
      _w.jump(Op.jsr, globalsLabel);
      _w.op(Op.retn);
      _w.place(globalsLabel);
      _sp = 0;
      for (final gl in _globals.values) {
        _file = gl.file;
        _pushDefault(gl.type);
      }
      _w.op(Op.saveBp);
      _sp = 0;
      _ret = NwType.void_;
      for (final (decl, v) in globalDecls) {
        _file = decl.file;
        final gl = _globals[v.name]!;
        if (v.init == null) continue;
        final t = _expr(v.init!);
        _check(t, gl.type, v.line, 'Can\'t set ${gl.type} ${v.name} to a $t');
        _store(_LValue(true, gl.pos, gl.type));
        _pop(t.size);
      }
      if (isCond) {
        _w.op(Op.rsAdd, Ty.int_);
        _w.jump(Op.jsr, _labelOf(entry));
        _w.copy(Op.cpDownSp, -(12 + g), 4);
        _w.movSp(-4);
      } else {
        _w.jump(Op.jsr, _labelOf(entry));
      }
      _w.op(Op.restoreBp);
      _w.movSp(-g);
      _w.op(Op.retn);
    }
    while (_todo.isNotEmpty) {
      _function(_todo.removeLast());
    }
    return _w.finish();
  }

  int _labelOf(_Func f) {
    if (f.label == null) {
      f.label = _w.newLabel();
      _todo.add(f);
    }
    return f.label!;
  }

  NwType _type(TypeRef t, String file, int line) {
    if (t.isStruct) {
      final s = _structs[t.name];
      if (s == null) throw CompileError('Unknown struct ${t.name}', file, line);
      return NwType._('struct', s);
    }
    return NwType.byName[t.name] ?? (throw CompileError('Unknown type ${t.name}', file, line));
  }

  CompileError _err(String message, int line) => CompileError(message, _file, line);

  void _check(NwType got, NwType want, int line, String message) {
    if (got != want) throw _err(message, line);
  }

  // ---- functions and statements ----

  void _function(_Func f) {
    final decl = f.body;
    if (decl == null) throw CompileError('${f.name} is declared but has no body', f.file, 1);
    _file = f.file;
    _w.place(f.label!);
    _ret = f.ret;
    _scopes
      ..clear()
      ..add({});
    _scopeStart
      ..clear()
      ..add(0);
    _jumps.clear();
    var pos = f.paramSize;
    for (final (type, name, _) in f.params) {
      pos -= type.size;
      _scopes.last[name] = (type, pos);
    }
    _sp = f.paramSize;
    for (final s in decl.body!.body) {
      _stmt(s);
    }
    _w.movSp(-_sp);
    _w.op(Op.retn);
  }

  void _pushScope() {
    _scopes.add({});
    _scopeStart.add(_sp);
  }

  void _popScope() {
    _scopes.removeLast();
    final start = _scopeStart.removeLast();
    _w.movSp(start - _sp);
    _sp = start;
  }

  void _pop(int size) {
    _w.movSp(-size);
    _sp -= size;
  }

  void _scoped(Stmt s) {
    _pushScope();
    _stmt(s);
    _popScope();
  }

  void _stmt(Stmt s) {
    switch (s) {
      case Block(:final body):
        _pushScope();
        for (final b in body) {
          _stmt(b);
        }
        _popScope();
      case Empty():
        break;
      case ExprStmt(:final expr):
        _pop(_expr(expr).size);
      case VarDecl(:final type, :final vars):
        final t = _type(type, _file, s.line);
        if (t == NwType.void_ || t == NwType.action) throw _err('Variables can\'t be of type $t', s.line);
        for (final v in vars) {
          if (_scopes.last.containsKey(v.name)) throw _err('${v.name} is declared twice', v.line);
          if (v.init != null) {
            final got = _expr(v.init!);
            _check(got, t, v.line, 'Can\'t set $t ${v.name} to a $got');
          } else {
            _pushDefault(t);
          }
          _scopes.last[v.name] = (t, _sp - t.size);
        }
      case If(:final cond, :final then, :final otherwise):
        _condition(cond, s.line);
        final elseLabel = _w.newLabel();
        _w.jump(Op.jz, elseLabel);
        _sp -= 4;
        _scoped(then);
        if (otherwise != null) {
          final end = _w.newLabel();
          _w.jump(Op.jmp, end);
          _w.place(elseLabel);
          _scoped(otherwise);
          _w.place(end);
        } else {
          _w.place(elseLabel);
        }
      case While(:final cond, :final body):
        final top = _w.newLabel();
        final end = _w.newLabel();
        _w.place(top);
        _condition(cond, s.line);
        _w.jump(Op.jz, end);
        _sp -= 4;
        _jumps.add(_Jump(end, top, _sp));
        _scoped(body);
        _jumps.removeLast();
        _w.jump(Op.jmp, top);
        _w.place(end);
      case DoWhile(:final body, :final cond):
        final top = _w.newLabel();
        final next = _w.newLabel();
        final end = _w.newLabel();
        _w.place(top);
        _jumps.add(_Jump(end, next, _sp));
        _scoped(body);
        _jumps.removeLast();
        _w.place(next);
        _condition(cond, s.line);
        _w.jump(Op.jnz, top);
        _sp -= 4;
        _w.place(end);
      case For(:final init, :final cond, :final step, :final body):
        if (init != null) _pop(_expr(init).size);
        final top = _w.newLabel();
        final next = _w.newLabel();
        final end = _w.newLabel();
        _w.place(top);
        if (cond != null) {
          _condition(cond, s.line);
          _w.jump(Op.jz, end);
          _sp -= 4;
        }
        _jumps.add(_Jump(end, next, _sp));
        _scoped(body);
        _jumps.removeLast();
        _w.place(next);
        if (step != null) _pop(_expr(step).size);
        _w.jump(Op.jmp, top);
        _w.place(end);
      case Switch(:final value, :final body):
        _switch(value, body, s.line);
      case Case() || Default():
        throw _err('case outside a switch', s.line);
      case Break():
        final j = _jumps.isEmpty ? null : _jumps.last;
        if (j == null) throw _err('break outside a loop or switch', s.line);
        _w.movSp(j.sp - _sp);
        _w.jump(Op.jmp, j.breakLabel);
      case Continue():
        final j = _jumps.lastWhere((j) => j.continueLabel != null, orElse: () => throw _err('continue outside a loop', s.line));
        _w.movSp(j.sp - _sp);
        _w.jump(Op.jmp, j.continueLabel!);
      case Return(:final value):
        if (value == null) {
          if (_ret != NwType.void_) throw _err('This function must return a $_ret', s.line);
        } else {
          final t = _expr(value);
          _check(t, _ret, s.line, 'Returns a $t where a $_ret is expected');
          _w.copy(Op.cpDownSp, -_ret.size - _sp, _ret.size);
          _sp -= t.size;
          _w.movSp(-t.size);
        }
        _w.movSp(-_sp);
        _w.op(Op.retn);
    }
  }

  void _condition(Expr e, int line) {
    final t = _expr(e);
    _check(t, NwType.int_, line, 'A condition must be an int, not a $t');
  }

  void _switch(Expr value, List<Stmt> body, int line) {
    final t = _expr(value);
    _check(t, NwType.int_, line, 'switch needs an int, not a $t');
    final switchSp = _sp;
    final labels = <Stmt, int>{};
    int? defaultLabel;
    for (final s in body) {
      if (s is Case) {
        final v = _tryConst(s.value);
        if (v is! int) throw _err('A case value must be a constant int', s.line);
        final l = labels[s] = _w.newLabel();
        _w.copy(Op.cpTopSp, -4, 4);
        _w.constInt(v);
        _w.op(Op.equal, Ty.ii);
        _w.jump(Op.jnz, l);
      } else if (s is Default) {
        if (defaultLabel != null) throw _err('Two default labels in one switch', s.line);
        defaultLabel = labels[s] = _w.newLabel();
      }
    }
    final end = _w.newLabel();
    _w.jump(Op.jmp, defaultLabel ?? end);
    _jumps.add(_Jump(end, null, switchSp));
    _pushScope();
    for (final s in body) {
      if (s is Case || s is Default) {
        if (_sp != switchSp) throw _err('Put variables declared inside a case in { } braces', s.line);
        _w.place(labels[s]!);
      } else {
        _stmt(s);
      }
    }
    _popScope();
    _jumps.removeLast();
    _w.place(end);
    _pop(4);
  }

  // ---- expressions ----

  void _pushDefault(NwType t) {
    switch (t.name) {
      case 'int':
        _w.op(Op.rsAdd, Ty.int_);
      case 'float':
        _w.op(Op.rsAdd, Ty.float_);
      case 'string':
        _w.op(Op.rsAdd, Ty.string_);
      case 'object':
        _w.op(Op.rsAdd, Ty.object_);
      case 'vector':
        for (var i = 0; i < 3; i++) {
          _w.op(Op.rsAdd, Ty.float_);
        }
        _sp += 12;
        return;
      case 'struct':
        for (final (ft, _) in t.struct!.fields.values) {
          _pushDefault(ft);
        }
        return;
      default:
        if (t.engineIndex < 0) throw StateError('No default for $t');
        _w.op(Op.rsAdd, Ty.engine0 + t.engineIndex);
    }
    _sp += 4;
  }

  _LValue? _lvalue(Expr e) {
    switch (e) {
      case Name(:final name):
        for (final scope in _scopes.reversed) {
          final v = scope[name];
          if (v != null) return _LValue(false, v.$2, v.$1);
        }
        final g = _globals[name];
        if (g != null) return _LValue(true, g.pos, g.type);
        return null;
      case Field(:final target, :final name):
        final base = _lvalue(target);
        if (base == null) return null;
        final (ft, off) = _field(base.type, name, e.line);
        return _LValue(base.global, base.pos + off, ft);
      default:
        return null;
    }
  }

  (NwType, int) _field(NwType t, String name, int line) {
    if (t == NwType.vector) {
      final i = const ['x', 'y', 'z'].indexOf(name);
      if (i < 0) throw _err('A vector has only x, y and z', line);
      return (NwType.float_, i * 4);
    }
    if (t.name != 'struct') throw _err('A $t has no fields', line);
    return t.struct!.fields[name] ?? (throw _err('$t has no field $name', line));
  }

  void _load(_LValue v) {
    if (v.global) {
      _w.copy(Op.cpTopBp, v.pos - _globalSize, v.type.size);
    } else {
      _w.copy(Op.cpTopSp, v.pos - _sp, v.type.size);
    }
    _sp += v.type.size;
  }

  /// Copies the value on top of the stack into [v]; the value stays.
  void _store(_LValue v) {
    if (v.global) {
      _w.copy(Op.cpDownBp, v.pos - _globalSize, v.type.size);
    } else {
      _w.copy(Op.cpDownSp, v.pos - _sp, v.type.size);
    }
  }

  void _pushConst(NwType t, Object value) {
    switch (value) {
      case int v when t == NwType.object_:
        _w.constObject(v);
      case int v:
        _w.constInt(v);
      case double v:
        _w.constFloat(v);
      case String v:
        _w.constString(encodeText(v));
      case List<double> v:
        for (final x in v) {
          _w.constFloat(x);
        }
        _sp += 12;
        return;
      default:
        throw StateError('Bad constant $value');
    }
    _sp += 4;
  }

  NwType _expr(Expr e) {
    switch (e) {
      case IntLit(:final value):
        _w.constInt(value);
        _sp += 4;
        return NwType.int_;
      case FloatLit(:final value):
        _w.constFloat(value);
        _sp += 4;
        return NwType.float_;
      case StringLit(:final value):
        _w.constString(encodeText(value));
        _sp += 4;
        return NwType.string_;
      case ObjectLit(:final value):
        _w.constObject(value);
        _sp += 4;
        return NwType.object_;
      case VectorLit(:final parts):
        if (parts.length != 3) throw _err('A vector needs three numbers', e.line);
        for (final p in parts) {
          _check(_expr(p), NwType.float_, e.line, 'A vector is made of floats');
        }
        return NwType.vector;
      case Name(:final name):
        final lv = _lvalue(e);
        if (lv != null) {
          _load(lv);
          return lv.type;
        }
        final c = _consts[name];
        if (c != null) {
          _pushConst(c.$1, c.$2);
          return c.$1;
        }
        throw _err('Unknown name $name', e.line);
      case Field(:final target, :final name):
        final lv = _lvalue(e);
        if (lv != null) {
          _load(lv);
          return lv.type;
        }
        final t = _expr(target);
        final (ft, off) = _field(t, name, e.line);
        _w.destruct(t.size, off, ft.size);
        _sp += ft.size - t.size;
        return ft;
      case Call():
        return _call(e);
      case Unary(:final op, :final operand):
        return _unary(e, op, operand);
      case Postfix(:final op, :final operand):
        final lv = _lvalue(operand);
        if (lv == null || lv.type != NwType.int_) throw _err('$op needs an int variable', e.line);
        _load(lv);
        _step(lv, op == '++');
        return NwType.int_;
      case Binary(:final op, :final left, :final right):
        if (op == '&&' || op == '||') {
          _condition(left, e.line);
          final end = _w.newLabel();
          _w.copy(Op.cpTopSp, -4, 4);
          _w.jump(op == '&&' ? Op.jz : Op.jnz, end);
          _condition(right, e.line);
          _w.op(op == '&&' ? Op.logAnd : Op.logOr, Ty.ii);
          _sp -= 4;
          _w.place(end);
          return NwType.int_;
        }
        final lt = _expr(left);
        final rt = _expr(right);
        return _binaryOp(op, lt, rt, e.line);
      case Assign(:final op, :final target, :final value):
        final lv = _lvalue(target);
        if (lv == null) throw _err('Can only assign to a variable', e.line);
        if (op == '=') {
          final t = _expr(value);
          _check(t, lv.type, e.line, 'Can\'t assign a $t to a ${lv.type}');
        } else {
          _load(lv);
          final rt = _expr(value);
          final t = _binaryOp(op.substring(0, op.length - 1), lv.type, rt, e.line);
          _check(t, lv.type, e.line, 'Can\'t store a $t in a ${lv.type}');
        }
        _store(lv);
        return lv.type;
      case Ternary(:final cond, :final then, :final otherwise):
        _condition(cond, e.line);
        final elseLabel = _w.newLabel();
        final end = _w.newLabel();
        _w.jump(Op.jz, elseLabel);
        _sp -= 4;
        final a = _expr(then);
        _w.jump(Op.jmp, end);
        _w.place(elseLabel);
        _sp -= a.size;
        final b = _expr(otherwise);
        _check(b, a, e.line, 'Both sides of ? : must have the same type');
        _w.place(end);
        return a;
    }
  }

  /// Adds or subtracts one from an int variable in place.
  void _step(_LValue lv, bool up) {
    if (lv.global) {
      _w.opInt(up ? Op.incIBp : Op.decIBp, Ty.int_, lv.pos - _globalSize);
    } else {
      _w.opInt(up ? Op.incISp : Op.decISp, Ty.int_, lv.pos - _sp);
    }
  }

  NwType _unary(Expr e, String op, Expr operand) {
    if (op == '-' && operand is IntLit) return _expr(IntLit(e.line, -operand.value));
    if (op == '-' && operand is FloatLit) return _expr(FloatLit(e.line, -operand.value));
    if (op == '++' || op == '--') {
      final lv = _lvalue(operand);
      if (lv == null || lv.type != NwType.int_) throw _err('$op needs an int variable', e.line);
      _step(lv, op == '++');
      _load(lv);
      return NwType.int_;
    }
    final t = _expr(operand);
    switch (op) {
      case '-' when t == NwType.int_:
        _w.op(Op.neg, Ty.int_);
      case '-' when t == NwType.float_:
        _w.op(Op.neg, Ty.float_);
      case '!' when t == NwType.int_:
        _w.op(Op.not, Ty.int_);
      case '~' when t == NwType.int_:
        _w.op(Op.comp, Ty.int_);
      default:
        throw _err('Can\'t use $op on a $t', e.line);
    }
    return t;
  }

  static const _intOps = {
    '%': Op.mod, '|': Op.incOr, '^': Op.excOr, '&': Op.boolAnd, '<<': Op.shLeft, '>>': Op.shRight,
    '>>>': Op.ushRight,
  };

  NwType _binaryOp(String op, NwType l, NwType r, int line) {
    final i = NwType.int_;
    final f = NwType.float_;
    final v = NwType.vector;
    (int, NwType)? pick() {
      switch (op) {
        case '+' || '-' || '*' || '/':
          final code = const {'+': Op.add, '-': Op.sub, '*': Op.mul, '/': Op.div}[op]!;
          if (l == i && r == i) return (code, i);
          if (l == f && r == f) return (code, f);
          if (l == i && r == f) return (code, f);
          if (l == f && r == i) return (code, f);
          if (op == '+' && l == NwType.string_ && r == NwType.string_) return (code, NwType.string_);
          if ((op == '+' || op == '-') && l == v && r == v) return (code, v);
          if ((op == '*' || op == '/') && l == v && r == f) return (code, v);
          if (op == '*' && l == f && r == v) return (code, v);
          return null;
        case '==' || '!=':
          return l == r && l != NwType.vector && l.size > 0 ? (op == '==' ? Op.equal : Op.notEqual, i) : null;
        case '<' || '>' || '<=' || '>=':
          final code = const {'<': Op.lt, '>': Op.gt, '<=': Op.leq, '>=': Op.geq}[op]!;
          return l == r && (l == i || l == f) ? (code, i) : null;
        default:
          final code = _intOps[op];
          return code != null && l == i && r == i ? (code, i) : null;
      }
    }

    final p = pick() ?? (throw _err('Can\'t use $op on a $l and a $r', line));
    final (code, result) = p;
    if (l.name == 'struct') {
      _w.equalStruct(code, l.size);
    } else {
      _w.op(code, _pairType(l, r));
    }
    _sp += result.size - l.size - r.size;
    return result;
  }

  int _pairType(NwType l, NwType r) {
    if (l == r) {
      switch (l.name) {
        case 'int':
          return Ty.ii;
        case 'float':
          return Ty.ff;
        case 'object':
          return Ty.oo;
        case 'string':
          return Ty.ss;
        case 'vector':
          return Ty.vv;
      }
      return Ty.engine0Pair + l.engineIndex;
    }
    if (l == NwType.int_ && r == NwType.float_) return Ty.if_;
    if (l == NwType.float_ && r == NwType.int_) return Ty.fi;
    if (l == NwType.vector && r == NwType.float_) return Ty.vf;
    if (l == NwType.float_ && r == NwType.vector) return Ty.fv;
    throw StateError('No type pair for $l, $r');
  }

  NwType _call(Call c) {
    final f = _funcs[c.name];
    if (f == null) throw _err('Unknown function ${c.name}', c.line);
    if (c.args.length > f.params.length) throw _err('${c.name} takes at most ${f.params.length} arguments', c.line);
    final args = <Expr>[];
    for (var k = 0; k < f.params.length; k++) {
      if (k < c.args.length) {
        args.add(c.args[k]);
      } else {
        final d = f.params[k].$3;
        if (d == null) throw _err('${c.name} needs a value for ${f.params[k].$2}', c.line);
        args.add(d);
      }
    }
    final before = _sp;
    if (f.action == null && f.ret.size > 0) _pushDefault(f.ret);
    for (var k = args.length - 1; k >= 0; k--) {
      final (want, pname, _) = f.params[k];
      if (want == NwType.action) {
        if (f.action == null) throw _err('Only game functions can take an action', c.line);
        _actionArg(args[k]);
        continue;
      }
      final saveFile = _file;
      final got = _expr(args[k]);
      _file = saveFile;
      _check(got, want, c.line, '${c.name}: $pname should be a $want, not a $got');
    }
    if (f.action != null) {
      _w.action(f.action!, f.params.length);
    } else {
      _w.jump(Op.jsr, _labelOf(f));
    }
    _sp = before + f.ret.size;
    return f.ret;
  }

  /// An `action` argument is saved code that the game runs later, such as
  /// the second argument of DelayCommand.
  void _actionArg(Expr e) {
    _w.storeState(_globalSize, _sp);
    final after = _w.newLabel();
    _w.jump(Op.jmp, after);
    final before = _sp;
    _pop(_expr(e).size);
    assert(_sp == before);
    _w.op(Op.retn);
    _w.place(after);
  }

  // ---- constants ----

  Object? _tryConst(Expr e) {
    switch (e) {
      case IntLit(:final value):
        return value;
      case FloatLit(:final value):
        return value;
      case StringLit(:final value):
        return value;
      case ObjectLit(:final value):
        return value;
      case VectorLit(:final parts) when parts.length == 3:
        final xs = [for (final p in parts) _tryConst(p)];
        if (xs.any((x) => x is! double)) return null;
        return xs.cast<double>();
      case Name(:final name):
        return _consts[name]?.$2;
      case Unary(op: '-', :final operand):
        final v = _tryConst(operand);
        return v is int ? (-v).toSigned(32) : (v is double ? -v : null);
      case Unary(op: '~', :final operand):
        final v = _tryConst(operand);
        return v is int ? (~v).toSigned(32) : null;
      case Unary(op: '!', :final operand):
        final v = _tryConst(operand);
        return v is int ? (v == 0 ? 1 : 0) : null;
      case Binary(:final op, :final left, :final right):
        final a = _tryConst(left);
        final b = _tryConst(right);
        if (a is int && b is int) {
          return switch (op) {
            '+' => (a + b).toSigned(32),
            '-' => (a - b).toSigned(32),
            '*' => (a * b).toSigned(32),
            '/' when b != 0 => a ~/ b,
            '%' when b != 0 => a.remainder(b),
            '|' => a | b,
            '&' => a & b,
            '^' => a ^ b,
            '<<' => (a << b).toSigned(32),
            '>>' => a >> b,
            _ => null,
          };
        }
        if (a is num && b is num && (a is double || b is double)) {
          final x = a.toDouble();
          final y = b.toDouble();
          return switch (op) { '+' => x + y, '-' => x - y, '*' => x * y, '/' => x / y, _ => null };
        }
        if (a is String && b is String && op == '+') return a + b;
        return null;
      default:
        return null;
    }
  }
}

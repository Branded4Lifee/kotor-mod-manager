import 'dart:typed_data';

import 'package:kotor_mod_manager/src/nwscript/ncs.dart';

/// A small NCS interpreter for tests. It follows the same reading of the
/// format as the compiler, so it checks the compiler's stack bookkeeping,
/// not the game's behaviour.
class TestVm {
  TestVm(Uint8List ncs) {
    for (final i in disassemble(ncs)) {
      code[i.address] = i;
    }
  }

  final code = <int, NcsInstruction>{};
  final out = <String>[];
  var stack = <Object>[];
  var bp = 0;
  final _calls = <int>[];
  (int, List<Object>, List<Object>)? _stored;
  final _delayed = <(int, List<Object>, List<Object>)>[];
  var steps = 0;

  static const testNwscript = '''
int TRUE = 1;
int FALSE = 0;
float PI = 3.14;
string HELLO = "hi";
void PrintInteger(int n);
void PrintString(string s);
void PrintFloat(float f);
void DelayCommand(float fSeconds, action aAction);
int Twice(int n = 5);
vector Vector(float x = 0.0, float y = 0.0, float z = 0.0);
void PrintVector(vector v);
void PrintObject(object o = OBJECT_SELF);
''';

  /// Runs from the start, then any delayed actions. Returns the stack.
  List<Object> run() {
    _exec(13);
    while (_delayed.isNotEmpty) {
      final (addr, bpCells, spCells) = _delayed.removeAt(0);
      stack = [...bpCells, ...spCells];
      bp = bpCells.length;
      _exec(addr);
    }
    return stack;
  }

  Object _pop() => stack.removeLast();
  int _cells(int bytes) => bytes ~/ 4;

  void _exec(int pc) {
    while (true) {
      if (++steps > 100000) throw StateError('Too many steps');
      final i = code[pc] ?? (throw StateError('No instruction at $pc'));
      var next = pc + _length(i);
      final a = i.args;
      switch (i.op) {
        case Op.cpDownSp || Op.cpDownBp:
          final n = _cells(a[1] as int);
          final base = i.op == Op.cpDownSp ? stack.length : bp;
          final dst = base + _cells(a[0] as int);
          for (var k = 0; k < n; k++) {
            stack[dst + k] = stack[stack.length - n + k];
          }
        case Op.cpTopSp || Op.cpTopBp:
          final n = _cells(a[1] as int);
          final base = i.op == Op.cpTopSp ? stack.length : bp;
          final src = base + _cells(a[0] as int);
          stack.addAll(stack.sublist(src, src + n));
        case Op.rsAdd:
          stack.add(switch (i.type) { Ty.int_ => 0, Ty.float_ => 0.0, Ty.string_ => '', Ty.object_ => 'obj1', _ => 'engine' });
        case Op.constant:
          stack.add(switch (i.type) {
            Ty.string_ => (a[0] as String).substring(1, (a[0] as String).length - 1),
            Ty.object_ => 'obj${a[0]}',
            _ => a[0],
          });
        case Op.action:
          _action(a[0] as int);
        case Op.logAnd || Op.logOr || Op.incOr || Op.excOr || Op.boolAnd || Op.shLeft || Op.shRight || Op.ushRight || Op.mod:
          final y = _pop() as int;
          final x = _pop() as int;
          stack.add(switch (i.op) {
            Op.logAnd => (x != 0 && y != 0) ? 1 : 0,
            Op.logOr => (x != 0 || y != 0) ? 1 : 0,
            Op.incOr => x | y,
            Op.excOr => x ^ y,
            Op.boolAnd => x & y,
            Op.shLeft => x << y,
            Op.shRight => x >> y,
            Op.ushRight => (x.toUnsigned(32)) >> y,
            _ => x.remainder(y),
          });
        case Op.equal || Op.notEqual:
          final n = i.type == Ty.tt ? _cells(a[0] as int) : 1;
          final y = stack.sublist(stack.length - n);
          final x = stack.sublist(stack.length - 2 * n, stack.length - n);
          stack.length -= 2 * n;
          var same = true;
          for (var k = 0; k < n; k++) {
            if (x[k] != y[k]) same = false;
          }
          stack.add((same == (i.op == Op.equal)) ? 1 : 0);
        case Op.geq || Op.gt || Op.lt || Op.leq:
          final y = _pop() as num;
          final x = _pop() as num;
          final r = switch (i.op) { Op.geq => x >= y, Op.gt => x > y, Op.lt => x < y, _ => x <= y };
          stack.add(r ? 1 : 0);
        case Op.add || Op.sub || Op.mul || Op.div:
          _arith(i.op, i.type);
        case Op.neg:
          stack.add(-(_pop() as num));
        case Op.comp:
          stack.add(~(_pop() as int));
        case Op.not:
          stack.add((_pop() as int) == 0 ? 1 : 0);
        case Op.movSp:
          stack.length += _cells(a[0] as int);
        case Op.jmp:
          next = pc + (a[0] as int);
        case Op.jsr:
          _calls.add(next);
          next = pc + (a[0] as int);
        case Op.jz || Op.jnz:
          final v = _pop() as int;
          if ((v == 0) == (i.op == Op.jz)) next = pc + (a[0] as int);
        case Op.retn:
          if (_calls.isEmpty) return;
          next = _calls.removeLast();
        case Op.destruct:
          final n = _cells(a[0] as int);
          final keep = stack.sublist(stack.length - n + _cells(a[1] as int), stack.length - n + _cells(a[1] as int) + _cells(a[2] as int));
          stack.length -= n;
          stack.addAll(keep);
        case Op.incISp || Op.decISp:
          final at = stack.length + _cells(a[0] as int);
          stack[at] = (stack[at] as int) + (i.op == Op.incISp ? 1 : -1);
        case Op.incIBp || Op.decIBp:
          final at = bp + _cells(a[0] as int);
          stack[at] = (stack[at] as int) + (i.op == Op.incIBp ? 1 : -1);
        case Op.saveBp:
          final old = bp;
          bp = stack.length;
          stack.add(old);
        case Op.restoreBp:
          bp = _pop() as int;
        case Op.storeState:
          final bpCells = stack.sublist(bp - _cells(a[0] as int), bp);
          final spCells = stack.sublist(stack.length - _cells(a[1] as int));
          _stored = (pc + i.type, bpCells, spCells);
        default:
          throw StateError('Unhandled $i');
      }
      pc = next;
    }
  }

  int _length(NcsInstruction i) => switch (i.op) {
        Op.cpDownSp || Op.cpTopSp || Op.cpDownBp || Op.cpTopBp => 8,
        Op.constant => i.type == Ty.string_ ? 4 + (i.args[0] as String).length - 2 : 6,
        Op.action => 5,
        Op.movSp || Op.jmp || Op.jsr || Op.jz || Op.jnz || Op.decISp || Op.incISp || Op.decIBp || Op.incIBp => 6,
        Op.destruct => 8,
        Op.storeState => 10,
        Op.equal || Op.notEqual when i.type == Ty.tt => 4,
        _ => 2,
      };

  void _arith(int op, int type) {
    List<double> vec() {
      final v = stack.sublist(stack.length - 3).cast<double>();
      stack.length -= 3;
      return v;
    }

    double f(double x, double y) => switch (op) { Op.add => x + y, Op.sub => x - y, Op.mul => x * y, _ => x / y };
    switch (type) {
      case Ty.vv:
        final y = vec();
        final x = vec();
        stack.addAll([for (var k = 0; k < 3; k++) f(x[k], y[k])]);
      case Ty.vf:
        final y = _pop() as double;
        final x = vec();
        stack.addAll([for (final c in x) f(c, y)]);
      case Ty.fv:
        final y = vec();
        final x = _pop() as double;
        stack.addAll([for (final c in y) f(x, c)]);
      case Ty.ss:
        final y = _pop() as String;
        stack.add((_pop() as String) + y);
      case Ty.ii:
        final y = _pop() as int;
        final x = _pop() as int;
        stack.add(switch (op) { Op.add => x + y, Op.sub => x - y, Op.mul => x * y, _ => x ~/ y });
      default:
        final y = (_pop() as num).toDouble();
        final x = (_pop() as num).toDouble();
        stack.add(f(x, y));
    }
  }

  void _action(int n) {
    switch (n) {
      case 0:
        out.add('${_pop()}');
      case 1:
        out.add(_pop() as String);
      case 2:
        out.add((_pop() as double).toStringAsFixed(2));
      case 3:
        _pop();
        _delayed.add(_stored!);
      case 4:
        stack.add((_pop() as int) * 2);
      case 5:
        final x = _pop();
        final y = _pop();
        final z = _pop();
        stack.addAll([x, y, z]);
      case 6:
        final v = stack.sublist(stack.length - 3).cast<double>();
        stack.length -= 3;
        out.add(v.map((c) => c.toStringAsFixed(1)).join(','));
      case 7:
        out.add(_pop() as String);
      default:
        throw StateError('Unknown action $n');
    }
  }
}

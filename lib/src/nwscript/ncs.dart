import 'dart:typed_data';

/// NCS bytecode: opcode numbers, a writer with jump labels, and a reader
/// that turns a compiled script back into text.
///
/// Written from the public description of the format. Every number is
/// big-endian. A jump's offset counts from the start of the jump.
abstract final class Op {
  static const cpDownSp = 0x01;
  static const rsAdd = 0x02;
  static const cpTopSp = 0x03;
  static const constant = 0x04;
  static const action = 0x05;
  static const logAnd = 0x06;
  static const logOr = 0x07;
  static const incOr = 0x08;
  static const excOr = 0x09;
  static const boolAnd = 0x0A;
  static const equal = 0x0B;
  static const notEqual = 0x0C;
  static const geq = 0x0D;
  static const gt = 0x0E;
  static const lt = 0x0F;
  static const leq = 0x10;
  static const shLeft = 0x11;
  static const shRight = 0x12;
  static const ushRight = 0x13;
  static const add = 0x14;
  static const sub = 0x15;
  static const mul = 0x16;
  static const div = 0x17;
  static const mod = 0x18;
  static const neg = 0x19;
  static const comp = 0x1A;
  static const movSp = 0x1B;
  static const jmp = 0x1D;
  static const jsr = 0x1E;
  static const jz = 0x1F;
  static const retn = 0x20;
  static const destruct = 0x21;
  static const not = 0x22;
  static const decISp = 0x23;
  static const incISp = 0x24;
  static const jnz = 0x25;
  static const cpDownBp = 0x26;
  static const cpTopBp = 0x27;
  static const decIBp = 0x28;
  static const incIBp = 0x29;
  static const saveBp = 0x2A;
  static const restoreBp = 0x2B;
  static const storeState = 0x2C;
  static const nop = 0x2D;
  static const size = 0x42;

  static const names = {
    cpDownSp: 'CPDOWNSP', rsAdd: 'RSADD', cpTopSp: 'CPTOPSP', constant: 'CONST', action: 'ACTION',
    logAnd: 'LOGAND', logOr: 'LOGOR', incOr: 'INCOR', excOr: 'EXCOR', boolAnd: 'BOOLAND', equal: 'EQUAL',
    notEqual: 'NEQUAL', geq: 'GEQ', gt: 'GT', lt: 'LT', leq: 'LEQ', shLeft: 'SHLEFT', shRight: 'SHRIGHT',
    ushRight: 'USHRIGHT', add: 'ADD', sub: 'SUB', mul: 'MUL', div: 'DIV', mod: 'MOD', neg: 'NEG', comp: 'COMP',
    movSp: 'MOVSP', jmp: 'JMP', jsr: 'JSR', jz: 'JZ', retn: 'RETN', destruct: 'DESTRUCT', not: 'NOT',
    decISp: 'DECISP', incISp: 'INCISP', jnz: 'JNZ', cpDownBp: 'CPDOWNBP', cpTopBp: 'CPTOPBP',
    decIBp: 'DECIBP', incIBp: 'INCIBP', saveBp: 'SAVEBP', restoreBp: 'RESTOREBP', storeState: 'STORE_STATE',
    nop: 'NOP',
  };
}

/// Type bytes that follow an opcode.
abstract final class Ty {
  static const none = 0x00;
  static const stack = 0x01;
  static const int_ = 0x03;
  static const float_ = 0x04;
  static const string_ = 0x05;
  static const object_ = 0x06;

  /// Engine types (effect, event, location, talent) are 0x10 + n.
  static const engine0 = 0x10;
  static const ii = 0x20;
  static const ff = 0x21;
  static const oo = 0x22;
  static const ss = 0x23;
  static const tt = 0x24;
  static const if_ = 0x25;
  static const fi = 0x26;

  /// Engine type pairs are 0x30 + n.
  static const engine0Pair = 0x30;
  static const vv = 0x3A;
  static const vf = 0x3B;
  static const fv = 0x3C;
}

/// Builds NCS code. Jumps point at labels that are placed later.
class NcsWriter {
  final _b = BytesBuilder(copy: false);
  final _labels = <int, int>{};
  final _fixups = <(int at, int from, int label)>[];
  var _nextLabel = 0;

  int get position => _b.length;

  int newLabel() => _nextLabel++;

  void place(int label) => _labels[label] = position;

  void _u8(int v) => _b.addByte(v & 0xFF);
  void _u16(int v) => _b.add([(v >> 8) & 0xFF, v & 0xFF]);
  void _i32(int v) => _b.add([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);

  void op(int code, [int type = Ty.none]) {
    _u8(code);
    _u8(type);
  }

  void opInt(int code, int type, int value) {
    op(code, type);
    _i32(value);
  }

  void copy(int code, int offset, int size) {
    op(code, Ty.stack);
    _i32(offset);
    _u16(size);
  }

  void constInt(int v) => opInt(Op.constant, Ty.int_, v);

  void constFloat(double v) {
    op(Op.constant, Ty.float_);
    final d = ByteData(4)..setFloat32(0, v);
    _b.add(d.buffer.asUint8List());
  }

  void constString(Uint8List text) {
    op(Op.constant, Ty.string_);
    _u16(text.length);
    _b.add(text);
  }

  void constObject(int v) => opInt(Op.constant, Ty.object_, v);

  void movSp(int bytes) {
    if (bytes != 0) opInt(Op.movSp, Ty.none, bytes);
  }

  void jump(int code, int label) {
    final from = position;
    op(code);
    _fixups.add((position, from, label));
    _i32(0);
  }

  void action(int routine, int argCount) {
    op(Op.action);
    _u16(routine);
    _u8(argCount);
  }

  void destruct(int size, int keepOffset, int keepSize) {
    op(Op.destruct, Ty.stack);
    _u16(size);
    _u16(keepOffset);
    _u16(keepSize);
  }

  void storeState(int bpSize, int spSize) {
    op(Op.storeState, 0x10);
    _i32(bpSize);
    _i32(spSize);
  }

  void equalStruct(int code, int size) {
    op(code, Ty.tt);
    _u16(size);
  }

  /// The finished file: header, size marker and code.
  Uint8List finish() {
    final code = _b.toBytes();
    for (final (at, from, label) in _fixups) {
      final target = _labels[label];
      if (target == null) throw StateError('Jump to a label that was never placed');
      ByteData.sublistView(code).setInt32(at, target - from);
    }
    final out = BytesBuilder(copy: false)
      ..add('NCS V1.0'.codeUnits)
      ..addByte(Op.size);
    final total = 13 + code.length;
    out.add([(total >> 24) & 0xFF, (total >> 16) & 0xFF, (total >> 8) & 0xFF, total & 0xFF]);
    out.add(code);
    return out.toBytes();
  }
}

/// One decoded instruction.
class NcsInstruction {
  NcsInstruction(this.address, this.op, this.type, this.args);

  /// Offset from the start of the file.
  final int address;
  final int op;
  final int type;
  final List<Object> args;

  @override
  String toString() {
    final name = Op.names[op] ?? 'OP_${op.toRadixString(16)}';
    final t = type == 0 ? '' : ' ${type.toRadixString(16).padLeft(2, '0')}';
    return '${address.toString().padLeft(5)} $name$t ${args.join(' ')}'.trimRight();
  }
}

/// Reads compiled code into instructions, for tests and for checking
/// scripts from the game.
List<NcsInstruction> disassemble(Uint8List bytes) {
  if (bytes.length < 13 || String.fromCharCodes(bytes.sublist(0, 8)) != 'NCS V1.0') {
    throw const FormatException('Not an NCS file');
  }
  final d = ByteData.sublistView(bytes);
  final out = <NcsInstruction>[];
  var p = 13;
  while (p < bytes.length) {
    final at = p;
    final op = bytes[p];
    final type = bytes[p + 1];
    p += 2;
    final args = <Object>[];
    switch (op) {
      case Op.cpDownSp || Op.cpTopSp || Op.cpDownBp || Op.cpTopBp:
        args
          ..add(d.getInt32(p))
          ..add(d.getUint16(p + 4));
        p += 6;
      case Op.constant:
        switch (type) {
          case Ty.int_ || Ty.object_:
            args.add(d.getInt32(p));
            p += 4;
          case Ty.float_:
            args.add(d.getFloat32(p));
            p += 4;
          case Ty.string_:
            final n = d.getUint16(p);
            args.add('"${String.fromCharCodes(bytes.sublist(p + 2, p + 2 + n))}"');
            p += 2 + n;
          default:
            throw FormatException('Unknown constant type $type at $at');
        }
      case Op.action:
        args
          ..add(d.getUint16(p))
          ..add(bytes[p + 2]);
        p += 3;
      case Op.movSp || Op.jmp || Op.jsr || Op.jz || Op.jnz || Op.decISp || Op.incISp || Op.decIBp || Op.incIBp:
        args.add(d.getInt32(p));
        p += 4;
      case Op.destruct:
        args.addAll([d.getUint16(p), d.getUint16(p + 2), d.getUint16(p + 4)]);
        p += 6;
      case Op.storeState:
        args.addAll([d.getInt32(p), d.getInt32(p + 4)]);
        p += 8;
      case Op.equal || Op.notEqual when type == Ty.tt:
        args.add(d.getUint16(p));
        p += 2;
      default:
        break;
    }
    out.add(NcsInstruction(at, op, type, args));
  }
  return out;
}

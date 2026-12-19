import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/nwscript/compiler.dart';
import 'package:kotor_mod_manager/src/nwscript/ncs.dart';

import 'nwscript_vm.dart';

NwCompiler compiler([Map<String, String> includes = const {}]) =>
    NwCompiler(nwscript: TestVm.testNwscript, include: (n) => includes[n]);

List<String> runScript(String src, {Map<String, String> includes = const {}}) {
  final vm = TestVm(compiler(includes).compile(src, 'test.nss'));
  vm.run();
  return vm.out;
}

void main() {
  test('empty main compiles to the expected bytes', () {
    final ncs = compiler().compile('void main() {}', 't.nss');
    expect(String.fromCharCodes(ncs.sublist(0, 8)), 'NCS V1.0');
    expect(ncs.sublist(8), [0x42, 0, 0, 0, 23, 0x1E, 0, 0, 0, 0, 8, 0x20, 0, 0x20, 0]);
  });

  test('locals, arithmetic, constants and strings', () {
    expect(
        runScript('''
void main() {
  int a = 6, b;
  b = a * 7;
  PrintInteger(b);
  float f = 1.5 * 2;
  PrintFloat(f + PI);
  PrintString(HELLO + " there");
  PrintInteger(17 % 5);
  PrintInteger(-a + (TRUE << 3));
  PrintInteger(!FALSE);
  PrintInteger(Twice());
  PrintInteger(Twice(21));
  PrintObject();
  PrintObject(OBJECT_INVALID);
}'''),
        ['42', '6.14', 'hi there', '2', '2', '1', '10', '42', 'obj0', 'obj1']);
  });

  test('loops with break and continue', () {
    expect(
        runScript('''
void main() {
  int i;
  int total = 0;
  for (i = 0; i < 10; i++) {
    int skip = i % 2;
    if (skip) continue;
    if (i == 8) break;
    total += i;
  }
  PrintInteger(total);
  int n = 3;
  while (n > 0) { string s = "w"; PrintString(s); n--; }
  do { PrintInteger(n); n++; } while (n < 2);
}'''),
        ['12', 'w', 'w', 'w', '0', '1']);
  });

  test('switch with fall-through and default', () {
    expect(
        runScript('''
void Show(int n) {
  switch (n) {
    case 1: PrintString("one");
    case 2: PrintString("two"); break;
    case -3: { int k = 30; PrintInteger(k); break; }
    default: PrintString("other");
  }
}
void main() { Show(1); Show(2); Show(-3); Show(9); }'''),
        ['one', 'two', 'two', '30', 'other']);
  });

  test('functions, recursion and early return', () {
    expect(
        runScript('''
int Fact(int n);
string Pick(int a, string b = "dflt") { if (a > 0) return b; return "none"; }
void main() {
  PrintInteger(Fact(5));
  PrintString(Pick(1));
  PrintString(Pick(0, "x"));
  PrintString(Pick(2, "y"));
}
int Fact(int n) { int r = 1; if (n <= 1) return 1; r = n * Fact(n - 1); return r; }'''),
        ['120', 'dflt', 'none', 'y']);
  });

  test('globals and StartingConditional', () {
    final ncs = compiler().compile('''
int gCount = 2;
string gName;
void Bump() { gCount++; gName = gName + "!"; }
int StartingConditional() {
  Bump(); Bump();
  PrintInteger(gCount);
  PrintString(gName);
  return gCount == 4;
}''', 't.nss');
    final vm = TestVm(ncs);
    final stack = vm.run();
    expect(vm.out, ['4', '!!']);
    expect(stack, [1]);
  });

  test('short-circuit && and ||', () {
    expect(
        runScript('''
int Say(int v) { PrintInteger(v); return v; }
void main() {
  if (Say(0) && Say(1)) PrintString("no");
  if (Say(2) || Say(3)) PrintString("yes");
  PrintInteger(Say(4) && Say(5));
}'''),
        ['0', '2', 'yes', '4', '5', '1']);
  });

  test('structs, vectors and fields', () {
    expect(
        runScript('''
struct Pair { int a; string b; vector v; };
struct Pair Make(int n) { struct Pair p; p.a = n; p.b = "made"; p.v = Vector(1.0, 2.0, 3.0); return p; }
void main() {
  struct Pair p = Make(7);
  PrintInteger(p.a);
  PrintString(Make(1).b);
  PrintFloat(Make(1).v.y);
  p.v.z = 9.0;
  PrintVector(p.v * 2.0);
  vector w = [1.0, 1.0, 1.0] + p.v;
  PrintVector(w);
  struct Pair q = p;
  PrintInteger(q == p);
  q.a++;
  PrintInteger(q != p);
}'''),
        ['7', 'made', '2.00', '2.0,4.0,18.0', '2.0,3.0,10.0', '1', '1']);
  });

  test('DelayCommand saves locals and globals', () {
    expect(
        runScript('''
int g = 5;
void Later(int n, string s) { PrintInteger(n + g); PrintString(s); }
void main() {
  int x = 10;
  string s = "late";
  DelayCommand(1.0, Later(x, s));
  PrintString("now");
}'''),
        ['now', '15', 'late']);
  });

  test('includes, const, ternary and compound operators', () {
    expect(
        runScript('''
#include "k_inc_test"
const int LIMIT = 2 * 3;
void main() {
  int a = Helper(LIMIT);
  a -= 1; a *= 2; a /= 3; a |= 8;
  PrintInteger(a);
  PrintString(a > 5 ? "big" : "small");
  int b = 1;
  PrintInteger(b++ + ++b);
  PrintInteger(--b);
}''', includes: {'k_inc_test': '#include "k_inc_test"\nint Helper(int n) { return n + 1; }'}),
        ['12', 'big', '4', '2']);
  });

  test('errors name the file and line', () {
    expect(() => compiler().compile('void main() {\n int a = "x";\n}', 'bad.nss'),
        throwsA(isA<CompileError>().having((e) => e.toString(), 'text', 'bad.nss line 2: Can\'t set int a to a string')));
    expect(() => compiler().compile('void main() { Nope(); }', 'bad.nss'),
        throwsA(isA<CompileError>().having((e) => e.message, 'message', 'Unknown function Nope')));
    expect(() => compiler().compile('#include "missing"\nvoid main() {}', 'bad.nss'),
        throwsA(isA<CompileError>().having((e) => e.message, 'message', contains('missing.nss'))));
    expect(() => compiler().compile('int x = 1;', 'inc.nss'),
        throwsA(isA<CompileError>().having((e) => e.message, 'message', contains('no main'))));
  });

  test('disassembly reads back what the writer wrote', () {
    final text = disassemble(compiler().compile('void main() { PrintString("a"); }', 't.nss')).join('\n');
    expect(text, contains('CONST 05 "a"'));
    expect(text, contains('ACTION 1 1'));
  });

  test('types spelled in capitals, as in the game nwscript.nss', () {
    final c = NwCompiler(nwscript: '${TestVm.testNwscript}\nINT GetCaps(INT n);\nvoid SetAvailableNPCId(INT nNPC, OBJECT_ID oidNPC);\n', include: (_) => null);
    expect(c.compile('void main() { int x = GetCaps(1); }', 't.nss'), isNotEmpty);
  });
}

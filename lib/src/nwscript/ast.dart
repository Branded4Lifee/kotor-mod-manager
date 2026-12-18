/// The parsed form of a script.
library;

class TypeRef {
  const TypeRef(this.name, {this.isStruct = false});
  final String name;
  final bool isStruct;
  @override
  String toString() => isStruct ? 'struct $name' : name;
}

sealed class Expr {
  Expr(this.line);
  final int line;
}

class IntLit extends Expr {
  IntLit(super.line, this.value);
  final int value;
}

class FloatLit extends Expr {
  FloatLit(super.line, this.value);
  final double value;
}

class StringLit extends Expr {
  StringLit(super.line, this.value);
  final String value;
}

class VectorLit extends Expr {
  VectorLit(super.line, this.parts);
  final List<Expr> parts;
}

/// OBJECT_SELF (0) or OBJECT_INVALID (1).
class ObjectLit extends Expr {
  ObjectLit(super.line, this.value);
  final int value;
}

class Name extends Expr {
  Name(super.line, this.name);
  final String name;
}

class Call extends Expr {
  Call(super.line, this.name, this.args);
  final String name;
  final List<Expr> args;
}

class Field extends Expr {
  Field(super.line, this.target, this.name);
  final Expr target;
  final String name;
}

class Unary extends Expr {
  Unary(super.line, this.op, this.operand);
  final String op;
  final Expr operand;
}

/// `x++` and `x--`.
class Postfix extends Expr {
  Postfix(super.line, this.op, this.operand);
  final String op;
  final Expr operand;
}

class Binary extends Expr {
  Binary(super.line, this.op, this.left, this.right);
  final String op;
  final Expr left;
  final Expr right;
}

class Assign extends Expr {
  Assign(super.line, this.op, this.target, this.value);

  /// `=` or a compound operator such as `+=`.
  final String op;
  final Expr target;
  final Expr value;
}

class Ternary extends Expr {
  Ternary(super.line, this.cond, this.then, this.otherwise);
  final Expr cond;
  final Expr then;
  final Expr otherwise;
}

sealed class Stmt {
  Stmt(this.line);
  final int line;
}

class Block extends Stmt {
  Block(super.line, this.body);
  final List<Stmt> body;
}

class Declarator {
  Declarator(this.name, this.init, this.line);
  final String name;
  final Expr? init;
  final int line;
}

class VarDecl extends Stmt {
  VarDecl(super.line, this.type, this.vars, {this.isConst = false});
  final TypeRef type;
  final List<Declarator> vars;
  final bool isConst;
}

class If extends Stmt {
  If(super.line, this.cond, this.then, this.otherwise);
  final Expr cond;
  final Stmt then;
  final Stmt? otherwise;
}

class While extends Stmt {
  While(super.line, this.cond, this.body);
  final Expr cond;
  final Stmt body;
}

class DoWhile extends Stmt {
  DoWhile(super.line, this.body, this.cond);
  final Stmt body;
  final Expr cond;
}

class For extends Stmt {
  For(super.line, this.init, this.cond, this.step, this.body);
  final Expr? init;
  final Expr? cond;
  final Expr? step;
  final Stmt body;
}

class Switch extends Stmt {
  Switch(super.line, this.value, this.body);
  final Expr value;
  final List<Stmt> body;
}

class Case extends Stmt {
  Case(super.line, this.value);
  final Expr value;
}

class Default extends Stmt {
  Default(super.line);
}

class Break extends Stmt {
  Break(super.line);
}

class Continue extends Stmt {
  Continue(super.line);
}

class Return extends Stmt {
  Return(super.line, this.value);
  final Expr? value;
}

class ExprStmt extends Stmt {
  ExprStmt(super.line, this.expr);
  final Expr expr;
}

class Empty extends Stmt {
  Empty(super.line);
}

class Param {
  Param(this.type, this.name, this.defaultValue);
  final TypeRef type;
  final String name;
  final Expr? defaultValue;
}

sealed class TopLevel {
  TopLevel(this.file, this.line);
  final String file;
  final int line;
}

class FuncDecl extends TopLevel {
  FuncDecl(super.file, super.line, this.returnType, this.name, this.params, this.body);
  final TypeRef returnType;
  final String name;
  final List<Param> params;

  /// Null for a prototype.
  final Block? body;
}

class GlobalDecl extends TopLevel {
  GlobalDecl(super.file, super.line, this.decl);
  final VarDecl decl;
}

class StructDef extends TopLevel {
  StructDef(super.file, super.line, this.name, this.fields);
  final String name;
  final List<(TypeRef, String)> fields;
}

class IncludeDirective extends TopLevel {
  IncludeDirective(super.file, super.line, this.name);
  final String name;
}

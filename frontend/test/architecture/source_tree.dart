// What the architecture tests know of a tree of Dart files: which files each
// one imports and exports, which classes it declares, which values it offers
// and which names and numbers its code holds. Dart's own parser reads them;
// nothing is resolved, so a class is known by its name.
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// One Dart file. A target of [imports] or [exports] in the same package is
/// its path under lib/ (`ui/login_page.dart`); any other is its URI
/// (`package:flutter/widgets.dart`, `dart:io`). Every URI of a conditional
/// import counts, and `part` and `part of` count as imports.
class SourceFile {
  SourceFile(this.path);

  final String path;
  final Set<String> imports = {};
  final Set<String> exports = {};
  final List<SourceClass> classes = [];
  final List<SourceValue> values = [];

  /// The names in its code, declared or used, one entry for each place, in the
  /// order of the code. Directives, comments and the text of strings hold none.
  ///
  /// A name after a dot comes with the name right before it, or with the bare
  /// dot where that is no name: `Theme.of(context)?.platform` gives `Theme`,
  /// `Theme.of`, `context` and `.platform`. An operator that a type declares
  /// comes with the type: `Money.operator ==`. A word that Dart itself uses,
  /// such as `show`, is a name only after a dot.
  final List<String> names = [];

  /// In the order of the code.
  final List<SourceNumber> numbers = [];

  Set<String> get targets => {...imports, ...exports};
}

/// A class or mixin. [supertypes] are the names it takes code from (`extends`,
/// `with`, a mixin's `on`); [interfaces] are those it only `implements`.
typedef SourceClass = ({
  String name,
  List<String> supertypes,
  List<String> interfaces,
});

/// A variable or getter with a public name that is read without making an
/// object: at the top level (`gap`), static in a public type (`Gaps.small`) or
/// of an enum's entries (`Gap.size`). [types] are the types it is declared with
/// and those of the number literals in it, looking into collections and
/// records.
typedef SourceValue = ({String name, Set<String> types});

/// A number literal that a call is handed, as written: the `8` in `Coin(8)`,
/// `Coin(-8 * rate)`, `Coin(rate ?? 8)` and `Coin(big ? 8 : rate)`. One handed
/// to a call inside the argument (`Coin(mint(8))`) is that call's, and one that
/// is only compared with or looked up by (`Coin(n > 8 ? a : b)`,
/// `Coin(sizes[8])`) is none.
///
/// [call] is what is called, a constructor or a function, written as in
/// [SourceFile.names]: `Coin`, `Coin.of`, `money.Coin`, and `.of` for the
/// shorthand. It is empty where that has no name, as in `super(8)`. [argument]
/// is the name of a named argument.
typedef SourceNumber = ({String literal, String call, String? argument});

/// The files of one package's lib/, by path, generated `.g.dart` files left
/// out.
class SourceTree {
  /// [sources] holds each file's text by its path under lib/.
  SourceTree(Map<String, String> sources, {required String package})
    : files = {
        for (final MapEntry(key: path, value: text) in sources.entries)
          if (!path.endsWith('.g.dart')) path: _read(path, text, package),
      };

  final Map<String, SourceFile> files;

  late final Map<String, List<SourceClass>> _classesByName = () {
    final byName = <String, List<SourceClass>>{};
    for (final type in files.values.expand((file) => file.classes)) {
      byName.putIfAbsent(type.name, () => []).add(type);
    }
    return byName;
  }();

  /// The names [type] takes code from, directly or through other classes of
  /// this tree. What lies behind the class named [upTo] is left out.
  Set<String> ancestorsOf(SourceClass type, {String? upTo}) {
    final found = <String>{};
    void visit(SourceClass type) {
      for (final name in type.supertypes) {
        if (found.add(name) && name != upTo) {
          _classesByName[name]?.forEach(visit);
        }
      }
    }

    visit(type);
    return found;
  }

  /// The names of the classes that take code from the class named [name],
  /// directly or through other classes of this tree.
  Set<String> subclassesOf(String name) => {
    for (final type in files.values.expand((file) => file.classes))
      if (ancestorsOf(type).contains(name)) type.name,
  };
}

SourceFile _read(String path, String text, String package) {
  final file = SourceFile(path);
  final unit = parseString(content: text, throwIfDiagnostics: false).unit;
  for (final directive in unit.directives) {
    final targets = directive is ExportDirective ? file.exports : file.imports;
    for (final uri in _urisOf(directive)) {
      if (!uri.endsWith('.g.dart')) targets.add(_target(path, uri, package));
    }
  }
  file.classes.addAll(unit.declarations.map(_classOf).nonNulls);
  file.values.addAll(unit.declarations.expand(_valuesOf));
  final code = _CodeReader();
  unit.accept(code);
  file.names.addAll(_namesIn(unit, code.operators));
  file.numbers.addAll(code.numbers);
  return file;
}

/// [operators] holds the names of the declared operators by their `operator`.
Iterable<String> _namesIn(
  CompilationUnit unit,
  Map<Token, String> operators,
) sync* {
  Token? token = unit.directives.lastOrNull?.endToken.next ?? unit.beginToken;
  while (token != null && !token.isEof) {
    final name = operators[token] ?? _nameAt(token);
    if (name != null) yield name;
    token = token.next;
  }
}

/// The entry of [SourceFile.names] for [token], null when it is no name.
String? _nameAt(Token token) {
  if (!_isName(token)) return null;
  final dot = token.previous!;
  if (!_dots.contains(dot.type)) return token.lexeme;
  // What a cascade reads belongs to the object before the first `..`, which is
  // not always the name right before this one.
  final owner = _cascades.contains(dot.type) ? null : dot.previous;
  final hasNamedOwner = owner != null && _isName(owner);
  return '${hasNamedOwner ? owner.lexeme : ''}.${token.lexeme}';
}

bool _isName(Token token) =>
    token.type == TokenType.IDENTIFIER ||
    token.isKeywordOrIdentifier && _dots.contains(token.previous?.type);

const _cascades = {TokenType.PERIOD_PERIOD, TokenType.QUESTION_PERIOD_PERIOD};
const _dots = {TokenType.PERIOD, TokenType.QUESTION_PERIOD, ..._cascades};

/// Finds what single tokens do not tell.
class _CodeReader extends RecursiveAstVisitor<void> {
  final Map<Token, String> operators = {};
  final List<SourceNumber> numbers = [];

  /// The `<` of each list of type arguments by its `>`.
  final Map<Token, Token> _typeArguments = {};

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.operatorKeyword case final keyword?) {
      final type = switch (node.parent?.parent) {
        ClassDeclaration(:final namePart) => namePart.typeName,
        EnumDeclaration(:final namePart) => namePart.typeName,
        MixinDeclaration(:final name) => name,
        ExtensionDeclaration(:final name) => name,
        ExtensionTypeDeclaration(:final primaryConstructor) =>
          primaryConstructor.typeName,
        _ => null,
      };
      operators[keyword] = '${type?.lexeme ?? ''}.operator ${node.name.lexeme}';
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitTypeArgumentList(TypeArgumentList node) {
    _typeArguments[node.rightBracket] = node.leftBracket;
    super.visitTypeArgumentList(node);
  }

  @override
  void visitIntegerLiteral(IntegerLiteral node) => _addNumber(node);

  @override
  void visitDoubleLiteral(DoubleLiteral node) => _addNumber(node);

  void _addNumber(Literal number) {
    String? argument;
    AstNode node = number;
    while (true) {
      final parent = node.parent;
      switch (parent) {
        case ArgumentList():
          numbers.add((
            literal: number.beginToken.lexeme,
            call: _callOf(parent),
            argument: argument,
          ));
          return;
        case NamedExpression():
          argument = parent.name.label.name;
        case BinaryExpression(operator: Token(:final type))
            when !type.isRelationalOperator && !type.isEqualityOperator:
        case ConditionalExpression() when node != parent.condition:
        case SwitchExpressionCase() when node == parent.expression:
        case SwitchExpression() when node != parent.expression:
        case ParenthesizedExpression() || PrefixExpression():
          break;
        default:
          return;
      }
      node = parent!;
    }
  }

  String _callOf(ArgumentList arguments) {
    final last = arguments.leftParenthesis.previous!;
    return _nameAt(_typeArguments[last]?.previous ?? last) ?? '';
  }
}

Iterable<String> _urisOf(Directive directive) => [
  if (directive is UriBasedDirective) directive.uri,
  if (directive is NamespaceDirective)
    for (final condition in directive.configurations) condition.uri,
  if (directive is PartOfDirective) ?directive.uri,
].map((uri) => uri.stringValue).nonNulls;

String _target(String path, String uri, String package) {
  final own = 'package:$package/';
  if (uri.startsWith(own)) return uri.substring(own.length);
  if (uri.contains(':')) return uri;
  return Uri.parse('/$path').resolve(uri).path.substring(1);
}

SourceClass? _classOf(CompilationUnitMember declaration) =>
    switch (declaration) {
      ClassDeclaration() => (
        name: declaration.namePart.typeName.lexeme,
        supertypes: _names([
          ?declaration.extendsClause?.superclass,
          ...?declaration.withClause?.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      ClassTypeAlias() => (
        name: declaration.name.lexeme,
        supertypes: _names([
          declaration.superclass,
          ...declaration.withClause.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      MixinDeclaration() => (
        name: declaration.name.lexeme,
        supertypes: _names(declaration.onClause?.superclassConstraints),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      _ => null,
    };

List<String> _names(Iterable<NamedType>? types) => [
  for (final type in types ?? const <NamedType>[]) type.name.lexeme,
];

Iterable<SourceValue> _valuesOf(CompilationUnitMember declaration) {
  final values = switch (declaration) {
    TopLevelVariableDeclaration() => _variables(declaration.variables),
    FunctionDeclaration(isGetter: true) => [
      (name: declaration.name.lexeme, types: _typesIn(declaration.returnType)),
    ],
    ClassDeclaration(:final namePart, body: BlockClassBody(:final members)) =>
      _valuesOfType(namePart.typeName, members),
    MixinDeclaration(:final name, :final body) => _valuesOfType(
      name,
      body.members,
    ),
    EnumDeclaration(:final namePart, :final body) => _valuesOfType(
      namePart.typeName,
      body.members,
      ofEntries: true,
    ),
    ExtensionDeclaration(name: final name?, :final body) => _valuesOfType(
      name,
      body.members,
    ),
    ExtensionTypeDeclaration(
      :final primaryConstructor,
      body: BlockClassBody(:final members),
    ) =>
      _valuesOfType(primaryConstructor.typeName, members),
    _ => const <SourceValue>[],
  };
  return values.where((value) => !value.name.startsWith('_'));
}

Iterable<SourceValue> _valuesOfType(
  Token type,
  Iterable<ClassMember> members, {
  bool ofEntries = false,
}) => [
  for (final member in members)
    for (final value in switch (member) {
      FieldDeclaration() when member.isStatic || ofEntries => _variables(
        member.fields,
      ),
      MethodDeclaration(isGetter: true) when member.isStatic || ofEntries => [
        (name: member.name.lexeme, types: _typesIn(member.returnType)),
      ],
      _ => const <SourceValue>[],
    })
      if (!value.name.startsWith('_'))
        (name: '${type.lexeme}.${value.name}', types: value.types),
];

Iterable<SourceValue> _variables(VariableDeclarationList list) => [
  for (final variable in list.variables)
    (
      name: variable.name.lexeme,
      types: {..._typesIn(list.type), ..._typesIn(variable.initializer)},
    ),
];

Set<String> _typesIn(AstNode? node) => switch (node) {
  NamedType() => {
    node.name.lexeme,
    if (const {'Iterable', 'List', 'Set', 'Map'}.contains(node.name.lexeme))
      ..._typesInAll(node.typeArguments?.arguments),
  },
  RecordTypeAnnotation() => {
    ..._typesInAll(node.positionalFields.map((field) => field.type)),
    ..._typesInAll(node.namedFields?.fields.map((field) => field.type)),
  },
  IntegerLiteral() => {'int'},
  DoubleLiteral() => {'double'},
  PrefixExpression() => _typesIn(node.operand),
  ParenthesizedExpression() => _typesIn(node.expression),
  BinaryExpression() => _typesIn(node.leftOperand),
  NamedExpression() => _typesIn(node.expression),
  TypedLiteral() => {
    ..._typesInAll(node.typeArguments?.arguments),
    ..._typesInAll(switch (node) {
      ListLiteral(:final elements) => elements,
      SetOrMapLiteral(:final elements) => elements,
    }),
  },
  MapLiteralEntry() => {..._typesIn(node.key), ..._typesIn(node.value)},
  RecordLiteral() => _typesInAll(node.fields),
  _ => const {},
};

Set<String> _typesInAll(Iterable<AstNode>? nodes) => {
  for (final node in nodes ?? const <AstNode>[]) ..._typesIn(node),
};

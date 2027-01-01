// What the architecture tests know of a tree of Dart files: how long each one
// is, which files it imports and exports, which types and methods it declares,
// which values and providers it offers and which names and numbers its code
// holds. Dart's own parser reads them; nothing is resolved, so a type is known
// by its name and, through [SourceTree.fileDeclaring], by the file that
// declares it.
import 'dart:convert';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// One Dart file. A target of [imports] or [exports] in the same package is
/// its path under lib/ (`ui/search_page.dart`); any other is its URI
/// (`package:flutter/widgets.dart`, `dart:io`). Every URI of a conditional
/// import counts, and `part` and `part of` count as imports.
class SourceFile {
  SourceFile(this.path, {required this.lines});

  final String path;

  /// How many lines of text it has. The end of the last line starts no other.
  final int lines;
  final Set<String> imports = {};
  final Set<String> exports = {};
  final List<SourceClass> classes = [];
  final List<SourceType> types = [];
  final List<SourceValue> values = [];
  final List<SourceProvider> providers = [];
  final List<_Link> _links = [];

  /// The files it names in a `part` directive, generated ones too.
  final List<String> _parts = [];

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

  /// In the order of the code.
  final List<SourceMethod> methods = [];

  Set<String> get targets => {...imports, ...exports};

  /// The folder of its feature, `features/album/` for every file below it: the
  /// first two parts of its path.
  String get feature => '${path.split('/').take(2).join('/')}/';
}

/// One import or export of [target]. Of the names there it shows those that its
/// [combinators] (`show`, `hide`) let through, an import with a [prefix] only
/// behind that prefix.
typedef _Link = ({
  String target,
  bool isExport,
  String? prefix,
  List<Combinator> combinators,
});

/// The name of a type as written: `db.Coin` has the [prefix] `db`, `Coin` has
/// none.
typedef SourceName = ({String? prefix, String name});

/// A class, mixin or enum. [supertypes] are the names it takes code from
/// (`extends`, `with`, a mixin's `on`); [interfaces] are those it only
/// `implements`. No object can be made of an [isAbstract] one: an abstract or
/// sealed class, or a mixin.
typedef SourceClass = ({
  String name,
  bool isAbstract,
  List<SourceName> supertypes,
  List<SourceName> interfaces,
});

/// A variable or getter with a public name that is read without making an
/// object: at the top level (`gap`), static in a public type (`Gaps.small`) or
/// of an enum's entries (`Gap.size`). [types] are the types it is declared with
/// and those of the number literals in it, looking into collections and
/// records.
typedef SourceValue = ({String name, Set<String> types});

/// A class, mixin, enum, extension type or typedef. [holds] are the names in
/// the types its own instance fields are declared with, in those it takes code
/// from (`extends`, `with`, a mixin's `on`), in an extension type's
/// representation or in what a typedef stands for. Every name counts, however
/// deep: in the type arguments of any type, in records and in functions.
/// [inFields] are those of its own instance fields alone. With
/// [hasUntypedField], one of these has no written type, so neither tells what
/// that one is.
///
/// [fields] are the names of its own instance fields, and [listed] the names
/// and words of Dart in its getter `fields`, but for those after a dot
/// (`length` in `items.length`): `this.items` counts as `items`, and
/// `super.fields` as `super`. [listed] is null for a type without such a
/// getter.
typedef SourceType = ({
  String name,
  Set<SourceName> holds,
  Set<SourceName> inFields,
  bool hasUntypedField,
  Set<String> fields,
  Set<String>? listed,
});

/// A top-level variable that is one of Riverpod's `Provider` or
/// `NotifierProvider`; [type] says which. Their `family` and `autoDispose`
/// forms count as the same type. The type arguments are read from the
/// variable's declared type (`ProviderFamily<int, String>`) or else from the
/// call that makes it (`Provider.autoDispose.family<int, String>(...)`).
typedef SourceProvider = ({String type, List<SourceTypeArgument> arguments});

/// A type argument as written: `List<Coin>` has the [name] `List` and the
/// [names] `List` and `Coin`. A record or function type has no [name].
typedef SourceTypeArgument = ({SourceName? name, Set<SourceName> names});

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

/// A method, getter, setter or operator that the type [type] declares, with a
/// body or without. [names] are those of [SourceFile.names] from its own on.
typedef SourceMethod = ({String type, String name, List<String> names});

/// The files of one package's lib/, by path, generated `.g.dart` files left
/// out.
class SourceTree {
  /// [sources] holds each file's text by its path under lib/.
  SourceTree(Map<String, String> sources, {required String package})
    : files = {
        for (final MapEntry(key: path, value: text) in sources.entries)
          if (!_isGenerated(path)) path: _read(path, text, package),
      },
      _generatedTypes = {
        for (final MapEntry(key: path, value: text) in sources.entries)
          if (_isGenerated(path))
            path: {for (final type in _typesOf(_parse(text))) type.name},
      };

  final Map<String, SourceFile> files;

  /// The names of the types that each generated file declares, by its path.
  final Map<String, Set<String>> _generatedTypes;

  /// The path of the library that has a part, by the path of the part.
  late final Map<String, String> _libraryOf = {
    for (final file in files.values)
      for (final part in file._parts) part: file.path,
  };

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
      for (final base in type.supertypes) {
        if (found.add(base.name) && base.name != upTo) {
          _classesByName[base.name]?.forEach(visit);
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

  /// The file that declares what [type] means in the file [seenFrom]: that
  /// file, or one it imports, or one that such a file exports, and so on. A
  /// name with a prefix means only what the imports with that prefix show. A
  /// library and its parts see and show the same types. For a type of a
  /// generated part, which is not in [files], it is the library. Null when no
  /// file declares it, as for a type of a package.
  String? fileDeclaring(SourceName type, {required String seenFrom}) {
    final (:prefix, :name) = type;
    final start = files[_libraryOf[seenFrom] ?? seenFrom];
    if (start == null) return null;
    final searched = <String>{};
    String? searchBehind(Iterable<_Link> links) => links
        .where((link) => _shows(link, name))
        .map((link) {
          final file = files[link.target];
          if (file == null || !searched.add(file.path)) return null;
          return _declaringIn(file, name) ??
              searchBehind(file._links.where((link) => link.isExport));
        })
        .nonNulls
        .firstOrNull;

    return (prefix == null ? _declaringIn(start, name) : null) ??
        searchBehind(start._links.where((link) => link.prefix == prefix));
  }

  /// The path of [library] or of its part that declares the type [name].
  String? _declaringIn(SourceFile library, String name) {
    for (final path in [library.path, ...library._parts]) {
      final types = files[path]?.types ?? const [];
      if (types.any((type) => type.name == name)) return path;
      if (_generatedTypes[path]?.contains(name) ?? false) return library.path;
    }
    return null;
  }
}

bool _isGenerated(String path) => path.endsWith('.g.dart');

bool _shows(_Link link, String name) => link.combinators.every(
  (combinator) => switch (combinator) {
    ShowCombinator(:final shownNames) => shownNames.any(
      (shown) => shown.name == name,
    ),
    HideCombinator(:final hiddenNames) => hiddenNames.every(
      (hidden) => hidden.name != name,
    ),
  },
);

SourceFile _read(String path, String text, String package) {
  final file = SourceFile(
    path,
    lines: const LineSplitter().convert(text).length,
  );
  final unit = _parse(text);
  for (final directive in unit.directives) {
    final isExport = directive is ExportDirective;
    for (final uri in _urisOf(directive)) {
      final target = _target(path, uri, package);
      if (directive is PartDirective) file._parts.add(target);
      if (_isGenerated(uri)) continue;
      (isExport ? file.exports : file.imports).add(target);
      if (directive is NamespaceDirective) {
        file._links.add((
          target: target,
          isExport: isExport,
          prefix: directive is ImportDirective ? directive.prefix?.name : null,
          combinators: directive.combinators,
        ));
      }
    }
  }
  file.classes.addAll(unit.declarations.map(_classOf).nonNulls);
  file.types.addAll(_typesOf(unit));
  file.values.addAll(unit.declarations.expand(_valuesOf));
  file.providers.addAll(unit.declarations.expand(_providersOf));
  final code = _CodeReader();
  unit.accept(code);
  final start = unit.directives.lastOrNull?.endToken.next ?? unit.beginToken;
  file.names.addAll(_namesIn(start, unit.endToken, code.operators));
  file.numbers.addAll(code.numbers);
  for (final (type, method) in code.methods) {
    final own = method.operatorKeyword ?? method.name;
    file.methods.add((
      type: type,
      name: method.name.lexeme,
      names: [..._namesIn(own, method.endToken, code.operators)],
    ));
  }
  return file;
}

/// The entries of [SourceFile.names] from [first] to [last]. [operators] holds
/// the names of the declared operators by their `operator`.
Iterable<String> _namesIn(
  Token first,
  Token last,
  Map<Token, String> operators,
) sync* {
  for (Token? token = first; token != null && !token.isEof;) {
    final name = operators[token] ?? _nameAt(token);
    if (name != null) yield name;
    token = token == last ? null : token.next;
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

  /// Each with the name of its type, empty for an extension without one.
  final List<(String, MethodDeclaration)> methods = [];

  /// The `<` of each list of type arguments by its `>`.
  final Map<Token, Token> _typeArguments = {};

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final type = switch (node.parent?.parent) {
      ClassDeclaration(:final namePart) => namePart.typeName,
      EnumDeclaration(:final namePart) => namePart.typeName,
      MixinDeclaration(:final name) => name,
      ExtensionDeclaration(:final name) => name,
      ExtensionTypeDeclaration(:final primaryConstructor) =>
        primaryConstructor.typeName,
      _ => null,
    };
    final typeName = type?.lexeme ?? '';
    methods.add((typeName, node));
    if (node.operatorKeyword case final keyword?) {
      operators[keyword] = '$typeName.operator ${node.name.lexeme}';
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
            when !_compares(type):
        case SwitchExpression() when node != parent.expression:
        case SwitchExpressionCase() || ConditionalExpression():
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

bool _compares(TokenType operator) =>
    operator.isRelationalOperator || operator.isEqualityOperator;

CompilationUnit _parse(String text) =>
    parseString(content: text, throwIfDiagnostics: false).unit;

Iterable<SourceType> _typesOf(CompilationUnit unit) =>
    unit.declarations.map(_typeOf).nonNulls;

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
        isAbstract:
            declaration.abstractKeyword != null ||
            declaration.sealedKeyword != null,
        supertypes: _names([
          ?declaration.extendsClause?.superclass,
          ...?declaration.withClause?.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      ClassTypeAlias() => (
        name: declaration.name.lexeme,
        isAbstract:
            declaration.abstractKeyword != null ||
            declaration.sealedKeyword != null,
        supertypes: _names([
          declaration.superclass,
          ...declaration.withClause.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      MixinDeclaration() => (
        name: declaration.name.lexeme,
        isAbstract: true,
        supertypes: _names(declaration.onClause?.superclassConstraints),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      EnumDeclaration() => (
        name: declaration.namePart.typeName.lexeme,
        isAbstract: false,
        supertypes: _names(declaration.withClause?.mixinTypes),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      _ => null,
    };

List<SourceName> _names(Iterable<NamedType>? types) => [
  ...?types?.map(_nameOf),
];

SourceName _nameOf(NamedType type) =>
    (prefix: type.importPrefix?.name.lexeme, name: type.name.lexeme);

SourceType? _typeOf(CompilationUnitMember declaration) => switch (declaration) {
  ClassDeclaration(
    :final namePart,
    :final extendsClause,
    :final withClause,
    :final body,
  ) =>
    _type(namePart.typeName, [?extendsClause, ?withClause], body: body),
  ClassTypeAlias(:final name, :final superclass, :final withClause) => _type(
    name,
    [superclass, withClause],
  ),
  MixinDeclaration(:final name, :final onClause, :final body) => _type(name, [
    ?onClause,
  ], body: body),
  EnumDeclaration(:final namePart, :final withClause, :final body) => _type(
    namePart.typeName,
    [?withClause],
    body: body,
  ),
  ExtensionTypeDeclaration(:final primaryConstructor) => _type(
    primaryConstructor.typeName,
    [primaryConstructor.formalParameters],
  ),
  GenericTypeAlias(:final name, :final type) => _type(name, [type]),
  FunctionTypeAlias(:final name, :final returnType, :final parameters) => _type(
    name,
    [?returnType, parameters],
  ),
  _ => null,
};

/// The type [name], which holds what is written in [nodes] and in the instance
/// fields of [body], the body of a class, mixin or enum.
SourceType _type(Token name, List<AstNode> nodes, {AstNode? body}) {
  final fields = [
    for (final member in body?.childEntities ?? const <SyntacticEntity>[])
      if (member is FieldDeclaration && !member.isStatic) member.fields,
  ];
  return (
    name: name.lexeme,
    holds: _typeNamesIn([...nodes, for (final field in fields) ?field.type]),
    inFields: _typeNamesIn([for (final field in fields) ?field.type]),
    hasUntypedField: fields.any((field) => field.type == null),
    fields: {
      for (final field in fields)
        for (final variable in field.variables) variable.name.lexeme,
    },
    listed: switch (body?.childEntities
        .whereType<MethodDeclaration>()
        .where((member) => member.isGetter && member.name.lexeme == 'fields')
        .firstOrNull) {
      final getter? => _ownNamesIn(getter.body),
      null => null,
    },
  );
}

/// The names and words of Dart in [code] that follow no dot or that of `this.`.
Set<String> _ownNamesIn(AstNode code) {
  final names = <String>{};
  final end = code.endToken.next;
  for (Token? token = code.beginToken; token != end; token = token.next) {
    // Some words of Dart, such as `source`, can name a field.
    if (!token!.isKeywordOrIdentifier) continue;
    final Token(:type, :previous) = token.previous!;
    if (!_dots.contains(type) || previous!.keyword == Keyword.THIS) {
      names.add(token.lexeme);
    }
  }
  return names;
}

/// The name of every type written in [nodes], at any depth.
Set<SourceName> _typeNamesIn(Iterable<AstNode> nodes) {
  final visitor = _TypeNames();
  for (final node in nodes) {
    node.accept(visitor);
  }
  return visitor.names;
}

class _TypeNames extends RecursiveAstVisitor<void> {
  final Set<SourceName> names = {};

  @override
  void visitNamedType(NamedType node) {
    names.add(_nameOf(node));
    super.visitNamedType(node);
  }
}

/// The names Riverpod has for the providers of [SourceProvider].
const _providerTypes = {
  'Provider': 'Provider',
  'ProviderFamily': 'Provider',
  'NotifierProvider': 'NotifierProvider',
  'NotifierProviderFamily': 'NotifierProvider',
};

Iterable<SourceProvider> _providersOf(CompilationUnitMember declaration) => [
  if (declaration is TopLevelVariableDeclaration)
    for (final variable in declaration.variables.variables)
      ?_providerOfType(declaration.variables.type) ??
          _providerMadeBy(variable.initializer),
];

SourceProvider? _providerOfType(TypeAnnotation? type) =>
    type is NamedType ? _provider(type.name.lexeme, type.typeArguments) : null;

SourceProvider? _providerMadeBy(Expression? call) {
  if (call is! MethodInvocation) return null;
  final made = [..._identifiersOf(call.target), call.methodName.name].lastWhere(
    (name) => name != 'family' && name != 'autoDispose',
    orElse: () => '',
  );
  return _provider(made, call.typeArguments);
}

SourceProvider? _provider(String name, TypeArgumentList? arguments) =>
    switch (_providerTypes[name]) {
      final type? => (
        type: type,
        arguments: [
          for (final argument in arguments?.arguments ?? <TypeAnnotation>[])
            (
              name: argument is NamedType ? _nameOf(argument) : null,
              names: _typeNamesIn([argument]),
            ),
        ],
      ),
      null => null,
    };

/// `[m, Provider, family]` for `m.Provider.family`.
List<String> _identifiersOf(Expression? expression) => switch (expression) {
  SimpleIdentifier(:final name) => [name],
  PrefixedIdentifier(:final prefix, :final identifier) => [
    prefix.name,
    identifier.name,
  ],
  PropertyAccess(:final target, :final propertyName) => [
    ..._identifiersOf(target),
    propertyName.name,
  ],
  _ => const [],
};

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
  BinaryExpression(operator: Token(:final type)) when !_compares(type) => {
    ..._typesIn(node.leftOperand),
    ..._typesIn(node.rightOperand),
  },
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

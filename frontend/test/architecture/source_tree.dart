// What the architecture tests know of a tree of Dart files: how long each one
// is, which files it imports and exports, which types it declares and which
// values and providers it offers. Dart's own parser reads them; nothing is
// resolved, so a type is known by its name and, through
// [SourceTree.fileDeclaring], by the file that declares it.
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';

/// One Dart file. A target of [imports] or [exports] in the same package is
/// its path under lib/ (`ui/login_page.dart`); any other is its URI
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

  Set<String> get targets => {...imports, ...exports};

  /// The folder of its feature, `features/album/` for every file below it: the
  /// first two parts of its path.
  String get feature => '${path.split('/').take(2).join('/')}/';
}

/// A class or mixin. [supertypes] are the names it takes code from (`extends`,
/// `with`, a mixin's `on`); [interfaces] are those it only `implements`. No
/// object can be made of an [isAbstract] one: an abstract or sealed class, or a
/// mixin.
typedef SourceClass = ({
  String name,
  bool isAbstract,
  List<String> supertypes,
  List<String> interfaces,
});

/// A variable or getter with a public name that is read without making an
/// object: at the top level (`gap`), static in a public type (`Gaps.small`) or
/// of an enum's entries (`Gap.size`). [types] are the types it is declared with
/// and those of the number literals in it, looking into collections and
/// records.
typedef SourceValue = ({String name, Set<String> types});

/// A class, mixin, enum, extension type or typedef. [holds] are the names in
/// the types its own instance fields are declared with, in an extension type's
/// representation or in what a typedef stands for. Every name counts, however
/// deep: in the type arguments of any type, in records and in functions.
typedef SourceType = ({String name, Set<String> holds});

/// A top-level variable that is one of Riverpod's `Provider` or
/// `NotifierProvider`; [type] says which. Their `family` and `autoDispose`
/// forms count as the same type. The type arguments are read from the
/// variable's declared type (`ProviderFamily<int, String>`) or else from the
/// call that makes it (`Provider.autoDispose.family<int, String>(...)`).
typedef SourceProvider = ({String type, List<SourceTypeArgument> arguments});

/// A type argument as written: `List<Coin>` has the [name] `List` and the
/// [names] `List` and `Coin`. A record or function type has no [name].
typedef SourceTypeArgument = ({String? name, Set<String> names});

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

  /// The file that declares the type [name] means in the file [seenFrom]: that
  /// file, or one it imports, or one that such a file exports, and so on. Null
  /// when none does, as for a type of a package.
  String? fileDeclaring(String name, {required String seenFrom}) =>
      throw UnimplementedError();
}

SourceFile _read(String path, String text, String package) {
  final file = SourceFile(path, lines: 0);
  final unit = parseString(content: text, throwIfDiagnostics: false).unit;
  for (final directive in unit.directives) {
    final targets = directive is ExportDirective ? file.exports : file.imports;
    for (final uri in _urisOf(directive)) {
      if (!uri.endsWith('.g.dart')) targets.add(_target(path, uri, package));
    }
  }
  file.classes.addAll(unit.declarations.map(_classOf).nonNulls);
  file.values.addAll(unit.declarations.expand(_valuesOf));
  return file;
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
        isAbstract: false,
        supertypes: _names([
          ?declaration.extendsClause?.superclass,
          ...?declaration.withClause?.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      ClassTypeAlias() => (
        name: declaration.name.lexeme,
        isAbstract: false,
        supertypes: _names([
          declaration.superclass,
          ...declaration.withClause.mixinTypes,
        ]),
        interfaces: _names(declaration.implementsClause?.interfaces),
      ),
      MixinDeclaration() => (
        name: declaration.name.lexeme,
        isAbstract: false,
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

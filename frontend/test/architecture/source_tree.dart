// What the architecture tests know of a tree of Dart files: which files each
// one imports and exports, and which classes it declares. Dart's own parser
// reads them; nothing is resolved, so a class is known by its name.
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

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

  Set<String> get targets => {...imports, ...exports};
}

/// A class or mixin. [supertypes] are the names it takes code from (`extends`,
/// `with`, a mixin's `on`); [interfaces] are those it only `implements`.
typedef SourceClass = ({
  String name,
  List<String> supertypes,
  List<String> interfaces,
});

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

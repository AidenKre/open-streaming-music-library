// The kinds of rule a layering table is made of. Nothing here names a folder
// or a class of the app: layering_rules.dart does.
import 'source_tree.dart';

/// A named group of files and packages. [holds] is asked about a path under
/// lib/ or about the URI of a package.
class Layer {
  const Layer(this.name, this.holds);

  Layer.folder(String folder)
    : this(folder, (target) => target.startsWith(folder));

  Layer.files(String name, Iterable<String> paths)
    : this(name, paths.toSet().contains);

  Layer.anything() : this('anything', (_) => true);

  Layer.anythingBut(Layer other)
    : this('anything but ${other.name}', (target) => !other.holds(target));

  final String name;
  final bool Function(String target) holds;
}

/// Something a file does against a rule.
class Offence {
  const Offence(this.file, this.does, this.because);

  final String file;
  final String does;
  final String because;

  @override
  String toString() => '$file $does ($because)';
}

abstract class Rule {
  const Rule({required this.because});

  /// Why the rule is there, in one line, shown with every offence.
  final String because;

  Iterable<Offence> offencesIn(SourceTree tree);
}

Iterable<SourceFile> _filesIn(Layer layer, SourceTree tree) =>
    tree.files.values.where((file) => layer.holds(file.path));

/// The files of [layer] import only what is in [mayImport] and export only
/// what is in [mayExport], which is the same unless given.
class LayerRule extends Rule {
  const LayerRule(
    this.layer, {
    required this.mayImport,
    List<Layer>? mayExport,
    required super.because,
  }) : mayExport = mayExport ?? mayImport;

  final Layer layer;
  final List<Layer> mayImport;
  final List<Layer> mayExport;

  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    bool isIn(List<Layer> layers, String target) =>
        layers.any((layer) => layer.holds(target));

    for (final file in _filesIn(layer, tree)) {
      for (final target in file.imports) {
        if (!isIn(mayImport, target)) {
          yield Offence(file.path, 'imports $target', because);
        }
      }
      for (final target in file.exports) {
        if (!isIn(mayExport, target)) {
          yield Offence(file.path, 'exports $target', because);
        }
      }
    }
  }
}

/// Each folder in [parent] shows the rest of the app only the files directly
/// in it. What is in its subfolders is its own.
class PrivateSubfoldersRule extends Rule {
  const PrivateSubfoldersRule(this.parent, {required super.because});

  /// With its slash: `features/`.
  final String parent;

  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final file in tree.files.values) {
      for (final target in file.targets) {
        final owner = _ownerOfPrivate(target);
        if (owner != null && !file.path.startsWith(owner)) {
          yield Offence(file.path, 'reaches into $target', because);
        }
      }
    }
  }

  /// `features/album/` for `features/album/view/page.dart`; null for a file
  /// that is not private.
  String? _ownerOfPrivate(String target) {
    if (!target.startsWith(parent)) return null;
    final below = target.substring(parent.length).split('/');
    return below.length > 2 ? '$parent${below.first}/' : null;
  }
}

/// No class in [layer] extends or mixes in one of [barred], directly or
/// through a class of the app, other than by extending [use] when it is given.
class BaseClassRule extends Rule {
  const BaseClassRule(
    this.layer, {
    this.use,
    required this.barred,
    required super.because,
  });

  final Layer layer;
  final String? use;
  final Set<String> barred;

  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    final exception = use == null ? '' : ' that is no $use';
    for (final file in _filesIn(layer, tree)) {
      for (final type in file.classes) {
        final bases = tree.ancestorsOf(type, upTo: use);
        for (final base in bases.intersection(barred)) {
          yield Offence(
            file.path,
            'declares ${type.name}, a $base$exception',
            because,
          );
        }
      }
    }
  }
}

/// No file in [layer] offers a value of a type in [barred], alone or in a
/// collection or record (see [SourceValue]).
class OfferedValuesRule extends Rule {
  const OfferedValuesRule(
    this.layer, {
    required this.barred,
    required super.because,
  });

  final Layer layer;
  final Set<String> barred;

  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final file in _filesIn(layer, tree)) {
      for (final value in file.values) {
        for (final type in value.types.intersection(barred)) {
          yield Offence(file.path, 'offers the $type ${value.name}', because);
        }
      }
    }
  }
}

/// No file in [layer] uses one of the [barred] names, but for the [allowed]
/// ones. A barred `Platform` is found alone and after a dot (`io.Platform`),
/// `DateTime.now` only as a whole, and `.platform` after any dot, but not
/// alone. The [allowed] are whole entries of [SourceFile.names].
class NamesRule extends Rule {
  const NamesRule(
    this.layer, {
    required this.barred,
    this.allowed = const {},
    required super.because,
  });

  final Layer layer;
  final Set<String> barred;
  final Set<String> allowed;

  /// A file `uses io.Platform`, each entry of [SourceFile.names] told once.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final file in _filesIn(layer, tree)) {
      for (final name in file.names.toSet().difference(allowed)) {
        if (_isBarred(name)) yield Offence(file.path, 'uses $name', because);
      }
    }
  }

  bool _isBarred(String name) {
    final dot = name.lastIndexOf('.');
    return barred.contains(name) ||
        dot >= 0 &&
            (barred.contains(name.substring(dot)) ||
                barred.contains(name.substring(dot + 1)));
  }
}

/// Each class that extends [base], directly or through a class of the app,
/// names all its instance fields in its getter `fields`: those it declares and
/// those it takes over from other classes of the app. A getter that names
/// `super` counts what those classes name too.
class ListedFieldsRule extends Rule {
  const ListedFieldsRule(this.base, {required super.because});

  final String base;

  /// A class `leaves colour out of the fields of Cup`.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final value in _holdersOf(tree, base)) {
      final code = [
        for (final (file, declared) in _codeOf(tree, value))
          ..._declarationsOf(tree, (name: declared.name, file: file)),
      ];
      final listed = _listedIn(code);
      for (final field in {for (final type in code) ...type.fields}) {
        if (listed.contains(field)) continue;
        yield Offence(
          value.file,
          'leaves $field out of the fields of ${value.name}',
          because,
        );
      }
    }
  }

  /// What the getter of the first of [code] that has one names, and with a
  /// `super` in it also what the getters of those behind it do.
  Set<String> _listedIn(List<SourceType> code) {
    final listed = <String>{};
    for (final type in code) {
      if (type.listed case final own?) {
        listed.addAll(own);
        if (!own.contains('super')) break;
      }
    }
    return listed;
  }
}

/// No file in [layer] writes a number other than 0 (see [SourceNumber]) in one
/// of [calls], or for an argument named in [arguments], whatever is called.
/// `Color` in [calls] stands for everything called on the class, `.all` for the
/// shorthand and for a call on what has no plain name (`rows[0].all(8)`), but
/// not for `Border.all`.
class NumbersRule extends Rule {
  const NumbersRule(
    this.layer, {
    this.calls = const {},
    this.arguments = const {},
    required super.because,
  });

  final Layer layer;
  final Set<String> calls;
  final Set<String> arguments;

  /// A file `passes 8 to EdgeInsets.all` or `passes 14 as fontSize`, each told
  /// once.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final file in _filesIn(layer, tree)) {
      final passed = {
        for (final number in file.numbers)
          if (!_isZero(number.literal)) ?_barredUseOf(number),
      };
      for (final use in passed) {
        yield Offence(file.path, 'passes $use', because);
      }
    }
  }

  String? _barredUseOf(SourceNumber number) {
    final (:literal, :call, :argument) = number;
    if (calls.contains(call) || call.split('.').any(calls.contains)) {
      return '$literal to $call';
    }
    return arguments.contains(argument) ? '$literal as $argument' : null;
  }

  bool _isZero(String literal) => num.parse(literal.replaceAll('_', '')) == 0;
}

/// Each class that extends [base], directly or through a class of the app,
/// has three parts, wherever its file and theirs are:
/// - a commands interface: one that it, or a class it extends, `implements`;
/// - a state provider: a `NotifierProvider` whose first type argument is it;
/// - a commands provider: a `Provider` whose first type argument is such an
///   interface.
///
/// Each part is known by its type, never by its name, so a type of the same
/// name in another file does not count. An abstract class needs none of them.
/// A class without the interface is told only of that and the state provider.
class StateHolderShapeRule extends Rule {
  const StateHolderShapeRule(this.base, {required super.because});

  final String base;

  /// A class `declares Till without a commands interface`, `without a state
  /// provider` or `without a commands provider`, in this order.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    for (final holder in _holdersOf(tree, base)) {
      Offence without(String part) => Offence(
        holder.file,
        'declares ${holder.name} without a $part',
        because,
      );
      bool isOffered(String provider, Set<_Declared> types) =>
          _providersOf(tree, provider, of: types).isNotEmpty;

      final commands = _interfacesOf(tree, holder);
      if (commands.isEmpty) yield without('commands interface');
      if (!isOffered('NotifierProvider', {holder})) {
        yield without('state provider');
      }
      if (commands.isNotEmpty && !isOffered('Provider', commands)) {
        yield without('commands provider');
      }
    }
  }
}

/// The state of each class that extends [base] is made of types of the class's
/// own feature, of [mayHold] and of packages.
///
/// The state is the second type argument of the class's state provider (see
/// [StateHolderShapeRule]). Each type of the feature in it is looked into: what
/// it holds (see [SourceType]) and the classes and enums that extend or
/// implement it. Its fields need a written type, as nothing else tells what
/// they are. A type of a package is left to the rules on imports.
class StateTypesRule extends Rule {
  const StateTypesRule(
    this.base, {
    required this.mayHold,
    required super.because,
  });

  final String base;
  final List<Layer> mayHold;

  /// The file of the holding type `keeps Cup of stock/cup.dart in TeaRow` or
  /// `keeps a field without a written type in TeaRow`. For a type named by the
  /// provider itself, the holder is the class.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) sync* {
    final lookedInto = <_Declared>{};
    for (final holder in _holdersOf(tree, base)) {
      final states = {
        for (final (file, provider) in _providersOf(
          tree,
          'NotifierProvider',
          of: {holder},
        ))
          if (provider.arguments.elementAtOrNull(1) case final state?)
            ..._declaredAs(tree, state.names, seenFrom: file),
      };
      yield* _offencesOf(tree, holder, states, lookedInto);
    }
  }

  /// What is wrong with the types [holder] is made of and, but for those in
  /// [lookedInto], with what these are made of.
  Iterable<Offence> _offencesOf(
    SourceTree tree,
    _Declared holder,
    Set<_Declared> madeOf,
    Set<_Declared> lookedInto,
  ) sync* {
    final feature = tree.files[holder.file]!.feature;
    for (final type in madeOf) {
      if (tree.files[type.file]!.feature == feature) {
        if (lookedInto.add(type)) {
          if (_declarationsOf(tree, type).any((own) => own.hasUntypedField)) {
            yield Offence(
              type.file,
              'keeps a field without a written type in ${type.name}',
              because,
            );
          }
          yield* _offencesOf(tree, type, _madeOf(tree, type), lookedInto);
        }
      } else if (!mayHold.any((layer) => layer.holds(type.file))) {
        yield Offence(
          holder.file,
          'keeps ${type.name} of ${type.file} in ${holder.name}',
          because,
        );
      }
    }
  }

  /// What [type] holds and what in its feature may stand in its place.
  Set<_Declared> _madeOf(SourceTree tree, _Declared type) {
    final file = tree.files[type.file]!;
    return {
      ..._declaredAs(tree, [
        for (final declared in _declarationsOf(tree, type)) ...declared.holds,
      ], seenFrom: type.file),
      for (final other in tree.files.values)
        if (other.feature == file.feature)
          for (final declared in other.classes)
            if (_declaredAs(
              tree,
              [
                ...declared.supertypes,
                ...declared.interfaces,
              ].where((base) => base.name == type.name),
              seenFrom: other.path,
            ).contains(type))
              (name: declared.name, file: other.path),
    };
  }
}

/// No class of [layer] is, directly or through other types, a stand-in for
/// - a class that extends [base],
/// - an interface such a class `implements`, or one that a class on one of
///   [otherHolders] does and a `Provider` offers,
/// - or a type of the old [pages].
///
/// Each is known by its type, never by its name. A class that extends [base]
/// itself is left to a [BaseClassRule].
class StandInRule extends Rule {
  const StandInRule(
    this.layer, {
    required this.base,
    required this.otherHolders,
    required this.pages,
    required super.because,
  });

  final Layer layer;
  final String base;
  final Set<String> otherHolders;
  final Layer pages;

  /// A class `declares Fake, a stand-in for TillOrders of shop/till.dart`. What
  /// lies behind an original is not told too.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) => throw UnimplementedError();
}

/// No class of [layer] takes code from a class of [from], directly or through
/// another class: what it left out would run there.
class BorrowedCodeRule extends Rule {
  const BorrowedCodeRule(
    this.layer, {
    required this.from,
    required super.because,
  });

  final Layer layer;
  final Layer from;

  /// A class `declares Fake, which runs the code of Till of shop/till.dart`.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) => throw UnimplementedError();
}

/// What is written of [type] in its file; nothing for one of a generated part.
Iterable<SourceType> _declarationsOf(SourceTree tree, _Declared type) =>
    tree.files[type.file]!.types.where((own) => own.name == type.name);

/// No file in [layer] is longer than [atMost] lines.
class FileLengthRule extends Rule {
  const FileLengthRule(
    this.layer, {
    required this.atMost,
    required super.because,
  });

  final Layer layer;
  final int atMost;

  /// A file `has 401 lines, over 400`.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) => [
    for (final file in tree.files.values)
      if (layer.holds(file.path) && file.lines > atMost)
        Offence(file.path, 'has ${file.lines} lines, over $atMost', because),
  ];
}

/// A type of the app: its name and the file that declares it.
typedef _Declared = ({String name, String file});

/// The types of the app that [names] mean in the file [seenFrom].
Set<_Declared> _declaredAs(
  SourceTree tree,
  Iterable<SourceName> names, {
  required String seenFrom,
}) => {
  for (final name in names)
    if (tree.fileDeclaring(name, seenFrom: seenFrom) case final file?)
      (name: name.name, file: file),
};

/// The classes that extend [base], directly or through a class of the app, and
/// of which an object can be made.
Iterable<_Declared> _holdersOf(SourceTree tree, String base) {
  bool extendsBase(_Declared type) => _codeOf(tree, type)
      .expand((code) => code.$2.supertypes)
      .any((supertype) => supertype.name == base);

  return [
    for (final file in tree.files.values)
      for (final declared in file.classes)
        if (!declared.isAbstract) (name: declared.name, file: file.path),
  ].where(extendsBase);
}

/// The interfaces of the app that [type], or a class it takes code from,
/// `implements`.
Set<_Declared> _interfacesOf(SourceTree tree, _Declared type) => {
  for (final (file, declared) in _codeOf(tree, type))
    ..._declaredAs(tree, declared.interfaces, seenFrom: file),
};

/// The class [type] and the classes of the app it takes code from, each with
/// the path of its file.
Iterable<(String, SourceClass)> _codeOf(SourceTree tree, _Declared type) {
  final code = <(String, SourceClass)>[];
  final visited = <_Declared>{};
  void visit(_Declared type) {
    if (!visited.add(type)) return;
    for (final declared in tree.files[type.file]!.classes) {
      if (declared.name != type.name) continue;
      code.add((type.file, declared));
      _declaredAs(
        tree,
        declared.supertypes,
        seenFrom: type.file,
      ).forEach(visit);
    }
  }

  visit(type);
  return code;
}

/// The providers of the kind [type] whose first type argument is one of [of],
/// each with the path of its file.
Iterable<(String, SourceProvider)> _providersOf(
  SourceTree tree,
  String type, {
  required Set<_Declared> of,
}) => [
  for (final file in tree.files.values)
    for (final provider in file.providers)
      if (provider.type == type)
        if (provider.arguments.firstOrNull?.name case final name?)
          if (_declaredAs(tree, [name], seenFrom: file.path).any(of.contains))
            (file.path, provider),
];

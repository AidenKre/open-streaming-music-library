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

    for (final file in tree.files.values) {
      if (!layer.holds(file.path)) continue;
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
    for (final file in tree.files.values) {
      if (!layer.holds(file.path)) continue;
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
    for (final file in tree.files.values) {
      if (!layer.holds(file.path)) continue;
      for (final value in file.values) {
        for (final type in value.types.intersection(barred)) {
          yield Offence(file.path, 'offers the $type ${value.name}', because);
        }
      }
    }
  }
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
  Iterable<Offence> offencesIn(SourceTree tree) => throw UnimplementedError();
}

/// The state of each class that extends [base] is made of types of the class's
/// own feature, of [mayHold] and of packages.
///
/// The state is the second type argument of the class's state provider (see
/// [StateHolderShapeRule]). Each type of the feature in it is looked into: what
/// it holds (see [SourceType]), the classes it takes code from and the classes
/// that extend or implement it. A type of a package is left to the rules on
/// imports.
class StateTypesRule extends Rule {
  const StateTypesRule(
    this.base, {
    required this.mayHold,
    required super.because,
  });

  final String base;
  final List<Layer> mayHold;

  /// The file of the holding type `keeps Cup of stock/cup.dart in TeaRow`. For
  /// a type named by the provider itself, the holder is the class.
  @override
  Iterable<Offence> offencesIn(SourceTree tree) => throw UnimplementedError();
}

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
  Iterable<Offence> offencesIn(SourceTree tree) => throw UnimplementedError();
}

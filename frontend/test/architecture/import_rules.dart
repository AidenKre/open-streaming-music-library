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

import 'package:flutter_test/flutter_test.dart';

import 'source_tree.dart';

SourceFile _file(String text, {String path = 'shop/till/drawer.dart'}) =>
    SourceTree({path: text}, package: 'shop').files[path]!;

/// `db.Coin` for a name with a prefix, `Coin` for one without.
String _written(SourceName type) => [?type.prefix, type.name].join('.');

String? _declaring(SourceTree tree, String written, {required String from}) {
  final parts = written.split('.');
  return tree.fileDeclaring((
    prefix: parts.length > 1 ? parts.first : null,
    name: parts.last,
  ), seenFrom: from);
}

void main() {
  _directiveTests();
  _classTests();
  _valueTests();
  _nameTests();
  _methodTests();
  _numberTests();
  _lengthTests();
  _typeTests();
  _providerTests();
  _declaringFileTests();
}

void _directiveTests() {
  test('targets are paths under lib/ in the package, URIs outside it', () {
    final file = _file('''
import 'dart:io';
import "package:http/http.dart" as http;
import 'package:shop/stock/shelf.dart' show Shelf;
import '../../stock/crate.dart';
export 'coin.dart';
export 'package:shop/stock/box.dart' hide Box;
''');

    expect(file.imports, {
      'dart:io',
      'package:http/http.dart',
      'stock/shelf.dart',
      'stock/crate.dart',
    });
    expect(file.exports, {'shop/till/coin.dart', 'stock/box.dart'});
  });

  test('every URI of a conditional import counts, its condition does not', () {
    final file = _file('''
import 'a.dart'
    if (dart.library.io) 'b.dart'
    if (dart.library.html == 'yes') 'c.dart';
''');

    expect(file.imports, {
      'shop/till/a.dart',
      'shop/till/b.dart',
      'shop/till/c.dart',
    });
  });

  test('a part and its library import each other, but for generated parts', () {
    expect(_file("part 'coin.dart';\npart 'drawer.g.dart';").imports, {
      'shop/till/coin.dart',
    });
    expect(_file("part of 'till.dart';").imports, {'shop/till/till.dart'});
  });

  test('a directive in a comment or a string is none', () {
    final file = _file('''
// import 'a.dart';
/* import 'b.dart'; */
const text = """
import 'c.dart';
""";
''');

    expect(file.targets, isEmpty);
  });

  test('generated files are left out', () {
    final tree = SourceTree({'a.g.dart': '', 'a.dart': ''}, package: 'shop');

    expect(tree.files.keys, ['a.dart']);
  });
}

void _classTests() {
  test('a class is read with what it extends, mixes in and implements', () {
    final classes = _file('''
class A<T> extends m.Base<T> with Mix, More implements m.Face {}
class B = Base with Mix implements Face;
mixin C on Base implements Face {}
class D {}
enum E with Mix implements Face { one }
''').classes;

    expect(classes.map((type) => type.name), ['A', 'B', 'C', 'D', 'E']);
    expect(classes.map((type) => type.supertypes.map(_written)), [
      ['m.Base', 'Mix', 'More'],
      ['Base', 'Mix'],
      ['Base'],
      isEmpty,
      ['Mix'],
    ]);
    expect(classes.map((type) => type.interfaces.map(_written)), [
      ['m.Face'],
      ['Face'],
      ['Face'],
      isEmpty,
      ['Face'],
    ]);
  });

  test('ancestors are followed across files, up to a given class', () {
    final tree = SourceTree({
      'a.dart': 'class A extends B with M {}',
      'b.dart': 'class B extends C {}',
      'c.dart': 'class C extends Outside {}',
    }, package: 'shop');
    final a = tree.files['a.dart']!.classes.single;

    expect(tree.ancestorsOf(a), {'B', 'M', 'C', 'Outside'});
    expect(tree.ancestorsOf(a, upTo: 'C'), {'B', 'M', 'C'});
  });

  test('subclasses are found in every file, also through other classes', () {
    final tree = SourceTree({
      'a.dart': 'class Base {} class A extends Base {}',
      'b.dart': 'class B extends A {} class C implements Base {}',
    }, package: 'shop');

    expect(tree.subclassesOf('Base'), {'A', 'B'});
  });
}

void _valueTests() {
  Map<String, Set<String>> values(String text) => {
    for (final value in _file(text).values) value.name: value.types,
  };

  test('values are read from the top level and the static members', () {
    expect(
      values('''
const a = 1, b = 2.5;
double? c;
Coin get d => Coin();
class E { static const f = 1; static int get g => 1; }
mixin H { static final int i; }
extension J on Coin { static const k = 1; }
extension type L(int l) { static const m = 1; }
enum N { one; static const o = 1; }
'''),
      {
        'a': {'int'},
        'b': {'double'},
        'c': {'double'},
        'd': {'Coin'},
        'E.f': {'int'},
        'E.g': {'int'},
        'H.i': {'int'},
        'J.k': {'int'},
        'L.m': {'int'},
        'N.o': {'int'},
      },
    );
  });

  test("an enum's fields and getters are values, a class's are not", () {
    const members = 'final double a; int get b => 1; int c() => 1;';

    expect(values('enum Coin { cent(1); const Coin(this.a); $members }'), {
      'Coin.a': {'double'},
      'Coin.b': {'int'},
    });
    expect(values('class Coin { $members }'), isEmpty);
  });

  test('private names, functions and local variables are no values', () {
    expect(
      values('''
const _a = 1;
class B { static const _c = 1; static int d() => 1; }
class _E { static const f = 1; }
extension on B { static const g = 1; }
int h() { const i = 1; return i; }
set j(int k) {}
'''),
      isEmpty,
    );
  });

  test('numbers are found in signs, sums, collections and records', () {
    for (final number in ['-1', '(1)', '1 * x', '[1]', '{x: 1}', '(x, y: 1)']) {
      expect(values('final a = $number;'), {
        'a': {'int'},
      }, reason: number);
    }
    for (final type in ['(double, {Coin? b})', 'Map<double, Coin>']) {
      expect(values('final $type a;')['a'], contains('double'), reason: type);
    }
  });

  test('a number on either side of a sum is found, one that is compared is '
      'not', () {
    for (final number in [
      'x + 1',
      'x - 1',
      'x * 1',
      'x ~/ 1',
      'x * (y + 1)',
      'x << 1',
      'x ?? 1',
    ]) {
      expect(values('final a = $number;'), {
        'a': {'int'},
      }, reason: number);
    }
    expect(values('final a = x / 1.5;'), {
      'a': {'double'},
    });
    for (final other in ['x > 1', '1 < x', 'x == 1', 'x ?? y']) {
      expect(values('final a = $other;'), {'a': isEmpty}, reason: other);
    }
  });

  test('a number handed to a constructor or function is not', () {
    for (final other in ['Coin(1)', 'const Coin(value: 1)', 'mint(1)']) {
      expect(values('final a = $other;'), {'a': isEmpty}, reason: other);
    }
  });
}

void _nameTests() {
  test('a name after a dot comes with the name before it', () {
    for (final (code, names) in [
      ('Till? a;', ['Till', 'a']),
      (
        'final a = Till.open(b)?.tray;',
        ['a', 'Till', 'Till.open', 'b', '.tray'],
      ),
      ('final a = m.Clock.now();', ['a', 'm', 'm.Clock', 'Clock.now']),
      ('final a = const Clock.now();', ['a', 'Clock', 'Clock.now']),
      ('final a = Clock.now;', ['a', 'Clock', 'Clock.now']),
      ('final a = b..tray;', ['a', 'b', '.tray']),
      ('Till a(Till b) => b.tray;', ['Till', 'a', 'Till', 'b', 'b', 'b.tray']),
    ]) {
      expect(_file(code).names, names, reason: code);
    }
  });

  test('comments, strings and directives hold no names, but the code in a '
      'string does', () {
    final file = _file('''
import 'till.dart' show Till;
/// Opens a [Till], see [Till.open].
// Till
/* Till */
final a = 'Till \${b.tray} \$c' r"\$Till";
''');

    expect(file.names, ['a', 'b', 'b.tray', 'c']);
  });

  test('an operator is named where a type declares it, not where it is '
      'used', () {
    final names = _file('''
class Money { bool operator ==(Object a) => a == b; }
mixin Coin { Coin operator +(Coin a) => a + b; }
''').names;

    expect(names.where((name) => name.contains('operator')), [
      'Money.operator ==',
      'Coin.operator +',
    ]);
  });
}

void _methodTests() {
  test('a method is read with its type and the names in it, up to its end', () {
    final file = _file('''
abstract class Till {
  final int coins = first();
  Till() { made(); }
  @marked
  int open(Coin a) { return a.count(); }
  Tray _tray() => second();
  int get sum;
  static void close() {}
  bool operator ==(Object b) => third(b);
}
mixin Lock { void lock() => turn(); }
enum Size { small; int next() => index; }
void outside() => fourth();
''');

    expect(
      [
        for (final (:type, :name, :names) in file.methods)
          '$type.$name: ${names.join(' ')}',
      ],
      [
        'Till.open: open Coin a a a.count',
        'Till._tray: _tray second',
        'Till.sum: sum',
        'Till.close: close',
        'Till.==: Till.operator == Object b third b',
        'Lock.lock: lock turn',
        'Size.next: next index',
      ],
    );
  });
}

void _numberTests() {
  List<SourceNumber> numbers(String argument) =>
      _file('final a = $argument;').numbers;

  test('a number is read with the call and the argument it is for', () {
    for (final (code, call, argument) in [
      ('Till(8)', 'Till', null),
      ('const Till(tray: 8)', 'Till', 'tray'),
      ('Till<int>(8)', 'Till', null),
      ('const Till<int>(tray: 8)', 'Till', 'tray'),
      ('Till.open(8)', 'Till.open', null),
      ('const Till.open(tray: 8)', 'Till.open', 'tray'),
      ('m.Till.open(8)', 'Till.open', null),
      ('const m.Till.open(8)', 'Till.open', null),
      ('till().open(8)', '.open', null),
      ('.open(8)', '.open', null),
      ('const .open(tray: 8)', '.open', 'tray'),
    ]) {
      expect(numbers(code), [
        (literal: '8', call: call, argument: argument),
      ], reason: code);
    }
    expect(numbers('Till(0xFF, 8.5)').map((number) => number.literal), [
      '0xFF',
      '8.5',
    ]);
  });

  test('a number counts in a sign, a sum or a choice, not in a comparison, an '
      'index or a comment', () {
    for (final made in ['-8', '(8)', 'b * 8', '8 + b', 'b ?? 8']) {
      expect(numbers('Till($made)'), hasLength(1), reason: made);
    }
    expect(numbers('Till(b ? 8 : 9)'), hasLength(2));
    expect(numbers('Till(switch (b) { 1 => 8, _ => 9 })'), hasLength(2));
    for (final other in [
      'b > 8 ? c : d',
      'switch (b % 8) { _ => c }',
      'b[8]',
      "'8'",
      'b /* 8 */',
    ]) {
      expect(numbers('Till($other)'), isEmpty, reason: other);
    }
  });

  test('a number handed on inside an argument is for the inner call only', () {
    expect(numbers('Till(tray: mint(8))'), [
      (literal: '8', call: 'mint', argument: null),
    ]);
  });
}

void _lengthTests() {
  test('a file is as long as its lines, the end of the last starts none', () {
    expect(_file('').lines, 0);
    expect(_file('// a').lines, 1);
    expect(_file('// a\n\n// b\n').lines, 3);
  });
}

void _typeTests() {
  test('a class of which no object can be made is abstract', () {
    final classes = _file('''
class A {}
base class B {}
class C = A with H;
abstract class D {}
abstract interface class E {}
sealed class F {}
abstract class G = A with H;
mixin H {}
''').classes;

    expect(
      [
        for (final type in classes)
          if (type.isAbstract) type.name,
      ],
      ['D', 'E', 'F', 'G', 'H'],
    );
  });

  Map<String, Set<String>> holds(String text) => {
    for (final type in _file(text).types)
      type.name: type.holds.map(_written).toSet(),
  };

  test('every kind of type is read with what it holds', () {
    expect(
      holds('''
class A { final Coin a; late final Note? b, c; }
class B = A with C;
mixin C { Coin? a; }
enum D { one(1); const D(this.a); final Coin a; }
enum E { one }
extension type F(Coin a) {}
typedef G = ({Coin a, Note b});
typedef H = void Function(Coin);
'''),
      {
        'A': {'Coin', 'Note'},
        'B': {'A', 'C'},
        'C': {'Coin'},
        'D': {'Coin'},
        'E': isEmpty,
        'F': {'Coin'},
        'G': {'Coin', 'Note'},
        'H': contains('Coin'),
      },
    );
  });

  test('a held type is found at any depth', () {
    for (final (type, names) in [
      ('List<Map<String, Coin?>>', {'List', 'Map', 'String', 'Coin'}),
      ('Loaded<m.Coin>', {'Loaded', 'm.Coin'}),
      ('(int, {Loaded<Coin> a})', {'int', 'Loaded', 'Coin'}),
      ('Coin Function(Note)', {'Coin', 'Note'}),
    ]) {
      expect(holds('class A { final $type a; }'), {'A': names}, reason: type);
    }
  });

  test('a type holds the names in what it takes code from', () {
    for (final (source, names) in [
      ('class A extends m.Base<List<Coin>> {}', {'m.Base', 'List', 'Coin'}),
      ('class A with Mix<Coin> { int? a; }', {'Mix', 'Coin', 'int'}),
      ('class A = Base<Coin> with Mix<Note>;', {'Base', 'Coin', 'Mix', 'Note'}),
      ('mixin A on Base<Coin> {}', {'Base', 'Coin'}),
      ('enum A with Mix<Coin> { one }', {'Mix', 'Coin'}),
      ('class A implements Face<Coin> {}', <String>{}),
    ]) {
      expect(holds(source), {'A': names}, reason: source);
    }
  });

  test('a class does not hold its static fields, getters and methods', () {
    expect(
      holds(
        'class A { static Coin? a; Coin get b => c(a); Coin c(Coin d) {} }',
      ),
      {'A': isEmpty},
    );
  });
}

void _providerTests() {
  List<(String, List<String>)> providers(String text) => [
    for (final provider in _file(text).providers)
      (
        provider.type,
        [for (final type in provider.arguments) _written(type.name!)],
      ),
  ];

  test('each form of a provider is the same type', () {
    for (final (source, type, arguments) in [
      ('final a = Provider<A>(b);', 'Provider', ['A']),
      ('final a = Provider.autoDispose<A>(b);', 'Provider', ['A']),
      ('final a = Provider.family<A, B>(b);', 'Provider', ['A', 'B']),
      (
        'final a = Provider.autoDispose.family<A, B>(b);',
        'Provider',
        ['A', 'B'],
      ),
      ('final a = m.Provider.family<A, B>(b);', 'Provider', ['A', 'B']),
      ('final Provider<A> a = Provider(b);', 'Provider', ['A']),
      ('final ProviderFamily<A, B> a = b();', 'Provider', ['A', 'B']),
      (
        'final a = NotifierProvider<A, B>(A.new);',
        'NotifierProvider',
        ['A', 'B'],
      ),
      (
        'final a = NotifierProvider.autoDispose<A, B>(A.new);',
        'NotifierProvider',
        ['A', 'B'],
      ),
      (
        'final a = NotifierProvider.family.autoDispose<A, B, C>(A.new);',
        'NotifierProvider',
        ['A', 'B', 'C'],
      ),
      (
        'final NotifierProviderFamily<A, B, C> a = NotifierProvider.family(b);',
        'NotifierProvider',
        ['A', 'B', 'C'],
      ),
    ]) {
      final found = providers(source);
      expect(found, hasLength(1), reason: source);
      expect(found.single.$1, type, reason: source);
      expect(found.single.$2, arguments, reason: source);
    }
  });

  test(
    'a type argument has the names in it and, but for a record, its own',
    () {
      final provider = _file(
        'final a = NotifierProvider<A, m.B<List<m.C>>>(A.new);'
        'final d = Provider<(A, {B b})>(c);',
      ).providers;

      final argument = provider.first.arguments.last;
      expect(_written(argument.name!), 'm.B');
      expect(argument.names.map(_written), {'m.B', 'List', 'm.C'});
      expect(provider.last.arguments.single.name, isNull);
      expect(provider.last.arguments.single.names.map(_written), {'A', 'B'});
    },
  );

  test('other calls and variables that are not at the top level are none', () {
    expect(
      providers('''
final a = Provider<A>(b);
final c = FutureProvider<C>(b);
final d = Cache<C>(b);
final e = <C>[];
class F { static final g = Provider<C>(b); }
void h() { final i = Provider<C>(b); }
''').map((provider) => provider.$2),
      [
        ['A'],
      ],
    );
  });
}

void _declaringFileTests() {
  final tree = SourceTree({
    'till/drawer.dart':
        "import 'coin.dart'; import '../stock/stock.dart';"
        'class Drawer {}',
    'till/coin.dart': "import 'mint.dart'; class Coin {}",
    'till/mint.dart': 'class Mint {}',
    'stock/stock.dart': "export 'shelf.dart';",
    'stock/shelf.dart': "export 'crate.dart'; export 'stock.dart';",
    'stock/crate.dart':
        'enum Crate { small } typedef Box = (int,);'
        'extension type Tag(int i) {}'
        'class Coin {} class Drawer {}',
  }, package: 'shop');
  String? declaring(String name, {String seenFrom = 'till/drawer.dart'}) =>
      _declaring(tree, name, from: seenFrom);

  test('a type is declared in the file itself, else in one it imports', () {
    expect(declaring('Drawer'), 'till/drawer.dart');
    expect(declaring('Coin'), 'till/coin.dart');
    expect(declaring('Coin', seenFrom: 'stock/stock.dart'), 'stock/crate.dart');
  });

  test('a type of any kind is found behind the exports of an import', () {
    for (final name in ['Crate', 'Box', 'Tag']) {
      expect(declaring(name), 'stock/crate.dart', reason: name);
    }
  });

  test('a type the file does not see is declared nowhere in the app', () {
    expect(declaring('Mint'), isNull);
    expect(declaring('Crate', seenFrom: 'till/coin.dart'), isNull);
    expect(declaring('String'), isNull);
  });

  test('a type is not looked for behind a link that hides it', () {
    final tree = SourceTree({
      'a.dart': "import 'b.dart' hide Coin; import 'c.dart' show Coin, Note;",
      'b.dart': 'class Coin {} class Mint {}',
      'c.dart': "export 'd.dart' show Coin;",
      'd.dart': 'class Coin {} class Note {}',
    }, package: 'shop');

    expect(_declaring(tree, 'Coin', from: 'a.dart'), 'd.dart');
    expect(_declaring(tree, 'Mint', from: 'a.dart'), 'b.dart');
    expect(_declaring(tree, 'Note', from: 'a.dart'), isNull);
  });

  test('a prefix leads only to the imports that have it', () {
    final tree = SourceTree({
      'a.dart':
          "import 'b.dart' as b; import 'c.dart'; import 'd.dart' as b;"
          'class Coin {}',
      'b.dart': 'class Coin {} class Note {}',
      'c.dart': 'class Coin {} class Mint {}',
      'd.dart': "import 'c.dart'; export 'e.dart'; class Till {}",
      'e.dart': 'class Box {}',
    }, package: 'shop');

    for (final (written, file) in [
      ('Coin', 'a.dart'),
      ('b.Coin', 'b.dart'),
      ('Mint', 'c.dart'),
      ('b.Mint', null),
      ('b.Note', 'b.dart'),
      ('Note', null),
      ('b.Till', 'd.dart'),
      ('b.Box', 'e.dart'),
      ('c.Coin', null),
    ]) {
      expect(_declaring(tree, written, from: 'a.dart'), file, reason: written);
    }
  });

  test('a library and its parts see and show the same types', () {
    final tree = SourceTree({
      'a.dart': "import 'stock/stock.dart';",
      'stock/stock.dart':
          "import '../mint.dart'; part 'box.dart'; part 'stock.g.dart';",
      'stock/box.dart': "part of 'stock.dart'; class Box {}",
      'stock/stock.g.dart': "part of 'stock.dart'; class Row {}",
      'mint.dart': 'class Mint {}',
    }, package: 'shop');

    for (final from in ['a.dart', 'stock/stock.dart', 'stock/box.dart']) {
      expect(_declaring(tree, 'Box', from: from), 'stock/box.dart');
      expect(_declaring(tree, 'Row', from: from), 'stock/stock.dart');
    }
    expect(_declaring(tree, 'Mint', from: 'stock/box.dart'), 'mint.dart');
    expect(_declaring(tree, 'Mint', from: 'a.dart'), isNull);
    expect(tree.files.keys, isNot(contains('stock/stock.g.dart')));
  });
}

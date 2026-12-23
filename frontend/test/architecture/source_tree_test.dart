import 'package:flutter_test/flutter_test.dart';

import 'source_tree.dart';

SourceFile _file(String text, {String path = 'shop/till/drawer.dart'}) =>
    SourceTree({path: text}, package: 'shop').files[path]!;

void main() {
  _directiveTests();
  _classTests();
  _valueTests();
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
class A<T> extends m.Base<T> with Mix, More implements Face {}
class B = Base with Mix implements Face;
mixin C on Base implements Face {}
class D {}
''').classes;

    expect(classes.map((type) => type.name), ['A', 'B', 'C', 'D']);
    expect(classes.map((type) => type.supertypes), [
      ['Base', 'Mix', 'More'],
      ['Base', 'Mix'],
      ['Base'],
      isEmpty,
    ]);
    expect(classes.map((type) => type.interfaces), [
      ['Face'],
      ['Face'],
      ['Face'],
      isEmpty,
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

  test('a number handed to a constructor or function is not', () {
    for (final other in ['Coin(1)', 'const Coin(value: 1)', 'mint(1)']) {
      expect(values('final a = $other;'), {'a': isEmpty}, reason: other);
    }
  });
}

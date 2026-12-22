import 'package:flutter_test/flutter_test.dart';

import 'source_tree.dart';

SourceFile _file(String text, {String path = 'shop/till/drawer.dart'}) =>
    SourceTree({path: text}, package: 'shop').files[path]!;

void main() {
  _directiveTests();
  _classTests();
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

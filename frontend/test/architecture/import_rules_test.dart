// Each kind of rule, on a made-up tree.
import 'package:flutter_test/flutter_test.dart';

import 'import_rules.dart';
import 'source_tree.dart';

final _shop = Layer.folder('shop/');
final _stock = Layer.folder('stock/');

List<String> _offences(Rule rule, Map<String, String> sources) => [
  for (final offence in rule.offencesIn(SourceTree(sources, package: 'x')))
    '$offence',
];

void main() {
  _importTests();
  _namesRuleTests();
  _listedFieldsTests();
  _numbersRuleTests();
  _holderShapeTests();
  _holderPartsTests();
  _stateTypesTests();
  _plainModelTests();
  _untypedFieldTests();
  _fileLengthTests();
  _standInTests();
  _borrowedCodeTests();
}

void _importTests() {
  test('a layer rule judges the imports and exports of its layer only', () {
    final rule = LayerRule(_shop, mayImport: [_shop], because: 'why');

    expect(
      _offences(rule, {
        'shop/a.dart': "import 'b.dart'; import '../stock/c.dart';",
        'shop/b.dart': "export 'package:x/stock/c.dart'; export 'dart:io';",
        'stock/c.dart': "import '../shop/a.dart';",
      }),
      [
        'shop/a.dart imports stock/c.dart (why)',
        'shop/b.dart exports stock/c.dart (why)',
        'shop/b.dart exports dart:io (why)',
      ],
    );
  });

  test('a layer rule can allow less to be exported than imported', () {
    final rule = LayerRule(
      _shop,
      mayImport: [_shop, _stock],
      mayExport: [_shop],
      because: 'why',
    );

    expect(
      _offences(rule, {
        'shop/a.dart': "import 'package:x/stock/c.dart'; export 'b.dart';",
        'shop/b.dart': "export 'package:x/stock/c.dart';",
      }),
      ['shop/b.dart exports stock/c.dart (why)'],
    );
  });

  test('anything but a layer holds what the layer does not', () {
    final rest = Layer.anythingBut(Layer.files('two', ['a.dart', 'b.dart']));

    expect(['a.dart', 'b.dart', 'c.dart'].where(rest.holds), ['c.dart']);
  });

  test('a private subfolder is reached only from its own folder', () {
    const rule = PrivateSubfoldersRule('shops/', because: 'why');

    expect(
      _offences(rule, {
        'shops/tea/tea.dart': "import 'back/kettle.dart';",
        'shops/tea/back/kettle.dart': '',
        'shops/teas/teas.dart':
            "import '../tea/tea.dart'; import '../tea/back/kettle.dart';",
        'main.dart': "export 'shops/tea/back/kettle.dart';",
      }),
      [
        'shops/teas/teas.dart reaches into shops/tea/back/kettle.dart (why)',
        'main.dart reaches into shops/tea/back/kettle.dart (why)',
      ],
    );
  });

  test('a barred base is found behind other classes, not behind the one to '
      'use', () {
    final rule = BaseClassRule(
      _shop,
      use: 'Good',
      barred: const {'Bad'},
      because: 'why',
    );

    expect(
      _offences(rule, {
        'stock/bases.dart':
            'class Good extends Bad {} class Middle extends Bad {}',
        'shop/a.dart': 'class Fine extends Good {}',
        'shop/b.dart': 'class Direct extends Bad {}',
        'shop/c.dart': 'class Indirect extends Middle {}',
        'shop/d.dart': 'class Mixed extends Good with Bad {}',
      }),
      [
        'shop/b.dart declares Direct, a Bad that is no Good (why)',
        'shop/c.dart declares Indirect, a Bad that is no Good (why)',
        'shop/d.dart declares Mixed, a Bad that is no Good (why)',
      ],
    );
  });

  test('a base class rule without a class to use bars them outright', () {
    final rule = BaseClassRule(_shop, barred: const {'Bad'}, because: 'why');

    expect(
      _offences(rule, {
        'stock/bases.dart': 'class Good extends Bad {}',
        'shop/a.dart': 'class Indirect extends Good {}',
        'shop/b.dart': 'class Fine extends Other implements Bad {}',
      }),
      ['shop/a.dart declares Indirect, a Bad (why)'],
    );
  });
}

const _shape = StateHolderShapeRule('Holder', because: 'why');

const _orders = 'abstract interface class TillOrders {}';
const _till = 'class Till extends Holder<int> implements TillOrders {}';
const _state = 'final till = NotifierProvider<Till, int>(Till.new);';
const _commands = 'final orders = Provider<TillOrders>(read);';

void _holderShapeTests() {
  test(
    'a state holder without one of its three parts is caught in any file',
    () {
      for (final file in [
        'till.dart',
        'shop/till.dart',
        'shop/back/a/b.dart',
      ]) {
        for (final (source, part) in [
          ('class Till extends Holder<int> {} $_state', 'commands interface'),
          ('$_orders $_till $_commands', 'state provider'),
          ('$_orders $_till $_state', 'commands provider'),
        ]) {
          expect(_offences(_shape, {file: source}), [
            '$file declares Till without a $part (why)',
          ]);
        }
      }
      expect(
        _offences(_shape, {'a.dart': '$_orders $_till $_state $_commands'}),
        isEmpty,
      );
    },
  );

  test('parts of any name and in any file are found by their types', () {
    expect(
      _offences(_shape, {
        'shop/drawer.dart':
            "import 'words.dart';"
            'class Drawer extends Holder<int> implements Disposable, Words {}',
        'shop/words.dart': 'abstract interface class Words {}',
        'shop/shop.dart': "export 'drawer.dart'; export 'words.dart';",
        'main.dart':
            "import 'shop/shop.dart';"
            'final a = NotifierProvider.autoDispose.family<Drawer, int, String>'
            '(Drawer.new);'
            'final b = Provider.family<Words, String>(read);',
      }),
      isEmpty,
    );
  });

  test('providers of the usual names but other types are not the parts', () {
    const holder =
        '$_orders class TillState {}'
        'class Till extends Holder<TillState> implements TillOrders {}';
    const state = 'final s = NotifierProvider<Till, TillState>(Till.new);';

    for (final provider in [
      'Provider<Till>(read)',
      'Provider<TillState>(read)',
      'NotifierProvider<Other, TillState>(Other.new)',
      'NotifierProvider.family<Other, TillState, Till>(Other.new)',
    ]) {
      expect(
        _offences(_shape, {
          'a.dart': '$holder $_commands final tillStateProvider = $provider;',
        }),
        ['a.dart declares Till without a state provider (why)'],
        reason: provider,
      );
    }
    for (final provider in [
      'Provider<Till>(read)',
      'Provider<List<TillOrders>>(read)',
      'Provider<(TillOrders, int)>(read)',
      'Provider.family<int, TillOrders>(read)',
      'FutureProvider<TillOrders>(read)',
    ]) {
      expect(
        _offences(_shape, {
          'a.dart': '$holder $state final tillCommandsProvider = $provider;',
        }),
        ['a.dart declares Till without a commands provider (why)'],
        reason: provider,
      );
    }
  });
}

void _holderPartsTests() {
  test('an abstract base is asked for nothing, what extends it is', () {
    const bases =
        'abstract class Paged<S> extends Holder<S> {}'
        'mixin Sorted<S> on Holder<S> {}';

    expect(
      _offences(_shape, {
        'base.dart': bases,
        'a.dart':
            "import 'base.dart'; class Shelf extends Paged<int> with Sorted {}",
        // Extended too, but an object can be made of it.
        'b.dart': 'class Box extends Holder<int> {}',
        'c.dart': "import 'b.dart'; abstract class Crate extends Box {}",
      }),
      [
        'a.dart declares Shelf without a commands interface (why)',
        'a.dart declares Shelf without a state provider (why)',
        'b.dart declares Box without a commands interface (why)',
        'b.dart declares Box without a state provider (why)',
      ],
    );
  });

  test('an interface that the base implements is one of the class', () {
    expect(
      _offences(_shape, {
        'base.dart':
            '$_orders'
            'abstract class Paged extends Holder<int> implements TillOrders {}',
        'till.dart':
            "import 'base.dart'; class Till extends Paged {}"
            '$_state $_commands',
      }),
      isEmpty,
    );
  });

  test('a class is not taken for one whose base has the same name', () {
    expect(
      _offences(_shape, {
        'a.dart':
            'abstract class _Base extends Holder<int> {}'
            'class Till extends _Base {}',
        'b.dart': 'class _Base {} class Row extends _Base {}',
      }),
      [
        'a.dart declares Till without a commands interface (why)',
        'a.dart declares Till without a state provider (why)',
      ],
    );
  });

  test('a provider of a type of the same name elsewhere is not the part', () {
    expect(
      _offences(_shape, {
        'tea/till.dart': '$_orders $_till $_state $_commands',
        'milk/till.dart': '$_orders $_till',
      }),
      [
        'milk/till.dart declares Till without a state provider (why)',
        'milk/till.dart declares Till without a commands provider (why)',
      ],
    );
  });
}

final _stateTypes = StateTypesRule(
  'Holder',
  mayHold: [Layer.folder('plain/')],
  because: 'why',
);

/// What the rule says of a state of type [state], declared by [source].
/// The file plain/sizes.dart, which it may hold types of, is [plain].
List<String> _stateOffences(
  String source, {
  String state = 'TeaState',
  String plain = 'class Size {}',
}) => _offences(_stateTypes, {
  'shops/tea/till.dart':
      "import 'state.dart'; import '../../stock/cups.dart';"
      'class Till extends Holder<$state> {}'
      'final till = NotifierProvider<Till, $state>(Till.new);',
  'shops/tea/state.dart':
      "import '../../stock/cups.dart'; import '../../plain/sizes.dart';"
      "import '../milk/milk.dart'; import 'package:tea/tea.dart';"
      '$source',
  'shops/milk/milk.dart': 'class Milk {}',
  'stock/cups.dart':
      "part 'lids.dart'; part 'cups.g.dart';"
      'class Cup {} enum Glaze { red }',
  'stock/lids.dart': "part of 'cups.dart'; class Lid {}",
  'stock/cups.g.dart': "part of 'cups.dart'; class CupRow {}",
  'stock/unseen.dart': 'class Leaf {}',
  'plain/sizes.dart': "import '../stock/cups.dart'; $plain",
});

void _stateTypesTests() {
  const state = 'shops/tea/state.dart';
  const cup = 'Cup of stock/cups.dart';

  test('a state that names a type of elsewhere is caught, however deep', () {
    for (final (type, held) in [
      ('Cup', cup),
      ('Map<String, List<Cup?>>', cup),
      ('Loaded<Cup>', cup),
      ('({int size, Cup cup})', cup),
      ('void Function(Cup)', cup),
      ('Glaze', 'Glaze of stock/cups.dart'),
      ('Lid', 'Lid of stock/lids.dart'),
      ('CupRow', 'CupRow of stock/cups.dart'),
      ('Milk', 'Milk of shops/milk/milk.dart'),
    ]) {
      expect(_stateOffences('class TeaState { final $type a; }'), [
        '$state keeps $held in TeaState (why)',
      ], reason: type);
    }
  });

  test('so is one in a type of the feature that the state is made of', () {
    for (final (source, holder) in [
      (
        'class TeaState { final List<Row> a; }'
            'class Row { final Row? next; final Cup a; }',
        'Row',
      ),
      (
        'class TeaState { final A a; } class A { final B b; }'
            'class B { final Cup c; }',
        'B',
      ),
      ('class TeaState { final Row a; } typedef Row = ({Cup cup});', 'Row'),
      ('class TeaState extends Row {} class Row { final Cup a; }', 'Row'),
      (
        'class TeaState { final Status a; } sealed class Status {}'
            'class Ready extends Status { final Cup a; }',
        'Ready',
      ),
      (
        'class TeaState { final Status a; } sealed class Status {}'
            'enum Ready implements Status { a; final Cup? cup = null; }',
        'Ready',
      ),
      (
        'class TeaState extends Page<Cup> {} class Page<T> { final T a; }',
        'TeaState',
      ),
      ('class TeaState with Page<Cup> {} mixin Page<T> { T? a; }', 'TeaState'),
      (
        "import '../../stock/cups.dart' as stock;"
            'class TeaState { final Cup a; }'
            'class Cup { final stock.Cup row; }',
        'Cup',
      ),
    ]) {
      expect(_stateOffences(source), [
        '$state keeps $cup in $holder (why)',
      ], reason: source);
    }
  });

  test('so is one that is the state, or a type argument of it', () {
    for (final type in ['Cup', 'Page<Cup>']) {
      expect(_stateOffences('class Page<T> { final T a; }', state: type), [
        'shops/tea/till.dart keeps $cup in Till (why)',
      ], reason: type);
    }
  });

  test('a state is made of its feature, what it may hold and packages', () {
    expect(
      _stateOffences('''
class TeaState {
  static Cup? last;
  static final cups = <Cup>[];
  final Row row;
  final Map<String, Size?> sizes;
  final Leaf leaf;
  Cup pour(Cup cup) => cup;
}
class Row { final Duration time; }
class NotOfTheState { final Cup cup; }
'''),
      isEmpty,
    );
    expect(_stateOffences('class TeaState { final Cup a; }'), hasLength(1));
  });
}

void _plainModelTests() {
  const plainFile = 'plain/sizes.dart';
  const state = 'class TeaState { final List<Size> sizes; }';

  test('a type of elsewhere is caught in what a state may hold, however '
      'deep', () {
    for (final (plain, holder) in [
      ('class Size { final Cup cup; }', 'Size'),
      (
        'class Size { final Shape? shape; }'
            'class Shape { final Map<String, Cup> cups; }',
        'Shape',
      ),
      (
        'sealed class Size {} class Wide extends Size { final Cup cup; }',
        'Wide',
      ),
      (
        'class Size extends Value { final Value next; } class Value {}'
            'class Wide extends Value { final Cup cup; }',
        'Wide',
      ),
    ]) {
      expect(_stateOffences(state, plain: plain), [
        '$plainFile keeps Cup of stock/cups.dart in $holder (why)',
      ], reason: plain);
    }
  });

  test('a field without a written type is caught there too, and a type that '
      'no state holds is let be', () {
    expect(
      _stateOffences(
        state,
        plain:
            'class Size extends Value { final int wide; final cup = Cup(); }'
            'class Value {} class Unseen extends Value { final Cup cup; }',
      ),
      ['$plainFile keeps a field without a written type in Size (why)'],
    );
  });
}

void _untypedFieldTests() {
  test('a field without a written type is caught in all a state is made '
      'of', () {
    for (final (source, holder) in [
      ('class TeaState { final int a; final b = Cup(); }', 'TeaState'),
      ('class TeaState { final Row a; } class Row { var b = <Cup>[]; }', 'Row'),
      ('class TeaState with Row {} mixin Row { late final a = Cup(); }', 'Row'),
      ('enum TeaState { a; final b = null; }', 'TeaState'),
    ]) {
      expect(_stateOffences(source), [
        'shops/tea/state.dart keeps a field without a written type in $holder '
            '(why)',
      ], reason: source);
    }
  });
}

void _fileLengthTests() {
  test('a file of the layer may have the given lines and no more', () {
    final rule = FileLengthRule(_shop, atMost: 3, because: 'why');

    expect(
      _offences(rule, {
        'shop/a.dart': '\n' * 3,
        'shop/b.dart': '\n' * 4,
        'stock/c.dart': '\n' * 4,
      }),
      ['shop/b.dart has 4 lines, over 3 (why)'],
    );
  });
}

void _namesRuleTests() {
  final rule = NamesRule(
    _shop,
    barred: const {'Till', 'Clock.now', '.tray'},
    allowed: const {'Safe.tray'},
    because: 'why',
  );

  test('a barred name is found alone and after a dot, once in a file', () {
    expect(
      _offences(rule, {
        'shop/a.dart': '''
Till a = Till();
final b = m.Till();
final c = Clock.now;
final d = open().tray;
final e = drawer.tray;
''',
        'stock/b.dart': 'final a = Till();',
      }),
      [
        'shop/a.dart uses Till (why)',
        'shop/a.dart uses m.Till (why)',
        'shop/a.dart uses Clock.now (why)',
        'shop/a.dart uses .tray (why)',
        'shop/a.dart uses drawer.tray (why)',
      ],
    );
  });

  test('a name that only holds a barred one is no offence, nor is an allowed '
      'one', () {
    expect(
      _offences(rule, {
        'shop/a.dart': '''
final a = Tills(MyTill());
final b = Clock.utc(AlarmClock.now, now);
final tray = Safe.tray;
final c = Cup(tray: drawer.trays);
final d = UnSafe.tray;
''',
      }),
      ['shop/a.dart uses UnSafe.tray (why)'],
    );
  });
}

void _listedFieldsTests() {
  const rule = ListedFieldsRule('Value', because: 'why');
  const value = 'abstract class Value { List<Object?> get fields; }';

  test('a value class whose list leaves a field out is told of that field', () {
    expect(
      _offences(rule, {
        'stock/value.dart': value,
        'shop/cup.dart': '''
import '../stock/value.dart';
class Cup extends Value {
  final int size, colour;
  static const int most = 3;
  final Till till;
  int get price => size;
  List<Object?> get fields => [size, till.colour];
}
class Box extends Value {
  final List<Cup> cups;
  final Till source;
  List<Object?> get fields {
    return [source, for (final cup in this.cups) cup.size];
  }
}
class Till { final int coins; }
''',
      }),
      ['shop/cup.dart leaves colour out of the fields of Cup (why)'],
    );
  });

  test('the fields of a class it extends or mixes in count, and so does what '
      'that class lists', () {
    expect(
      _offences(rule, {
        'stock/value.dart': value,
        'shop/ware.dart': '''
import '../stock/value.dart';
abstract class Ware extends Value {
  final int price;
  List<Object?> get fields => [price];
}
mixin Marked { final String mark; }
''',
        'shop/cup.dart': '''
import 'ware.dart';
class Cup extends Ware {
  final int size;
  List<Object?> get fields => [...super.fields, size];
}
class Mug extends Ware {
  final int size;
  List<Object?> get fields => [size];
}
class Pot extends Ware {
  final int size;
}
class Jug extends Ware {}
class Jar extends Ware with Marked {}
''',
      }),
      [
        'shop/cup.dart leaves price out of the fields of Mug (why)',
        'shop/cup.dart leaves size out of the fields of Pot (why)',
        'shop/cup.dart leaves mark out of the fields of Jar (why)',
      ],
    );
  });
}

void _numbersRuleTests() {
  final rule = NumbersRule(
    _shop,
    calls: const {'Box', '.of'},
    arguments: const {'size'},
    because: 'why',
  );

  test('a number is found in every constructor of a class, in a shorthand and '
      'as a named argument, once in a file', () {
    expect(
      _offences(rule, {
        'shop/a.dart': '''
final a = Box(8);
final b = Box.wide(left: 9.5, right: 9.5);
final c = m.Box(7);
final Box d = .of(6);
final e = Cup(size: 5);
final f = cups[0].of(4);
''',
        'stock/b.dart': 'final a = Box(8, size: 5);',
      }),
      [
        'shop/a.dart passes 8 to Box (why)',
        'shop/a.dart passes 9.5 to Box.wide (why)',
        'shop/a.dart passes 7 to m.Box (why)',
        'shop/a.dart passes 6 to .of (why)',
        'shop/a.dart passes 5 as size (why)',
        'shop/a.dart passes 4 to .of (why)',
      ],
    );
  });

  test('0, however written, and a number for anything else are no offence', () {
    expect(
      _offences(rule, {
        'shop/a.dart': '''
final a = Box(0, 0.0, 0x00);
final b = Cup(size: -0);
final c = Cup(3, sizes: 3);
final d = Boxes(MyBox(3), Crate.of(3));
final e = Box(0.5);
''',
      }),
      ['shop/a.dart passes 0.5 to Box (why)'],
    );
  });
}

/// What the rule says of the classes in play/play.dart of a shop whose till
/// takes `Orders`, whose bell takes `Rings`, and whose old counter is a page.
List<String> _standIns(String source) => _offences(
  const StandInRule(
    _play,
    base: 'Holder',
    otherHolders: {'Keeper'},
    pages: _oldPages,
    because: 'why',
  ),
  {
    'play/play.dart':
        "import '../shop/shop.dart' as shop; import '../shop/shop.dart';"
        "import '../old/counter.dart'; import '../stock/bell.dart';"
        '$source',
    'shop/shop.dart': "export 'till.dart';",
    'shop/till.dart':
        'abstract class Holder<S> {} abstract interface class Pours {}'
        'abstract interface class Orders implements Pours {}'
        'abstract class Drawer extends Holder<int> {}'
        'class Till extends Drawer implements Orders {}',
    'old/counter.dart': 'abstract interface class Counting {} class Counter {}',
    'stock/bell.dart':
        'abstract interface class Rings {} abstract interface class Resets {}'
        'class Bell extends Keeper<int> implements Rings, Resets {}'
        'final bell = Provider<Rings>(read);'
        'class Stock {}',
  },
);

const _play = Layer('play', _isPlay);
const _oldPages = Layer('old pages', _isOld);
bool _isPlay(String target) => target.startsWith('play/');
bool _isOld(String target) => target.startsWith('old/');

void _standInTests() {
  const file = 'play/play.dart';
  const orders = 'Orders of shop/till.dart';

  test('a stand-in is known by the type behind it, whatever their names', () {
    for (final (source, original) in [
      ('class A implements Orders {}', orders),
      ('class A implements Other, shop.Orders {}', orders),
      ('class A implements Pours {}', 'Pours of shop/till.dart'),
      ('class A implements Till {}', 'Till of shop/till.dart'),
      ('class A implements Holder<int> {}', 'Holder of shop/till.dart'),
      ('class A implements Drawer {}', 'Drawer of shop/till.dart'),
      ('enum A implements Orders { a }', orders),
      ('typedef Any = Orders; class A implements Any {}', orders),
      ('class A implements Rings {}', 'Rings of stock/bell.dart'),
      ('class A implements Bell {}', 'Rings of stock/bell.dart'),
      ('class A implements Counting {}', 'Counting of old/counter.dart'),
      ('class A extends Counter {}', 'Counter of old/counter.dart'),
    ]) {
      expect(_standIns(source), [
        '$file declares A, a stand-in for $original (why)',
      ], reason: source);
    }
  });

  test('a stand-in is found behind other classes, each told once', () {
    expect(
      _standIns(
        'class A extends B {} class B with C {} mixin C implements Orders {}',
      ),
      [
        for (final name in ['A', 'B', 'C'])
          '$file declares $name, a stand-in for $orders (why)',
      ],
    );
  });

  test('what no holder takes its commands by may be stood in for, and so may '
      'a type of the same name', () {
    expect(
      _standIns(
        'class A implements Resets, Stock {} class B extends Stock {}'
        'class C implements D {} abstract class D {}',
      ),
      isEmpty,
    );
    expect(
      _offences(
        const StandInRule(
          _play,
          base: 'Holder',
          otherHolders: <String>{},
          pages: _oldPages,
          because: 'why',
        ),
        {
          'shop/till.dart':
              'class Orders {} class Till extends Holder implements Orders {}',
          'play/a.dart': 'class Orders {} class A implements Orders {}',
          'play/b.dart':
              "import '../shop/till.dart'; class B implements Orders {}",
        },
      ),
      ['play/b.dart declares B, a stand-in for $orders (why)'],
    );
  });
}

void _borrowedCodeTests() {
  test('a class that runs the code of another layer is caught at any '
      'distance, one that only implements it is not', () {
    expect(
      _offences(BorrowedCodeRule(_shop, from: _stock, because: 'why'), {
        'stock/till.dart':
            'class Till extends Drawer {} class Drawer {} mixin Lock {}',
        'shop/a.dart':
            "import '../stock/till.dart';"
            'class A extends Till {} class B extends A {}'
            'class C with Lock {} typedef Real = Drawer;'
            'class D extends Real {} class E implements Till {}'
            'class F extends G {} class G {}',
      }),
      [
        for (final (name, original) in [
          ('A', 'Till'),
          ('B', 'Till'),
          ('C', 'Lock'),
          ('D', 'Drawer'),
        ])
          'shop/a.dart declares $name, which runs the code of $original of '
              'stock/till.dart (why)',
      ],
    );
  });
}

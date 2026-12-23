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
  _namesRuleTests();
  _numbersRuleTests();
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

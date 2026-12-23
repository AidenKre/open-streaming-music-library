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

import 'dart:convert';
import 'dart:ui' as ui;

import 'package:file/memory.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'render_capture.dart';

const _folder = '/renders/out';

/// Flutter's test font: each letter is a square, here of 10 by 10.
const _squares = TextStyle(
  inherit: false,
  fontFamily: 'FlutterTest',
  fontSize: 10,
  textBaseline: TextBaseline.alphabetic,
  color: Colors.black,
);

Widget _text(String text) => Text(text, style: _squares);

Widget _at(Rect rect, Widget child) =>
    Positioned.fromRect(rect: rect, child: child);

Widget _button(String label, {bool enabled = true}) =>
    TextButton(onPressed: enabled ? () {} : null, child: _text(label));

Future<ui.Image> _picture(WidgetTester tester) async {
  final image = await tester.runAsync(() => createTestImage(width: 1));
  addTearDown(image!.dispose);
  return image;
}

/// Renders [page] at [size] and reads the list of places beside the picture.
Future<Map<String, dynamic>> _placesOf(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(400, 600),
  Future<void> Function(WidgetTester tester)? beforeCapture,
}) async {
  final files = MemoryFileSystem();
  final written = await captureRenders(
    tester,
    page: 'album',
    state: 'ready',
    builder: (context) => MaterialApp(home: Scaffold(body: page)),
    widths: [size.width],
    height: size.height,
    beforeCapture: beforeCapture,
    environment: const {renderDirVariable: _folder},
    fileSystem: files,
  );
  final list = files.file(written.single.replaceFirst('.png', '.json'));
  return jsonDecode(list.readAsStringSync()) as Map<String, dynamic>;
}

/// The names of the targets on [page], each given a row of its own.
Future<List<String>> _namesOf(WidgetTester tester, List<Widget> targets) async {
  final places = await _placesOf(
    tester,
    Column(
      children: [
        for (final target in targets)
          SizedBox(width: 300, height: 50, child: target),
      ],
    ),
  );
  return [
    for (final target in places['targets'] as List<dynamic>)
      (target as Map<String, dynamic>)['name'] as String,
  ];
}

void main() {
  _smallPageTests();
  _typefaceTests();
  _nameTests();
  _outOfSightTests();
  _hiddenTests();
  _writtenTests();
}

void _smallPageTests() {
  testWidgets('each part of a scrolled page is listed once, where it stands on '
      'the screen when the picture is taken', (tester) async {
    final scroll = ScrollController();
    final typed = TextEditingController(text: 'mira');
    addTearDown(scroll.dispose);
    addTearDown(typed.dispose);
    final cover = await _picture(tester);

    final places = await _placesOf(
      tester,
      SingleChildScrollView(
        controller: scroll,
        child: SizedBox(
          height: 1500,
          child: Stack(
            children: [
              _at(const Rect.fromLTWH(20, 20, 120, 50), _button('Shuffle')),
              _at(const Rect.fromLTWH(20, 120, 120, 50), _button('Play')),
              _at(const Rect.fromLTWH(160, 120, 120, 50), _button('Sort')),
              _at(
                const Rect.fromLTWH(20, 200, 300, 60),
                GestureDetector(
                  onTap: () {},
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [_text('Salt Line'), _text('3:21')],
                  ),
                ),
              ),
              _at(
                const Rect.fromLTWH(20, 280, 300, 50),
                Semantics(
                  label: 'Find music',
                  child: TextField(
                    controller: typed,
                    style: _squares,
                    decoration: null,
                  ),
                ),
              ),
              _at(
                const Rect.fromLTWH(20, 350, 100, 100),
                RawImage(image: cover),
              ),
              _at(const Rect.fromLTWH(20, 480, 60, 20), _text('Night Drive')),
            ],
          ),
        ),
      ),
      beforeCapture: (tester) async {
        scroll.jumpTo(100);
        await tester.pump();
      },
    );

    expect(places['width'], 400);
    expect(places['height'], 600);
    expect(
      places['targets'],
      unorderedEquals([
        {
          'name': 'button Play',
          'rect': [20, 20, 120, 50],
        },
        {
          'name': 'button Sort',
          'rect': [160, 20, 120, 50],
        },
        {
          'name': 'row Salt Line 3:21',
          'rect': [20, 100, 300, 60],
        },
        {
          'name': 'field Find music',
          'rect': [20, 180, 300, 50],
        },
      ]),
    );
    expect(places['covers'], [
      [20, 250, 100, 100],
    ]);
    expect(
      places['texts'],
      unorderedEquals([
        {
          'text': 'Play',
          'rect': [60, 40, 40, 10],
        },
        {
          'text': 'Sort',
          'rect': [200, 40, 40, 10],
        },
        {
          'text': 'Salt Line',
          'rect': [20, 100, 90, 10],
        },
        {
          'text': '3:21',
          'rect': [20, 110, 40, 10],
        },
        {
          'text': 'mira',
          'rect': [20, 180, 40, 10],
        },
        {
          'text': 'Night',
          'rect': [20, 380, 50, 10],
        },
        {
          'text': 'Drive',
          'rect': [20, 390, 50, 10],
        },
      ]),
    );
  });
}

void _typefaceTests() {
  testWidgets('the lines of a wrapped headline have the width of its letters '
      'in the typeface of its step', (tester) async {
    final places = await _placesOf(
      tester,
      Stack(
        children: [
          _at(
            const Rect.fromLTWH(20, 30, 100, 80),
            Text('NIGHT DRIVES', style: OsmlTokens.dark.type(.headingCompact)),
          ),
        ],
      ),
    );

    final lines = {
      for (final line in places['texts'] as List<dynamic>)
        (line as Map)['text'] as String: (line['rect'] as List).cast<num>(),
    };
    expect(lines.keys, unorderedEquals(['NIGHT', 'DRIVES']));
    expect(lines['NIGHT']![2], closeTo(54, 0.1));
    expect(lines['DRIVES']![2], closeTo(64.8, 0.1));
    expect(lines['DRIVES']![1] - lines['NIGHT']![1], closeTo(23.4, 1));
  });
}

void _nameTests() {
  testWidgets('a target is named by its role and its label', (tester) async {
    final names = await _namesOf(tester, [
      _button('Convert', enabled: false),
      Semantics(
        container: true,
        role: SemanticsRole.tab,
        selected: true,
        label: 'Albums',
        onTap: () {},
      ),
      Semantics(
        container: true,
        slider: true,
        label: 'Position',
        value: '1:48',
        increasedValue: '1:58',
        decreasedValue: '1:38',
        onIncrease: () {},
        onDecrease: () {},
      ),
      GestureDetector(onLongPress: () {}, child: _text('White Room')),
    ]);

    expect(
      names,
      unorderedEquals([
        'button Convert',
        'tab Albums',
        'seek Position',
        'row White Room',
      ]),
    );
  });
}

void _outOfSightTests() {
  testWidgets('a part cut by the edge of the screen has its whole rectangle, '
      'one beyond it is left out', (tester) async {
    final cover = await _picture(tester);

    final places = await _placesOf(
      tester,
      size: const Size(300, 400),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            for (final album in ['Salt', 'Glass', 'Tide', 'Road'])
              Semantics(
                container: true,
                button: true,
                label: album,
                onTap: () {},
                child: RawImage(image: cover, width: 100, height: 100),
              ),
          ],
        ),
      ),
    );

    expect(
      places['covers'],
      unorderedEquals([
        [0, 0, 100, 100],
        [110, 0, 100, 100],
        [220, 0, 100, 100],
      ]),
    );
    expect(
      places['targets'],
      unorderedEquals([
        {
          'name': 'button Salt',
          'rect': [0, 0, 100, 100],
        },
        {
          'name': 'button Glass',
          'rect': [110, 0, 100, 100],
        },
        {
          'name': 'button Tide',
          'rect': [220, 0, 100, 100],
        },
      ]),
    );
  });

  testWidgets('a part scrolled out of a list smaller than the screen is left '
      'out', (tester) async {
    final places = await _placesOf(
      tester,
      Stack(
        children: [
          _at(
            const Rect.fromLTWH(0, 100, 400, 100),
            SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final album in ['Salt', 'Glass', 'Tide'])
                    SizedBox(height: 80, child: _text(album)),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    expect(
      places['texts'],
      unorderedEquals([
        {
          'text': 'Salt',
          'rect': [0, 100, 40, 10],
        },
        {
          'text': 'Glass',
          'rect': [0, 180, 50, 10],
        },
      ]),
    );
  });

  testWidgets(
    'a title cut by an ellipsis has only the letters that are drawn',
    (tester) async {
      final places = await _placesOf(
        tester,
        Stack(
          children: [
            _at(
              const Rect.fromLTWH(20, 30, 60, 10),
              const Text(
                'Night Drive',
                style: _squares,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );

      expect(places['texts'], [
        {
          'text': 'Night',
          'rect': [20, 30, 60, 10],
        },
      ]);
    },
  );
}

void _hiddenTests() {
  testWidgets('a hidden tab adds nothing', (tester) async {
    final cover = await _picture(tester);

    final places = await _placesOf(
      tester,
      IndexedStack(
        index: 1,
        children: [
          Column(
            children: [
              _button('Home'),
              RawImage(image: cover, width: 100, height: 100),
            ],
          ),
          Align(alignment: Alignment.topLeft, child: _text('Library')),
        ],
      ),
    );

    expect(places['targets'], isEmpty);
    expect(places['covers'], isEmpty);
    expect(places['texts'], [
      {
        'text': 'Library',
        'rect': [0, 0, 70, 10],
      },
    ]);
  });

  testWidgets('a hidden part that keeps its size adds nothing', (tester) async {
    final cover = await _picture(tester);

    final places = await _placesOf(
      tester,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Visibility.maintain(
            visible: false,
            child: Column(
              children: [
                _text('Home'),
                RawImage(image: cover, width: 100, height: 100),
              ],
            ),
          ),
          _text('Library'),
        ],
      ),
    );

    expect(places['covers'], isEmpty);
    expect(places['texts'], [
      {
        'text': 'Library',
        'rect': [0, 110, 70, 10],
      },
    ]);
  });
}

void _writtenTests() {
  testWidgets('the list is written only when the picture is', (tester) async {
    final files = MemoryFileSystem();
    Future<void> render(Map<String, String> environment) => captureRenders(
      tester,
      page: 'album',
      state: 'ready',
      builder: (context) => _text('Album'),
      widths: const [400],
      environment: environment,
      fileSystem: files,
    );
    final list = files.file('$_folder/album_ready_400w_1x.json');

    await render(const {});
    expect(files.directory(_folder).existsSync(), isFalse);

    await render(const {renderDirVariable: _folder});
    expect(list.existsSync(), isTrue);
  });
}

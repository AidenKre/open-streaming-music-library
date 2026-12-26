import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/view/library_grid.dart';
import 'package:frontend/ui/design/pressable.dart';

import '../../../helpers/pressables.dart' show pressKey;
import 'library_page_stage.dart';

void main() {
  _columnTests();
  _lineTests();
  _lazyTests();
  _stateTests();
  _nearEndTests();
}

Finder _tile(String name) => find.byKey(ValueKey(name));

/// A tile that can have the focus, [height] pixels high.
Widget _box(String name, {double height = 100}) => Pressable(
  onTap: () {},
  builder: (_, _) => Semantics(
    label: name,
    child: SizedBox(width: double.infinity, height: height),
  ),
);

Future<void> _showGrid(
  WidgetTester tester,
  List<String> names, {
  LibraryTile tile = .cover,
  Size window = compactWindow,
  Widget Function(String name) box = _box,
  VoidCallback? onNearEnd,
}) => showLibrarySliver(
  tester,
  LibraryGrid(
    tile: tile,
    itemCount: names.length,
    keyOf: (index) => ValueKey(names[index]),
    itemBuilder: (index) => box(names[index]),
    onNearEnd: onNearEnd,
  ),
  window: window,
);

List<String> _tiles(int count) => [
  for (var number = 1; number <= count; number++) 'tile $number',
];

/// How many of the [_tiles] stand in the first line.
int _columns(WidgetTester tester) {
  final top = tester.getTopLeft(_tile('tile 1')).dy;
  return _tiles(12)
      .where((name) => _tile(name).evaluate().isNotEmpty)
      .where((name) => tester.getTopLeft(_tile(name)).dy == top)
      .length;
}

void _columnTests() {
  for (final (tile, width, columns) in const [
    (LibraryTile.cover, 390.0, 2),
    (LibraryTile.cover, 320.0, 2),
    (LibraryTile.cover, 560.0, 3),
    (LibraryTile.cover, 760.0, 4),
    (LibraryTile.cover, 1280.0, 7),
    (LibraryTile.artistCard, 1280.0, 3),
    (LibraryTile.artistCard, 1000.0, 2),
  ]) {
    testWidgets('$columns of ${tile.name} stand beside each other on a page of '
        '$width pixels', (tester) async {
      await _showGrid(tester, _tiles(12), tile: tile, window: Size(width, 800));

      expect(_columns(tester), columns);
      final last = tester.getRect(_tile('tile $columns'));
      expect(last.right, lessThanOrEqualTo(width));
      final next = tester.getRect(_tile('tile ${columns + 1}'));
      expect(next.left, tester.getRect(_tile('tile 1')).left);
      expect(next.top, greaterThanOrEqualTo(last.bottom));
    });
  }

  testWidgets('a card of an artist is 376 pixels wide where there is room for '
      'more, and starts where it is drawn', (tester) async {
    await _showGrid(tester, _tiles(4), tile: .artistCard, window: wideWindow);

    final [first, second, third] = [
      for (final name in _tiles(3)) tester.getRect(_tile(name)),
    ];
    expect([first.left, second.left, third.left], [48, 456, 864]);
    expect({first.width, second.width, third.width}, {376.0});
  });
}

void _lineTests() {
  testWidgets('the tiles of a line begin at the same height, and the next line '
      'begins below the highest of them', (tester) async {
    const heights = {'tile 1': 100.0, 'tile 2': 240.0, 'tile 3': 80.0};
    await _showGrid(
      tester,
      _tiles(3),
      box: (name) => _box(name, height: heights[name]!),
    );

    final [first, second, third] = [
      for (final name in _tiles(3)) tester.getRect(_tile(name)),
    ];
    expect(second.top, first.top);
    expect(third.top, greaterThanOrEqualTo(first.top + 240));
  });
}

void _lazyTests() {
  testWidgets('of 5,000 tiles only those near the window are built', (
    tester,
  ) async {
    for (final (tile, window) in const [
      (LibraryTile.cover, compactWindow),
      (LibraryTile.cover, wideWindow),
      (LibraryTile.artistCard, wideWindow),
    ]) {
      final built = <String>{};
      await _showGrid(
        tester,
        _tiles(5000),
        tile: tile,
        window: window,
        box: (name) {
          built.add(name);
          return _box(name);
        },
      );
      expect(built, contains('tile 1'));
      expect(built.length, lessThan(200), reason: '${tile.name} $window');
    }
  });
}

void _stateTests() {
  testWidgets('a tile keeps the focus when others come before it and when the '
      'number of columns changes', (tester) async {
    await _showGrid(tester, const ['a', 'b', 'c']);
    for (var presses = 0; presses < 2; presses++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
    }
    expect(focusedLabel(tester), 'b');

    // One moves it to the next line, two leave it in its column.
    for (final names in const [
      ['x', 'a', 'b', 'c'],
      ['y', 'x', 'a', 'b', 'c'],
    ]) {
      await _showGrid(tester, names);
      expect(focusedLabel(tester), 'b', reason: '$names');
    }

    await _showGrid(tester, const [
      'y',
      'x',
      'a',
      'b',
      'c',
    ], window: const Size(560, 844));
    expect(focusedLabel(tester), 'b');
  });
}

void _nearEndTests() {
  testWidgets('more tiles are asked for each time more came, also on a window '
      'so wide that they stay in the same few lines', (tester) async {
    var asked = 0;
    Future<void> show(int count) => _showGrid(
      tester,
      _tiles(count),
      window: const Size(5120, 1440),
      onNearEnd: () => asked++,
    );

    await show(50);
    expect(asked, 1);
    await show(100);
    expect(asked, 2);
    await show(100);
    expect(asked, 2);
  });

  testWidgets('more tiles are asked for once near the end, and once more when '
      'there are more', (tester) async {
    var asked = 0;
    Future<void> show(int count) =>
        _showGrid(tester, _tiles(count), onNearEnd: () => asked++);

    await show(60);
    expect(asked, 0, reason: 'at the top');
    for (final (count, times) in [(60, 1), (120, 2)]) {
      await show(count);
      await scrollLibraryToEnd(tester);
      expect(asked, times, reason: 'at the end of $count');
      // Neither another frame nor the way back asks again.
      await show(count);
      await scrollLibraryTo(tester, libraryScroll(tester).pixels - 40);
      await scrollLibraryToEnd(tester);
      expect(asked, times, reason: 'still at the end of $count');
    }
  });

  testWidgets('a list that ends in the window asks for more, but not while '
      'none may follow', (tester) async {
    var asked = 0;
    await _showGrid(tester, _tiles(3));
    expect(asked, 0);

    await _showGrid(tester, _tiles(3), onNearEnd: () => asked++);
    await tester.pump();
    expect(asked, 1);
  });
}

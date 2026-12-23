import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/scrollbar.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';

/// Where the approved player has its queue, with the scrollbar on the right.
const _queue = Rect.fromLTRB(540, 594, 1236, 794);

/// 200 pixels of it in sight make the thumb as long as the approved one.
const _queueLength = 416.67;

const _onThumb = Offset(1229, 640);
const _onTrack = Offset(1229, 760);

const _addedByYou = [
  ('Glass Harbour', 'Halcyon Pier', '3:47'),
  ('Static Bloom', 'The Quiet Engines', '5:03'),
  ('Tidewater', 'Lantern Coast', '3:29'),
  ('Quiet Machines', 'The Quiet Engines', '4:38'),
  ('Amber Lines', 'Oda Brink', '2:58'),
];
const _fromAlbum = [
  ('Second Sky', 'Mira Velde', '4:51'),
  ('Soft Moon', 'Mira Velde', '3:36'),
];

const _heading = SamplePage(
  words: [
    ('QUEUE', Offset(542, 569), .label, .firstInk),
    ('7 tracks  ·  28 min', Offset(640, 568), .detail, .textMuted),
  ],
);

/// The queue of the approved player, from its own top left corner.
final _tracks = SamplePage(
  covers: [
    for (var row = 0; row < 7; row++)
      Rect.fromLTWH(20, _topOfRow(row) - 2, 40, 40),
  ],
  words: [
    ('ADDED BY YOU (5)', const Offset(0, 10), .label, .firstInk),
    for (final (row, track) in _addedByYou.indexed) ..._wordsOf(track, row),
    (
      'FROM SALT AND SIGNAL · SHUFFLED (2)',
      const Offset(0, 282),
      .label,
      .secondInk,
    ),
    for (final (index, track) in _fromAlbum.indexed)
      ..._wordsOf(track, _addedByYou.length + index),
  ],
);

double _topOfRow(int row) =>
    row < _addedByYou.length ? 48 + row * 44 : 312 + (row - 5) * 44;

List<SampleWords> _wordsOf((String, String, String) track, int row) {
  final (title, artist, duration) = track;
  final top = _topOfRow(row);
  return [
    ('${row + 1}', Offset(0, top + 9), .body, .textMuted),
    (title, Offset(70, top), .body, .text),
    (artist, Offset(70, top + 19), .detail, .textMuted),
    (duration, Offset(606, top + 9), .body, .textMuted),
    ('x', Offset(666, top + 8), .body, .textMuted),
  ];
}

class _Player extends StatefulWidget {
  const _Player({required this.tokens, required this.cover});

  final OsmlTokens tokens;
  final ui.Image cover;

  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OsmlTheme(
    tokens: widget.tokens,
    child: Stack(
      children: [
        Positioned.fill(child: _heading.build(widget.tokens, widget.cover)),
        Positioned.fromRect(
          rect: _queue,
          child: OsmlScrollbar(
            controller: _controller,
            shownAtFirst: true,
            child: SingleChildScrollView(
              controller: _controller,
              padding: EdgeInsets.only(right: widget.tokens.space(.lg)),
              child: SizedBox(
                height: _queueLength,
                child: _tracks.build(widget.tokens, widget.cover),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// A state by name, and what a mouse does to bring the bar into it. What that
/// returns ends it.
typedef _State = ({
  String name,
  Future<AsyncCallback> Function(WidgetTester tester) enter,
});

final _states = <_State>[
  (name: 'resting', enter: (_) async => () async {}),
  (
    name: 'hovered',
    enter: (tester) async => (await _mouseAt(tester, _onTrack)).removePointer,
  ),
  (
    name: 'dragged',
    enter: (tester) async {
      final mouse = await _mouseAt(tester, _onThumb);
      await mouse.down(_onThumb);
      await mouse.moveBy(const Offset(0, 40));
      return () async {
        await mouse.up();
        await mouse.removePointer();
      };
    },
  ),
];

Future<TestGesture> _mouseAt(WidgetTester tester, Offset place) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: place);
  await mouse.moveTo(place);
  return mouse;
}

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the scrollbar beside the queue of the wide player, resting, '
        'hovered and dragged, in the $theme theme', (tester) async {
      final cover = sampleCover();
      for (final state in _states) {
        AsyncCallback? leave;
        await captureRenders(
          tester,
          page: 'scrollbar_$theme',
          state: state.name,
          widths: const [1280],
          height: 800,
          builder: (_) => _Player(tokens: tokens, cover: cover),
          beforeCapture: (tester) async {
            await tester.pumpAndSettle();
            leave = await state.enter(tester);
            await tester.pumpAndSettle();
          },
        );
        expect(tester.takeException(), isNull, reason: state.name);
        await leave!();
        await tester.pumpAndSettle();
      }
    });
  }
}

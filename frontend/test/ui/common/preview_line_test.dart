import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/ui/common/preview_line.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../helpers/app_fonts.dart';
import '../design/print_piece.dart';

const _name = 'Glass Harbour';
const _whole = Duration(seconds: 227);

PreviewState _state(
  PreviewStatus status, {
  int? seconds,
  Duration? length = _whole,
}) => PreviewState(
  source: const LibraryTrackPreview('a'),
  status: status,
  duration: length,
  position: seconds == null ? null : Duration(seconds: seconds),
);

/// What the line reported.
final _calls = <Object>[];

Future<void> _show(
  WidgetTester tester,
  PreviewState preview, {
  Duration? length = _whole,
  bool canPlay = true,
}) => pumpPiece(
  tester,
  SizedBox(
    width: 344,
    child: PreviewLine(
      name: _name,
      preview: preview,
      length: length,
      canPlay: canPlay,
      onPress: () => _calls.add('press'),
      onSeek: _calls.add,
    ),
  ),
  width: 344,
  tokens: plainInks,
);

List<String> _texts(WidgetTester tester) => [
  for (final line in linesOf(tester, find.byType(PreviewLine))) line.text,
];

List<String> _targets(WidgetTester tester) => [
  for (final target in targetsOf(tester, find.byType(PreviewLine))) target.name,
];

Slider _slider(WidgetTester tester) => tester.widget(find.byType(Slider));

void main() {
  setUpAll(loadAppFonts);
  setUp(_calls.clear);

  _drawnTests();
  _dragTests();
}

void _drawnTests() {
  testWidgets('a preview that plays can be paused, and shows its place in the '
      'whole', (tester) async {
    await _show(tester, _state(.playing, seconds: 91));
    expect(_targets(tester), contains('button Pause $_name'));
    expect(_texts(tester), contains('1:31 / 3:47'));
    expect(_slider(tester).value, closeTo(91 / 227, 0.001));
    expect(_slider(tester).enabled, isTrue);

    await _show(tester, _state(.loading));
    expect(_targets(tester), contains('button Pause $_name'));
    expect(_slider(tester).enabled, isFalse);
  });

  testWidgets('at rest it starts at 0:00, and without a length it tells no '
      'whole', (tester) async {
    await _show(tester, const PreviewState());
    expect(_targets(tester), contains('button Play $_name'));
    expect(_texts(tester), contains('0:00 / 3:47'));
    expect(_slider(tester).enabled, isFalse);

    await _show(tester, const PreviewState(), length: null);
    expect(_texts(tester).join(), isNot(contains('0:00')));

    await _show(
      tester,
      _state(.playing, seconds: 5, length: null),
      length: null,
    );
    expect(_texts(tester), contains('0:05'));
    expect(_slider(tester).enabled, isFalse);
  });

  testWidgets('it says why it cannot play, and one that cannot play takes no '
      'press', (tester) async {
    await _show(tester, _state(.needsConnection), canPlay: false);
    expect(_texts(tester), contains('Preview needs a connection'));
    await tester.tapAt(
      targetsOf(tester, find.byType(PreviewLine)).first.rect.center,
    );
    expect(_calls, isEmpty);

    await _show(tester, _state(.paused, seconds: 3));
    await tester.tapAt(
      targetsOf(tester, find.byType(PreviewLine)).first.rect.center,
    );
    expect(_calls, ['press']);
  });
}

void _dragTests() {
  Future<TestGesture> dragToMiddle(WidgetTester tester) async {
    final line = tester.getRect(find.byType(Slider));
    final drag = await tester.startGesture(
      Offset(line.left + 20, line.center.dy),
    );
    await drag.moveBy(const Offset(30, 0));
    await drag.moveTo(line.center);
    await tester.pump();
    return drag;
  }

  testWidgets('a drag moves the time and seeks once, when it is let go, though '
      'the preview goes on', (tester) async {
    await _show(tester, _state(.playing, seconds: 91));
    final drag = await dragToMiddle(tester);
    expect(_texts(tester), contains('1:53 / 3:47'));
    await _show(tester, _state(.playing, seconds: 92));
    expect(_texts(tester), contains('1:53 / 3:47'));
    expect(_calls, isEmpty);

    await drag.up();
    await tester.pump();
    expect(_calls, [const Duration(milliseconds: 113500)]);
    expect(_texts(tester), contains('1:32 / 3:47'));
  });

  testWidgets('a drag that ends because the preview lost its file leaves no '
      'dragged time behind', (tester) async {
    await _show(tester, _state(.playing, seconds: 91));
    final drag = await dragToMiddle(tester);
    await _show(tester, _state(.idle, length: null));
    expect(_texts(tester), contains('0:00 / 3:47'));
    await drag.up();
    await _show(tester, _state(.playing, seconds: 7));
    expect(_texts(tester), contains('0:07 / 3:47'));
    expect(_calls, isEmpty);
  });
}

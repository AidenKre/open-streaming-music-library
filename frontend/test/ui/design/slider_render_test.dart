import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/state_renders.dart';
import 'approved_places.dart';
import 'slider_rig.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// 1:48 of 4:12.
const _playing = 108 / 252;

String _percent(double value) => '${(value * 100).round()}%';

/// A line of an approved page: where its left end stands and how long it is.
typedef _DrawnLine = ({Offset start, double width, Widget part});

typedef _DrawnPage = ({
  String name,
  Size screen,
  bool isApprovedInLight,
  List<_DrawnLine> lines,
  Map<String, String> spoken,
});

final _approvedPages = <_DrawnPage>[
  for (final (screen, start, width) in [
    (_phone, const Offset(22, 470), 346.0),
    (_desktop, const Offset(540, 272), 676.0),
  ])
    (
      name: 'player',
      screen: screen,
      isApprovedInLight: true,
      lines: [
        (start: start, width: width, part: silentSlider('Position', _playing)),
      ],
      spoken: {'Position': '1:48 of 4:12'},
    ),
  for (final (screen, start, width) in [
    (_phone, const Offset(86, 585), 245.0),
    (_desktop, const Offset(1002, 399), 184.0),
  ])
    (
      name: 'volume',
      screen: screen,
      isApprovedInLight: false,
      lines: [
        (
          start: start,
          width: width,
          part: silentSlider('Volume', 0.7, valueInWords: _percent),
        ),
      ],
      spoken: {'Volume': '70%'},
    ),
  (
    name: 'downloads',
    screen: _phone,
    isApprovedInLight: false,
    lines: _downloads(x: 68, tops: [298, 376, 454], width: 306),
    spoken: _downloaded,
  ),
  (
    name: 'downloads',
    screen: _desktop,
    isApprovedInLight: false,
    lines: [
      ..._downloads(x: 102, tops: [284, 360, 436], width: 364.6),
      (
        start: const Offset(340, 766),
        width: 262,
        part: silentSlider('Position', _playing, look: .thin),
      ),
    ],
    spoken: {..._downloaded, 'Position': '1:48 of 4:12'},
  ),
];

const _downloaded = {
  'Hollow Season': '60%',
  'Orchard Rain': '90%',
  'Still Shore': '25%',
};

List<_DrawnLine> _downloads({
  required double x,
  required List<double> tops,
  required double width,
}) => [
  for (final (i, (title, value)) in const [
    ('Hollow Season', 0.6),
    ('Orchard Rain', 0.9),
    ('Still Shore', 0.25),
  ].indexed)
    (
      start: Offset(x, tops[i]),
      width: width,
      part: ProgressBar(label: title, value: value),
    ),
];

Widget _placed(_DrawnLine line) => Positioned(
  left: line.start.dx,
  top: line.start.dy,
  width: line.width,
  child: FractionalTranslation(
    translation: const Offset(0, -0.5),
    child: line.part,
  ),
);

/// Lines below each other, each beside its name, which is not spoken twice.
class _Sheet extends StatelessWidget {
  const _Sheet(this.lines);

  final Map<String, Widget> lines;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final style = osml.type(.label).copyWith(color: osml.color(.textMuted));

    return Padding(
      padding: EdgeInsets.all(osml.space(.lg)),
      child: Column(
        spacing: osml.space(.xs),
        children: [
          for (final MapEntry(key: name, value: line) in lines.entries)
            Row(
              children: [
                SizedBox(
                  width: 150,
                  child: ExcludeSemantics(child: Text(name, style: style)),
                ),
                Expanded(child: line),
              ],
            ),
        ],
      ),
    );
  }
}

const _values = {'0%': 0.0, '43%': 0.43, '100%': 1.0, 'unknown': null};

/// Both parts in every look at each of [_values].
Map<String, Widget> _everyValue() => {
  for (final look in LineLook.values) ...{
    for (final MapEntry(key: words, :value) in _values.entries)
      '${look.name} bar, $words': ProgressBar(
        label: '${look.name} bar, $words',
        value: value,
        look: look,
      ),
    for (final MapEntry(key: words, :value) in _values.entries)
      '${look.name} slider, $words': silentSlider(
        '${look.name} slider, $words',
        value,
        look: look,
      ),
  },
};

/// What a state is called, whether the sliders are enabled and the typed one is
/// focused in it, what a screen reader then hears of the typed one, and what
/// brings the page into it.
typedef _State = ({
  String name,
  bool isEnabled,
  bool isFocused,
  String spoken,
  EnterState enter,
});

final _states = <_State>[
  (
    name: 'resting',
    isEnabled: true,
    isFocused: false,
    spoken: '1:48 of 4:12',
    enter: enterWithoutInput,
  ),
  (
    name: 'dragged',
    isEnabled: true,
    isFocused: false,
    spoken: '2:56 of 4:12',
    enter: _dragEach,
  ),
  (
    name: 'focused',
    isEnabled: true,
    isFocused: true,
    spoken: '1:48 of 4:12',
    enter: enterByTab,
  ),
  (
    name: 'disabled',
    isEnabled: false,
    isFocused: false,
    spoken: '1:48 of 4:12',
    enter: enterWithoutInput,
  ),
];

/// Takes each slider to 70% with a finger of its own.
Future<AsyncCallback> _dragEach(WidgetTester tester) async {
  final fingers = <TestGesture>[];
  for (final slider in find.byType(Slider).evaluate()) {
    final line = tester.getRect(find.byWidget(slider.widget));
    final finger = await tester.startGesture(line.center);
    await finger.moveTo(line.centerLeft + Offset(line.width * 0.7, 0));
    fingers.add(finger);
  }
  return () async {
    for (final finger in fingers) {
      await finger.cancel();
    }
  };
}

void main() {
  setUpAll(loadAppFonts);

  _approvedPageTests();
  _valueTests();
  _stateTests();
}

void _approvedPageTests() {
  for (final page in _approvedPages) {
    final themes = approvedThemes(isApprovedInLight: page.isApprovedInLight);
    for (final MapEntry(key: theme, value: tokens) in themes.entries) {
      testWidgets('the lines of the ${page.name} page at ${page.screen.width} '
          'in the $theme theme', (tester) async {
        await captureRenders(
          tester,
          page: 'lines_${page.name}',
          state: theme,
          widths: [page.screen.width],
          height: page.screen.height,
          builder: (context) => osmlApp(
            tokens,
            Stack(children: [for (final line in page.lines) _placed(line)]),
          ),
          beforeCapture: (tester) async {
            await tester.pump();
            _expectSpoken(tester, page.spoken);
          },
        );
      });
    }
  }
}

/// Expects a page without an error, and [words] for the value of each label.
void _expectSpoken(WidgetTester tester, Map<String, String> words) {
  expect(tester.takeException(), isNull);
  for (final MapEntry(key: label, :value) in words.entries) {
    expect(spokenAs(label).value, value, reason: label);
  }
}

void _valueTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('bars and sliders empty, in the middle, full and unknown fit '
        'at both text sizes in the $theme theme', (tester) async {
      await captureRenders(
        tester,
        page: 'lines_values',
        state: theme,
        widths: [_phone.width],
        height: 1050,
        textScales: const [1, 1.3],
        builder: (context) => osmlApp(tokens, _Sheet(_everyValue())),
        beforeCapture: (tester) async {
          await tester.pump();

          _expectSpoken(tester, {
            'thin bar, 43%': '43%',
            'typed bar, unknown': '',
          });
        },
      );
    });
  }
}

void _stateTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    for (final state in _states) {
      testWidgets('a ${state.name} slider at both text sizes in the $theme '
          'theme', (tester) async {
        await captureState(
          tester,
          page: 'slider_$theme',
          state: state.name,
          enter: state.enter,
          builder: (context) => osmlApp(tokens, _everyLook(state)),
          expectInState: (_) {
            _expectSpoken(tester, {'typed': state.spoken});
            final flags = spokenAs('typed').flagsCollection;
            expect(flags.isEnabled == Tristate.isTrue, state.isEnabled);
            expect(isSliderFocused(), state.isFocused);
          },
        );
      });
    }
  }
}

/// A slider in each look, the typed one first, enabled as they are in [state].
Widget _everyLook(_State state) => _Sheet({
  for (final look in {LineLook.typed, ...LineLook.values})
    look.name: silentSlider(
      look.name,
      _playing,
      look: look,
      enabled: state.isEnabled,
    ),
});

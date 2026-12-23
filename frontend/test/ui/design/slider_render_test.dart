import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'slider_rig.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// 1:48 of 4:12.
const _playing = 108 / 252;

String _percent(double value) => '${(value * 100).round()}%';

Slider _slider(
  String label,
  double? value, {
  String Function(double value) valueInWords = positionInWords,
  LineLook look = LineLook.typed,
  bool enabled = true,
}) => Slider(
  label: label,
  value: value,
  valueInWords: valueInWords,
  step: 0.05,
  look: look,
  enabled: enabled,
  onChanging: (_) {},
  onChanged: (_) {},
  onCancelled: (_) {},
);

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
        (start: start, width: width, part: _slider('Position', _playing)),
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
          part: _slider('Volume', 0.7, valueInWords: _percent),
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
        part: _slider('Position', _playing, look: .thin),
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

/// [child] on the ground of [tokens], in an app that moves the focus by key.
Widget _onGround(OsmlTokens tokens, Widget child) => WidgetsApp(
  color: tokens.color(.background),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: OsmlTheme(
    tokens: tokens,
    child: ColoredBox(color: tokens.color(.background), child: child),
  ),
);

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

/// Both parts in both looks at each of [_values].
Map<String, Widget> _everyValue() => {
  for (final look in LineLook.values) ...{
    for (final MapEntry(key: words, :value) in _values.entries)
      '${look.name} bar, $words': ProgressBar(
        label: '${look.name} bar, $words',
        value: value,
        look: look,
      ),
    for (final MapEntry(key: words, :value) in _values.entries)
      '${look.name} slider, $words': _slider(
        '${look.name} slider, $words',
        value,
        look: look,
      ),
  },
};

/// What a state is called, whether the sliders are enabled and the typed one is
/// focused in it, what a screen reader then hears of the typed one, and what
/// brings the page into it. What that returns ends it.
typedef _State = ({
  String name,
  bool isEnabled,
  bool isFocused,
  String spoken,
  Future<AsyncCallback> Function(WidgetTester tester) enter,
});

final _states = <_State>[
  (
    name: 'resting',
    isEnabled: true,
    isFocused: false,
    spoken: '1:48 of 4:12',
    enter: (_) async => _nothing,
  ),
  (
    name: 'dragged',
    isEnabled: true,
    isFocused: false,
    spoken: '2:56 of 4:12',
    enter: _dragBoth,
  ),
  (
    name: 'focused',
    isEnabled: true,
    isFocused: true,
    spoken: '1:48 of 4:12',
    enter: (tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      return _nothing;
    },
  ),
  (
    name: 'disabled',
    isEnabled: false,
    isFocused: false,
    spoken: '1:48 of 4:12',
    enter: (_) async => _nothing,
  ),
];

Future<void> _nothing() async {}

/// Takes each of the two sliders to 70% with a finger of its own.
Future<AsyncCallback> _dragBoth(WidgetTester tester) async {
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
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      if (tokens == OsmlTokens.light && !page.isApprovedInLight) continue;
      testWidgets('the lines of the ${page.name} page at ${page.screen.width} '
          'in the $theme theme', (tester) async {
        await captureRenders(
          tester,
          page: 'lines_${page.name}',
          state: theme,
          widths: [page.screen.width],
          height: page.screen.height,
          builder: (context) => _onGround(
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
        textScales: const [1, 1.3],
        builder: (context) => _onGround(tokens, _Sheet(_everyValue())),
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
        for (final textScale in [1.0, 1.3]) {
          await _drawState(tester, state, 'slider_$theme', tokens, textScale);
        }
      });
    }
  }
}

/// Draws a typed and a thin slider in [state].
Future<void> _drawState(
  WidgetTester tester,
  _State state,
  String page,
  OsmlTokens tokens,
  double textScale,
) async {
  AsyncCallback leave = _nothing;
  await captureRenders(
    tester,
    page: page,
    state: state.name,
    widths: [_phone.width],
    textScales: [textScale],
    builder: (context) => _onGround(
      tokens,
      _Sheet({
        for (final look in [LineLook.typed, LineLook.thin])
          look.name: _slider(
            look.name,
            _playing,
            look: look,
            enabled: state.isEnabled,
          ),
      }),
    ),
    beforeCapture: (tester) async {
      await tester.pump();
      leave = await state.enter(tester);
      await tester.pump();

      _expectSpoken(tester, {'typed': state.spoken});
      final flags = spokenAs('typed').flagsCollection;
      expect(flags.isEnabled == Tristate.isTrue, state.isEnabled);
      expect(isSliderFocused(), state.isFocused);
    },
  );
  await leave();
}

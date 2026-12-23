import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/pressables.dart';

/// How the position in a track of 4:12 is spoken: '1:48 of 4:12'.
String positionInWords(double value) =>
    '${formatTrackDuration((value * 252).roundToDouble())} of 4:12';

/// A place on the line of a [SliderRig], to a pixel and a half of its 200.
Matcher aroundPart(double part) => closeTo(part, 0.0075);

/// The one part of the screen a screen reader finds under [label].
SemanticsData spokenAs(String label) =>
    find.semantics.byLabel(label).evaluate().single.getSemanticsData();

/// Whether the keyboard is on a slider.
bool isSliderFocused() {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused?.findAncestorWidgetOfExactType<Slider>() != null;
}

/// A slider that reports nothing.
Slider silentSlider(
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

/// A slider 200 pixels wide named 'Position', and all it reported, in order.
class SliderRig {
  SliderRig(this._tester);

  final WidgetTester _tester;

  /// 'changing 0.25', 'changed 0.25' or 'cancelled 0.50'.
  final reports = <String>[];

  /// The [reports] without those on the way.
  final ends = <String>[];

  void clearReports() {
    reports.clear();
    ends.clear();
  }

  Widget slider({
    double? value = 0.5,
    double step = 0.05,
    LineLook look = LineLook.typed,
    bool enabled = true,
  }) => SizedBox(
    width: 200,
    child: Slider(
      label: 'Position',
      value: value,
      valueInWords: positionInWords,
      step: step,
      look: look,
      enabled: enabled,
      onChanging: _report('changing', isEnd: false),
      onChanged: _report('changed'),
      onCancelled: _report('cancelled'),
    ),
  );

  ValueChanged<double> _report(String what, {bool isEnd = true}) => (value) {
    final report = '$what ${value.toStringAsFixed(2)}';
    reports.add(report);
    if (isEnd) ends.add(report);
  };

  /// Shows the slider in the middle of the screen, or changes the one shown.
  Future<void> show({
    double? value = 0.5,
    double step = 0.05,
    LineLook look = LineLook.typed,
    bool enabled = true,
  }) => showPressables(_tester, [
    slider(value: value, step: step, look: look, enabled: enabled),
  ]);

  Rect get target => _tester.getRect(find.byType(Slider));

  /// The place on the screen that is [part] of the way along the line.
  Offset at(double part) => target.centerLeft + Offset(target.width * part, 0);

  /// Puts a finger on the middle of the line and takes it to [part].
  Future<TestGesture> dragTo(double part) async {
    final finger = await _tester.startGesture(at(0.5));
    await finger.moveTo(at(part));
    await _tester.pump();
    return finger;
  }

  /// How far along the line the handle stands, null when there is none.
  Future<double?> handle() async {
    for (final ink in [OsmlColor.text, OsmlColor.tap]) {
      final bounds = await boundsOf(_tester, OsmlTokens.dark.color(ink));
      if (bounds != null) return (bounds.center.dx - target.left) / 200;
    }
    return null;
  }
}

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/round_button.dart';

import 'print_piece.dart';

typedef MakeButton =
    Widget Function({bool enabled, bool isBusy, VoidCallback? onTap});

/// One button of every kind by its name, each with the label 'Play next'.
final everyButton = <String, MakeButton>{
  for (final kind in ButtonKind.values)
    kind.name: ({enabled = true, isBusy = false, onTap}) => Button(
      label: 'Play next',
      kind: kind,
      enabled: enabled,
      isBusy: isBusy,
      onTap: onTap ?? () {},
    ),
  'sign only': ({enabled = true, isBusy = false, onTap}) => Button.signOnly(
    sign: .more,
    label: 'Play next',
    enabled: enabled,
    isBusy: isBusy,
    onTap: onTap ?? () {},
  ),
  'round': ({enabled = true, isBusy = false, onTap}) => RoundButton(
    sign: .playNext,
    label: 'Play next',
    enabled: enabled,
    isBusy: isBusy,
    onTap: onTap ?? () {},
  ),
};

/// The characters typed in [part] from left to right, without spaces, and the
/// rectangle around them from its top left corner. A text that is printed twice
/// is there once.
({String typed, Rect place}) lettersIn(WidgetTester tester, Finder part) {
  final places = <String, Rect>{};
  for (final (:text, :rect) in linesOf(tester, part)) {
    places[text] = places[text]?.expandToInclude(rect) ?? rect;
  }
  final fromLeft = places.entries.toList()
    ..sort((a, b) => a.value.left.compareTo(b.value.left));
  return (
    typed: fromLeft.map((line) => line.key).join().replaceAll(' ', ''),
    place: places.values.reduce((a, b) => a.expandToInclude(b)),
  );
}

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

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

/// The design's button with the label [label].
Finder buttonNamed(String label) =>
    find.byWidgetPredicate((part) => part is Button && part.label == label);

/// The frame or the slab of a button.
final buttonGround = find.byWidgetPredicate(
  (part) => part is Box || part is Slab,
);

/// The ink of the label of a button, or of the sign in its place, and of the
/// frame around it, null where there is none.
typedef ButtonInks = ({OsmlColor label, OsmlColor? frame});

/// The inks of a button of [kind].
({ButtonInks enabled, ButtonInks disabled}) buttonInks(ButtonKind kind) =>
    switch (kind) {
      .primary => (
        enabled: (label: .textInverse, frame: null),
        disabled: (label: .textMuted, frame: .border),
      ),
      .outlined => (
        enabled: (label: .text, frame: .borderStrong),
        disabled: (label: .textMuted, frame: .border),
      ),
      .firstInk => (
        enabled: (label: .firstInk, frame: .borderStrong),
        disabled: (label: .textMuted, frame: .border),
      ),
      .quiet => (
        enabled: (label: .textMuted, frame: .border),
        disabled: (label: .textDisabled, frame: .border),
      ),
      .destructive => (
        enabled: (label: .error, frame: .error),
        disabled: (label: .textMuted, frame: .border),
      ),
      .textOnly => (
        enabled: (label: .firstInk, frame: null),
        disabled: (label: .textMuted, frame: null),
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

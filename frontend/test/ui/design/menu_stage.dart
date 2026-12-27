import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';

import 'panel_stage.dart';

/// A button near the top left corner of a compact window.
const menuButton = Rect.fromLTWH(16, 166, 168, 44);

/// A [PanelStage] whose page opens menus. [answers] gets a 'closed' for each
/// one that has closed.
class MenuStage extends PanelStage {
  MenuStage(super.tester) : _tester = tester;

  final WidgetTester _tester;

  /// The labels of the items that were called, in that order.
  final called = <String>[];

  bool get isOpen => find.byType(Menu).evaluate().isNotEmpty;

  /// The paper of the open menu.
  Rect get paper => _tester.getRect(find.byType(Menu));

  /// An action that notes its calls, and then does what [then] says.
  MenuAction action(
    String label, {
    bool enabled = true,
    String? disabledBecause,
    VoidCallback? then,
  }) => MenuAction(
    sign: .info,
    label: label,
    enabled: enabled,
    disabledBecause: disabledBecause,
    onTap: () {
      called.add(label);
      then?.call();
    },
  );

  MenuChoice choice(String label, {bool isChosen = false}) => MenuChoice(
    label: label,
    isChosen: isChosen,
    onTap: () => called.add(label),
  );

  /// Opens a menu of [items] from the part [from] of the page.
  Future<void> openMenu(
    List<MenuItem> items, {
    Rect anchor = menuButton,
    MenuWidth width = .regular,
    String from = 'opener',
  }) => openMenuFrom(
    contextOf(from),
    anchor: anchor,
    builder: (_) => Menu(name: 'Night Drive', width: width, items: items),
  );

  Future<void> openMenuFrom(
    BuildContext context, {
    Rect anchor = menuButton,
    required WidgetBuilder builder,
  }) {
    unawaited(
      showMenu(
        context,
        anchor: anchor,
        builder: builder,
      ).then((_) => answers.add('closed')),
    );
    return _tester.pumpAndSettle();
  }

  /// Presses the item called [label] and waits for what follows.
  Future<void> press(String label) => pressAt(placeOf(label));

  /// The middle of the words of the item called [label].
  Offset placeOf(String label) => _tester.getCenter(find.text(label));

  /// Which item of [labels] has the keyboard focus, null when none has.
  String? focusedOf(List<String> labels) => labels
      .where(
        (label) => Focus.of(_tester.element(find.text(label))).hasPrimaryFocus,
      )
      .singleOrNull;
}

import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_app.dart';

/// A part that shows what is chosen and reports what a user chooses.
typedef MakeChooser =
    Widget Function(String? chosen, ValueChanged<String> onChosen);

/// Shows the part that [make] builds in the middle of an app and chooses what
/// it reports, as a page does. Returns all that it reports, in order.
Future<List<String>> showChooser(
  WidgetTester tester, {
  required String? chosen,
  required MakeChooser make,
}) async {
  final reports = <String>[];
  var shown = chosen;
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      Center(
        child: StatefulBuilder(
          builder: (_, setState) => make(
            shown,
            (value) => setState(() {
              reports.add(value);
              shown = value;
            }),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return reports;
}

/// The target a screen reader calls [label].
Finder targetNamed(String label) => find.bySemanticsLabel(label);

/// What a screen reader calls the thing that has the keyboard focus, null while
/// nothing has it.
String? focusedLabel(WidgetTester tester) => tester.semantics
    .simulatedAccessibilityTraversal()
    .where(
      (node) =>
          node.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue,
    )
    .singleOrNull
    ?.label;

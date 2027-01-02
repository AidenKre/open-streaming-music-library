import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// How large each ground with a colour of its own is in [part].
List<Size> tintsIn(WidgetTester tester, Finder part) {
  final grounds = find.descendant(
    of: part,
    matching: find.byWidgetPredicate(
      (widget) => switch (widget) {
        DecoratedBox(decoration: BoxDecoration(color: _?)) => true,
        _ => false,
      },
    ),
  );
  return [
    for (var i = 0; i < grounds.evaluate().length; i++)
      tester.getSize(grounds.at(i)),
  ];
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Types [query] into the page's one search field, lets the in-page search's
/// debounce (300 ms) pass on the test's virtual time, then settles the frames.
/// For a page with a single field that settles on its own; a test that
/// submits from the keyboard or holds the search open steps on its own.
Future<void> searchFor(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

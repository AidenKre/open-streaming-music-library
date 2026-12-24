import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'osml_app.dart';
import 'painted_pixels.dart';

/// A [TextField] with a caller that keeps what it is told and gives it back.
class KeptField extends StatefulWidget {
  const KeptField({
    super.key,
    this.text = '',
    this.reports,
    this.keep = _asTold,
    required this.field,
  });

  /// What it starts with.
  final String text;

  /// Gets every text the field reports.
  final List<String>? reports;

  /// What the caller makes of a text before it keeps it.
  final String Function(String text) keep;

  final TextField Function(String text, ValueChanged<String> onChanged) field;

  static String _asTold(String text) => text;

  @override
  State<KeptField> createState() => _KeptFieldState();
}

class _KeptFieldState extends State<KeptField> {
  late String _text = widget.text;

  @override
  Widget build(BuildContext context) => widget.field(_text, (text) {
    widget.reports?.add(text);
    setState(() => _text = widget.keep(text));
  });
}

/// Systems whose own text fields differ in how they look and what a press does.
const systemsOfFields = {
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.macOS,
};

const _page = ValueKey('page of fields');

/// Room round the fields of [showFields], where a press is outside of all.
const outsideFields = Offset(5, 5);

/// Shows [fields] below each other, each [width] wide, or puts them in the
/// place of the ones shown before.
Future<void> showFields(
  WidgetTester tester,
  List<Widget> fields, {
  OsmlTokens tokens = OsmlTokens.dark,
  double width = 358,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: _page,
      child: osmlApp(
        tokens,
        OsmlLayoutBuilder(
          builder: (_, _) => Padding(
            padding: const EdgeInsets.all(40),
            child: Column(
              crossAxisAlignment: .start,
              spacing: 40,
              children: [
                for (final field in fields)
                  SizedBox(width: width, child: field),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Shows [field] on a phone, 358 pixels wide and [top] pixels from the top of
/// the window, over an on-screen keyboard [keyboard] pixels high.
Future<void> showFieldOnPhone(
  WidgetTester tester,
  Widget field, {
  required double top,
  double keyboard = 0,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = phoneWindow
    ..viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      OsmlTokens.dark,
      OsmlLayoutBuilder(
        builder: (_, _) => Padding(
          padding: EdgeInsets.fromLTRB(16, top, 16, 0),
          child: Align(alignment: .topCenter, child: field),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Shows [field] in a list 300 pixels high, 200 pixels below its top, with
/// other content above and below the list. The answer scrolls it.
Future<ScrollController> showFieldInList(
  WidgetTester tester,
  Widget field,
) async {
  final scroll = ScrollController();
  addTearDown(scroll.dispose);
  await showFields(tester, [
    const SizedBox(height: 80),
    SizedBox(
      height: 300,
      child: ListView(
        controller: scroll,
        children: [
          const SizedBox(height: 200),
          field,
          const SizedBox(height: 3000),
        ],
      ),
    ),
  ]);
  return scroll;
}

/// The window of [showFieldOnPhone].
const phoneWindow = Size(390, 844);

/// What [showFields] has painted.
Future<PaintedPixels> fieldPixels(WidgetTester tester) async {
  // The focus arrives after the frame that asked for it.
  await tester.pump();
  return PaintedPixels.of(tester, find.byKey(_page));
}

EditableTextState _editingIn(WidgetTester tester, Finder field) => tester.state(
  find.descendant(of: field, matching: find.byType(EditableText)),
);

/// Lays out and paints what is typed in [field].
RenderEditable editableIn(WidgetTester tester, Finder field) =>
    _editingIn(tester, field).renderEditable;

/// What stands in [field] for the eye, also when that is not what was typed.
String shownIn(WidgetTester tester, Finder field) =>
    editableIn(tester, field).plainText;

TextSelection selectionIn(WidgetTester tester, Finder field) =>
    _editingIn(tester, field).textEditingValue.selection;

/// The part of [field] that an input method still composes.
TextRange composingIn(WidgetTester tester, Finder field) =>
    _editingIn(tester, field).textEditingValue.composing;

/// How many letters stand before the caret of [field], which selects nothing.
int caretIn(WidgetTester tester, Finder field) {
  final selection = selectionIn(tester, field);
  expect(selection.isCollapsed, isTrue, reason: '$selection');
  return selection.extentOffset;
}

/// Where the letter at [index] of what is typed in [field] is on the screen.
Rect letterIn(WidgetTester tester, Finder field, int index) {
  final editable = editableIn(tester, field);
  final box = editable
      .getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + 1),
      )
      .single;
  return box.toRect().shift(editable.localToGlobal(Offset.zero));
}

/// The first text in [field] that is not typed and reads [words].
Finder wordsIn(Finder field, String words) => find
    .descendant(of: field, matching: find.text(words, findRichText: true))
    .first;

/// The clear button of [field].
Finder clearIn(Finder field) =>
    find.descendant(of: field, matching: find.byType(Pressable));

/// Types [letters] on the keyboard at the caret of the focused [field].
Future<void> typeIn(WidgetTester tester, Finder field, String letters) async {
  final value = _editingIn(tester, field).textEditingValue;
  tester.testTextInput.updateEditingValue(
    value.replaced(value.selection, letters),
  );
  await tester.pump();
}

/// Has an input method compose [text], in the place of all that the focused
/// field holds.
Future<void> composeText(WidgetTester tester, String text) async {
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: TextRange(start: 0, end: text.length),
    ),
  );
  await tester.pump();
}

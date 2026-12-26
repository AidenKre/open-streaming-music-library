import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';

const _atLeast8 = 'At least 8 characters.';
const _noServer = 'No server answers at this address. Check it and try again.';

final _field = named('field');

TextField _textField({
  Key key = const ValueKey('field'),
  String? label,
  String? hint = 'Search music',
  String text = '',
  String? helper,
  String? error,
  TextFieldSize size = TextFieldSize.regular,
  OsmlSign? sign,
  String? note,
  bool hasClearButton = false,
  bool hintIsContent = false,
}) => TextField(
  key: key,
  label: label,
  hint: hint,
  text: text,
  onChanged: (_) {},
  helper: helper,
  error: error,
  size: size,
  sign: sign,
  note: note,
  hasClearButton: hasClearButton,
  hintIsContent: hintIsContent,
);

void main() {
  setUpAll(loadAppFonts);

  _sizeTests();
  _scaleTests();
  _noteTests();
  _framedClearButtonNoteTests();
  _frameTests();
  _helperTests();
  _contentHintTests();
  _patchTests();
  _caretTests();
  _caretShapeTests();
  _draggedCaretTests();
  _blinkTests();
  _coveredFieldTests();
  _screenReaderTests();
}

void _setScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void _sizeTests() {
  testWidgets('a field is as high as its size says, empty or not, and only the '
      'large one is higher in a wide layout', (tester) async {
    for (final width in [390.0, 1280.0]) {
      _setScreen(tester, Size(width, 800));
      for (final size in TextFieldSize.values) {
        final height = switch (size) {
          .low => 38.0,
          .regular => 44.0,
          .tall => 48.0,
          .large => width == 390 ? 46.0 : 50.0,
        };
        for (final text in ['', 'mira']) {
          await showFields(tester, width: 300, [
            _textField(
              size: size,
              text: text,
              sign: OsmlSign.search,
              hasClearButton: true,
            ),
          ]);
          expect(
            tester.getSize(_field),
            Size(300, height),
            reason: '${size.name} at $width with "$text"',
          );
        }
      }
    }
  });

  testWidgets('what is typed in a large field is larger than its hint, more so '
      'in a wide layout', (tester) async {
    final typed = <double>[];
    for (final width in [390.0, 1280.0]) {
      _setScreen(tester, Size(width, 800));
      await showFields(tester, width: 300, [_textField(size: .large)]);
      final hint = tester.getSize(wordsIn(_field, 'Search music')).height;
      await showFields(tester, width: 300, [
        _textField(size: .large, text: 'mira'),
      ]);
      typed.add(letterIn(tester, _field, 0).height);
      expect(typed.last, greaterThan(hint));
    }
    expect(typed.last, greaterThan(typed.first));
  });
}

void _scaleTests() {
  for (final size in TextFieldSize.values) {
    testWidgets('a ${size.name} field grows with the text up to 130% and cuts '
        'nothing off', (tester) async {
      final typedHeights = <double, double>{};
      for (final scale in [1.0, 1.3, 2.0]) {
        setTextScale(tester, scale);
        await showFields(tester, width: 300, [
          _textField(
            label: 'Server',
            text: 'mira',
            error: _noServer,
            size: size,
            sign: OsmlSign.search,
            hasClearButton: true,
          ),
        ]);
        expect(tester.takeException(), isNull);

        final box = tester.getRect(_field).inflate(0.1);
        final label = tester.getRect(wordsIn(_field, 'SERVER'));
        final error = tester.getRect(wordsIn(_field, _noServer));
        final clear = tester.getRect(clearIn(_field));
        final typed = editableIn(tester, _field);
        final line = typed.localToGlobal(Offset.zero) & typed.size;
        typedHeights[scale] = typed.preferredLineHeight;

        for (final part in [label, line, clear, error]) {
          expect(box.expandToInclude(part), box, reason: 'at $scale');
        }
        expect(
          line.height,
          greaterThanOrEqualTo(typed.preferredLineHeight - 0.1),
        );
        expect(label.bottom, lessThanOrEqualTo(line.top));
        expect(line.right, lessThanOrEqualTo(clear.left + 0.1));
        expect(
          error.top,
          greaterThanOrEqualTo(max(line.bottom, clear.bottom) - 0.1),
        );
        // Two lines or more: 58 letters have no room in one.
        expect(error.height, greaterThan(30));
      }
      expect(typedHeights[1.3], closeTo(typedHeights[1.0]! * 1.3, 1.5));
      expect(typedHeights[2.0], typedHeights[1.3]);
    });
  }

  testWidgets('a hint that is too long stays on its line and in the frame', (
    tester,
  ) async {
    setTextScale(tester, 1.3);
    const hint = 'Search artists, albums, tracks';
    await showFields(tester, width: 200, [
      _textField(hint: hint, sign: OsmlSign.search),
    ]);

    final box = tester.getRect(_field).inflate(0.1);
    final shown = tester.getRect(wordsIn(_field, hint));
    expect(box.expandToInclude(shown), box);
    expect(shown.height, lessThan(30));
    expect(tester.takeException(), isNull);
  });
}

void _noteTests() {
  testWidgets('the note stands clear of the typed text and is left out from '
      'where that needs its room', (tester) async {
    const note = '56 tracks';
    for (final size in [TextFieldSize.regular, TextFieldSize.large]) {
      final shownAt = <int>[];
      for (var letters = 0; letters <= 40; letters++) {
        await showFields(tester, [
          _textField(
            text: 'm' * letters,
            size: size,
            sign: OsmlSign.search,
            note: note,
            hasClearButton: true,
          ),
        ]);
        final reason = '${size.name}, $letters letters';
        expect(tester.takeException(), isNull, reason: reason);
        if (letters > 0) {
          final typed = editableIn(tester, _field);
          expect(
            typed.localToGlobal(typed.size.topRight(Offset.zero)).dx,
            lessThanOrEqualTo(tester.getRect(clearIn(_field)).left + 0.1),
            reason: reason,
          );
        }
        final shown = find.descendant(
          of: _field,
          matching: find.text(note, findRichText: true),
        );
        if (shown.evaluate().isEmpty) continue;

        shownAt.add(letters);
        final place = tester.getRect(wordsIn(_field, note));
        if (letters == 0) continue;
        expect(
          letterIn(tester, _field, letters - 1).right,
          lessThanOrEqualTo(place.left + 0.1),
          reason: reason,
        );
        expect(
          place.right,
          lessThanOrEqualTo(tester.getRect(clearIn(_field)).left + 0.1),
          reason: reason,
        );
      }
      // There for a short text, and away for good from some length on.
      expect(shownAt, containsAllInOrder([0, 1, 4]), reason: size.name);
      expect(shownAt, List.generate(shownAt.length, (letters) => letters));
      expect(shownAt.last, lessThan(40));
    }
  });
}

void _framedClearButtonNoteTests() {
  testWidgets('the note of a wide page is gone before the typed text scrolls', (
    tester,
  ) async {
    _setScreen(tester, const Size(1280, 800));
    final shownAt = <int>[];
    for (var letters = 1; letters <= 40; letters++) {
      await showFields(tester, width: 600, [
        _textField(
          text: 'm' * letters,
          size: .large,
          note: '56 tracks',
          hasClearButton: true,
        ),
      ]);
      if (find.text('56 tracks', findRichText: true).evaluate().isEmpty) {
        continue;
      }
      shownAt.add(letters);
      final typed = editableIn(tester, _field);
      expect(
        letterIn(tester, _field, letters - 1).right,
        lessThanOrEqualTo(
          typed.localToGlobal(typed.size.topRight(Offset.zero)).dx + 0.1,
        ),
        reason: '$letters letters',
      );
    }
    expect(shownAt.first, 1);
    expect(shownAt.last, lessThan(40));
  });
}

/// Which of the inks that mean something the strongest pixel of [area] has;
/// null for the greys of the page.
OsmlColor? _inkIn(PaintedPixels pixels, Rect area, OsmlTokens tokens) {
  final ground = tokens.color(.background);
  List<double> from(Color color) => [
    color.r - ground.r,
    color.g - ground.g,
    color.b - ground.b,
  ];
  double likeness(List<double> a, List<double> b) {
    double product(List<double> a, List<double> b) =>
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    return product(a, b) / sqrt(product(a, a) * product(b, b));
  }

  var strongest = ground;
  for (final (at: _, :color) in pixels.pixelsIn(area)) {
    if (colourDistance(color, ground) > colourDistance(strongest, ground)) {
      strongest = color;
    }
  }
  expect(colourDistance(strongest, ground), greaterThan(0.06));

  const inks = [
    OsmlColor.firstInk,
    OsmlColor.error,
    OsmlColor.border,
    OsmlColor.borderStrong,
    OsmlColor.textMuted,
  ];
  final printed = from(strongest);
  final nearest = inks.reduce(
    (a, b) =>
        likeness(printed, from(tokens.color(a))) >=
            likeness(printed, from(tokens.color(b)))
        ? a
        : b,
  );
  return nearest == .firstInk || nearest == .error ? nearest : null;
}

/// The upper edge of the frame of a field without a label, with what is
/// printed on both sides of the line.
Rect _upperEdge(WidgetTester tester) {
  final box = tester.getRect(_field);
  return Rect.fromLTRB(box.left + 12, box.top - 5, box.right - 12, box.top + 5);
}

void _frameTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the frame shows the focus, an error and a search in the '
        '$theme theme', (tester) async {
      for (final (:name, :text, :sign, :error, :focused, :ink) in [
        (
          name: 'empty',
          text: '',
          sign: null,
          error: null,
          focused: false,
          ink: null,
        ),
        (
          name: 'filled',
          text: 'mira',
          sign: null,
          error: null,
          focused: false,
          ink: null,
        ),
        (
          name: 'focused',
          text: '',
          sign: null,
          error: null,
          focused: true,
          ink: OsmlColor.firstInk,
        ),
        (
          name: 'empty search',
          text: '',
          sign: OsmlSign.search,
          error: null,
          focused: false,
          ink: null,
        ),
        (
          name: 'search',
          text: 'mira',
          sign: OsmlSign.search,
          error: null,
          focused: false,
          ink: OsmlColor.firstInk,
        ),
        (
          name: 'in error',
          text: 'mira',
          sign: null,
          error: _noServer,
          focused: false,
          ink: OsmlColor.error,
        ),
        (
          name: 'in error with the focus',
          text: 'mira',
          sign: null,
          error: _noServer,
          focused: true,
          ink: OsmlColor.error,
        ),
      ]) {
        await showFields(tester, []);
        await showFields(tester, tokens: tokens, [
          _textField(text: text, sign: sign, error: error),
        ]);
        if (focused) await tester.showKeyboard(_field);

        final pixels = await fieldPixels(tester);
        expect(_inkIn(pixels, _upperEdge(tester), tokens), ink, reason: name);
      }
    });
  }

  testWidgets('the frame closes and its label is in the ink of the focus while '
      'the field has it', (tester) async {
    const tokens = OsmlTokens.dark;
    final ground = tokens.color(.background);

    /// The part of the width of [area] that has any ink.
    double closed(PaintedPixels pixels, Rect area) {
      final inked = {
        for (final (:at, :color) in pixels.pixelsIn(area))
          if (colourDistance(color, ground) > 0.12) at.dx,
      };
      return inked.length / (area.width * tester.view.devicePixelRatio);
    }

    await showFields(tester, [
      _textField(text: 'mira', sign: OsmlSign.search),
      _textField(key: const ValueKey('named'), label: 'Username'),
    ]);
    Future<PaintedPixels> focusOn(Finder field) async {
      await tester.showKeyboard(field);
      return fieldPixels(tester);
    }

    final label = tester.getRect(wordsIn(named('named'), 'USERNAME'));
    final edge = _upperEdge(tester);
    final searching = await focusOn(_field);
    final naming = await focusOn(named('named'));
    expect(closed(searching, edge), greaterThan(closed(naming, edge) + 0.15));
    expect(_inkIn(searching, label, tokens), isNull);
    expect(_inkIn(naming, label, tokens), OsmlColor.firstInk);
  });
}

void _helperTests() {
  testWidgets(
    'the helper stands in the muted ink below the frame, and an error '
    'takes its place',
    (tester) async {
      const tokens = OsmlTokens.dark;
      Future<Rect> placeOf(String line, {String? error}) async {
        await showFields(tester, [
          _textField(label: 'Password', helper: _atLeast8, error: error),
        ]);
        return tester.getRect(wordsIn(_field, line));
      }

      final helper = await placeOf(_atLeast8);
      // The regular frame is 44 pixels high, and the label stands above it.
      final label = tester.getRect(wordsIn(_field, 'PASSWORD'));
      expect(helper.top, closeTo(label.bottom + 7 + 44 + 6, 1));
      expect(_inkIn(await fieldPixels(tester), helper, tokens), isNull);

      final error = await placeOf('Too short.', error: 'Too short.');
      expect(error.topLeft, helper.topLeft);
      expect(_inkIn(await fieldPixels(tester), error, tokens), OsmlColor.error);
      expect(find.text(_atLeast8, findRichText: true), findsNothing);
    },
  );
}

void _patchTests() {
  testWidgets('a field stands on a patch while it has the focus, and a low or '
      'regular one with a label always', (tester) async {
    final ground = OsmlTokens.dark.color(.background);
    for (final (:size, :label, :atRest) in [
      (size: TextFieldSize.low, label: 'Title', atRest: true),
      (size: TextFieldSize.regular, label: 'Title', atRest: true),
      (size: TextFieldSize.regular, label: null, atRest: false),
      (size: TextFieldSize.tall, label: 'Title', atRest: false),
    ]) {
      await showFields(tester, []);
      await showFields(tester, [
        _textField(label: label, hint: 'Title', text: 'mira', size: size),
      ]);
      final box = tester.getRect(_field);
      // Empty paper beside the text.
      final paper = Rect.fromCenter(
        center: Offset(box.center.dx, box.bottom - 22),
        width: 60,
        height: 16,
      );
      Future<bool> hasPatch() async =>
          (await fieldPixels(tester)).inkOn(ground, paper) > 0.01;

      final reason = '${size.name}, label $label';
      expect(await hasPatch(), atRest, reason: reason);
      await tester.showKeyboard(_field);
      expect(await hasPatch(), isTrue, reason: reason);
    }
  });
}

void _caretTests() {
  testWidgets('the caret is a block after the text, and a letter behind it can '
      'still be read', (tester) async {
    const tokens = OsmlTokens.dark;
    await showFields(tester, [_textField(text: 'mama')]);
    final last = letterIn(tester, _field, 3);
    final after = Rect.fromLTWH(last.right, last.top, 24, last.height);
    Future<Rect?> block() async => (await fieldPixels(tester)).boundsOf(
      after,
      (color) => colourDistance(color, tokens.color(.text)) < 0.1,
    );
    expect(await block(), isNull);

    await tester.showKeyboard(_field);
    final caret = (await block())!;
    expect(caret.width, inInclusiveRange(last.width * 0.6, last.width * 1.4));
    expect(caret.height, greaterThan(12));

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(caretIn(tester, _field), 2);
    await _expectReadableOnCaret(tester, letterIn(tester, _field, 2));
  });

  testWidgets('the caret of an empty field leaves the first letter of the hint '
      'readable', (tester) async {
    await showFields(tester, [_textField()]);
    final hint = tester.getRect(wordsIn(_field, 'Search music'));
    await tester.showKeyboard(_field);
    await _expectReadableOnCaret(
      tester,
      Rect.fromLTWH(hint.left, hint.top, 8, hint.height),
    );
  });
}

/// Expects the block of the caret on [letter], and the letter to stand out
/// from it.
Future<void> _expectReadableOnCaret(WidgetTester tester, Rect letter) async {
  final pixels = await fieldPixels(tester);
  final area = letter.deflate(2);
  final colours = pixels.coloursIn(area);
  final contrast = [
    for (final a in colours)
      for (final b in colours) colourDistance(a, b),
  ].reduce(max);
  expect(contrast, greaterThan(0.4));
  // The letter alone leaves most of the paper free.
  expect(
    pixels.inkOn(OsmlTokens.dark.color(.background), area),
    greaterThan(0.45),
  );
}

/// Where the block of the caret is painted behind the last of [letters] typed
/// in [_field]; null while it is not shown.
Future<Rect?> _blockAfter(WidgetTester tester, int letters) async {
  final last = letterIn(tester, _field, letters - 1);
  return (await fieldPixels(tester)).boundsOf(
    Rect.fromLTWH(last.right, last.top - 8, 14, last.height + 16),
    (color) => colourDistance(color, OsmlTokens.dark.color(.text)) < 0.5,
  );
}

void _caretShapeTests() {
  testWidgets('the caret is as large as drawn, whole and in the same place on '
      'every system, also where the text scrolls', (tester) async {
    for (final (:size, :letters, :caret) in [
      (size: TextFieldSize.regular, letters: 4, caret: const Size(8, 24)),
      (size: TextFieldSize.regular, letters: 60, caret: const Size(8, 24)),
      (size: TextFieldSize.tall, letters: 4, caret: const Size(9, 22)),
    ]) {
      final blocks = <Rect>{};
      try {
        for (final system in systemsOfFields) {
          debugDefaultTargetPlatformOverride = system;
          await showFields(tester, []);
          await showFields(tester, [
            _textField(text: 'm' * letters, size: size),
          ]);
          await tester.showKeyboard(_field);
          await tester.pumpAndSettle();
          await pressKey(tester, LogicalKeyboardKey.end);
          blocks.add((await _blockAfter(tester, letters))!);
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      final reason = '${size.name}, $letters letters: $blocks';
      expect(blocks, hasLength(1), reason: reason);
      expect(blocks.single.width, closeTo(caret.width, 1.2), reason: reason);
      expect(blocks.single.height, closeTo(caret.height, 1.2), reason: reason);
      expect(
        blocks.single.center.dy,
        closeTo(tester.getRect(_field).center.dy, 0.7),
        reason: reason,
      );
    }
  });

  testWidgets('the edges of the caret are not straight', (tester) async {
    await showFields(tester, [_textField(text: 'mama')]);
    await tester.showKeyboard(_field);
    final block = (await _blockAfter(tester, 4))!;
    final pixels = await fieldPixels(tester);
    final edge = Rect.fromLTWH(block.left - 1, block.top + 3, 3, 18);
    expect({
      for (var y = edge.top; y < edge.bottom; y++)
        pixels
            .inkOn(
              OsmlTokens.dark.color(.panel),
              Rect.fromLTWH(edge.left, y, edge.width, 1),
            )
            .toStringAsFixed(2),
    }, hasLength(greaterThan(3)));
  });
}

void _draggedCaretTests() {
  testWidgets('the block is away while a finger drags the caret about, and '
      'stands where it was put afterwards', (tester) async {
    await showFields(tester, [_textField(text: 'mama')]);
    await tester.showKeyboard(_field);
    final letter = letterIn(tester, _field, 0).width;
    expect(await _blockAfter(tester, 4), isNotNull);

    void drag(FloatingCursorDragState state, Offset offset) => tester
        .state<EditableTextState>(find.byType(EditableText))
        .updateFloatingCursor(
          RawFloatingCursorPoint(state: state, offset: offset),
        );
    drag(.Start, Offset.zero);
    drag(.Update, Offset(-2.5 * letter, 0));
    expect(await _blockAfter(tester, 4), isNull);

    drag(.End, Offset.zero);
    await tester.pumpAndSettle();
    expect(caretIn(tester, _field), 2);
    await _expectReadableOnCaret(tester, letterIn(tester, _field, 2));
  });
}

void _blinkTests() {
  testWidgets('the caret is shown for two thirds of each second, and for its '
      'full time again after each edit and move', (tester) async {
    await showFields(tester, [_textField(text: 'mama')]);
    await tester.showKeyboard(_field);
    await tester.pump();
    Future<bool> isShownAfter(int milliseconds) async {
      await tester.pump(Duration(milliseconds: milliseconds));
      return await _blockAfter(tester, 4) != null;
    }

    expect(await isShownAfter(0), isTrue);
    expect(await isShownAfter(640), isTrue);
    expect(await isShownAfter(60), isFalse);
    expect(await isShownAfter(270), isFalse);
    expect(await isShownAfter(60), isTrue);

    expect(await isShownAfter(600), isTrue);
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(await isShownAfter(600), isTrue);
    await pressKey(tester, LogicalKeyboardKey.backspace);
    await typeIn(tester, _field, 'a');
    expect(await isShownAfter(600), isTrue);
    expect(await isShownAfter(100), isFalse);
  });
}

void _coveredFieldTests() {
  testWidgets('a field that another page covers from its first frame has its '
      'caret once that page is gone', (tester) async {
    PageRoute<void> page(Widget child) => PageRouteBuilder(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => child,
    );
    await showFields(tester, [
      SizedBox(
        height: 100,
        child: Navigator(
          onGenerateInitialRoutes: (_, _) => [
            page(Center(child: _textField(text: 'mama'))),
            page(const SizedBox.expand()),
          ],
        ),
      ),
    ]);
    expect(tester.takeException(), isNull);

    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    await tester.showKeyboard(_field);
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    await _expectReadableOnCaret(tester, letterIn(tester, _field, 2));
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader finds a text field by its label or else its '
      'hint, once, and the clear button', (tester) async {
    for (final (:field, :spoken) in [
      (
        field: _textField(label: 'Username', hint: null, text: 'mira'),
        spoken: ['Username'],
      ),
      (field: _textField(sign: OsmlSign.search), spoken: ['Search music']),
      (
        field: _textField(
          sign: OsmlSign.search,
          text: 'mira',
          hasClearButton: true,
        ),
        spoken: ['Search music', 'Clear'],
      ),
    ]) {
      await showFields(tester, [field]);
      expect(spokenLabels(tester), spoken);
      expect(
        spokenNode(spoken.first),
        isSemantics(
          isTextField: true,
          value: field.text,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
    }
    expect(spokenNode('Clear'), isSemantics(isButton: true));
  });

  testWidgets('a field says its hint after its label while it is empty, and '
      'its helper until there is an error', (tester) async {
    for (final (:text, :helper, :error, :spoken) in [
      (text: '', helper: null, error: null, spoken: 'Several genres'),
      (text: 'Rock', helper: null, error: null, spoken: ''),
      (text: 'Rock', helper: _atLeast8, error: null, spoken: _atLeast8),
      (
        text: '',
        helper: _atLeast8,
        error: null,
        spoken: 'Several genres\n$_atLeast8',
      ),
      (text: 'Rock', helper: _atLeast8, error: 'Too short.', spoken: ''),
    ]) {
      await showFields(tester, [
        _textField(
          label: 'Genre',
          hint: 'Several genres',
          text: text,
          helper: helper,
          error: error,
        ),
      ]);
      final reason = '"$text", $helper, $error';
      expect(
        spokenNode('Genre'),
        isSemantics(isTextField: true, hint: spoken),
        reason: reason,
      );
      expect(spokenLabels(tester), ['Genre', ?error], reason: reason);
    }

    await showFields(tester, [_textField()]);
    expect(spokenNode('Search music'), isSemantics(hint: ''));
  });

  testWidgets('an error is spoken when it appears', (tester) async {
    await showFields(tester, [_textField(text: 'mira')]);
    expect(find.semantics.byLabel(_noServer), findsNothing);

    await showFields(tester, [_textField(text: 'mira', error: _noServer)]);
    expect(spokenNode(_noServer), isSemantics(isLiveRegion: true));
    expect(spokenLabels(tester), ['Search music', _noServer]);
  });
}

void _contentHintTests() {
  testWidgets('a hint that stands for the value is shown whole in a fainter '
      'frame, which the focus closes without moving the page', (tester) async {
    const hint = 'Tracks have multiple genres: Electronic, Ambient, Folk';
    await showFields(tester, [
      _textField(label: 'Genre', hint: hint, hintIsContent: true),
    ]);
    final words = tester.getRect(wordsIn(_field, hint));
    expect(words.height, greaterThan(30));
    Box box() => tester.widget<Box>(
      find.descendant(of: _field, matching: find.byType(Box)),
    );
    final height = tester.getSize(_field).height;
    expect(
      (box().marks, box().color, box().filled),
      (FrameMarks.sparse, OsmlColor.border, false),
    );

    await tester.tap(_field);
    await tester.pump();
    expect((box().marks, box().color), (FrameMarks.closed, OsmlColor.firstInk));
    expect(tester.getSize(_field).height, height);

    await showFields(tester, [
      _textField(label: 'Genre', hint: hint, hintIsContent: true, text: 'Folk'),
    ]);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();
    expect(box().color, OsmlColor.borderStrong);
  });
}

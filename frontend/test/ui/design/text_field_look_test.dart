import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/text_fields.dart';
import '../../helpers/typed_parts.dart';

const _noServer = 'No server answers at this address. Check it and try again.';

final _field = named('field');

TextField _textField({
  Key key = const ValueKey('field'),
  String? label,
  String? hint = 'Search music',
  String text = '',
  String? error,
  TextFieldSize size = TextFieldSize.regular,
  OsmlSign? sign,
  String? note,
  bool hasClearButton = false,
}) => TextField(
  key: key,
  label: label,
  hint: hint,
  text: text,
  onChanged: (_) {},
  error: error,
  size: size,
  sign: sign,
  note: note,
  hasClearButton: hasClearButton,
);

void main() {
  setUpAll(loadAppFonts);

  _sizeTests();
  _scaleTests();
  _noteTests();
  _frameTests();
  _patchTests();
  _caretTests();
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
    for (final (width, heights) in [
      (
        390.0,
        {
          TextFieldSize.regular: 44,
          TextFieldSize.tall: 48,
          TextFieldSize.large: 46,
        },
      ),
      (
        1280.0,
        {
          TextFieldSize.regular: 44,
          TextFieldSize.tall: 48,
          TextFieldSize.large: 50,
        },
      ),
    ]) {
      _setScreen(tester, Size(width, 800));
      for (final MapEntry(key: size, value: height) in heights.entries) {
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
            Size(300, height.toDouble()),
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

void _patchTests() {
  testWidgets('a field stands on a patch while it has the focus, and a regular '
      'one with a label always', (tester) async {
    final ground = OsmlTokens.dark.color(.background);
    for (final (:size, :label, :atRest) in [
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
    final colours = (await fieldPixels(
      tester,
    )).coloursIn(letterIn(tester, _field, 2).deflate(2));
    final contrast = [
      for (final a in colours)
        for (final b in colours) colourDistance(a, b),
    ].reduce(max);
    expect(contrast, greaterThan(0.4));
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

  testWidgets('an error is spoken when it appears', (tester) async {
    await showFields(tester, [_textField(text: 'mira')]);
    expect(find.semantics.byLabel(_noServer), findsNothing);

    await showFields(tester, [_textField(text: 'mira', error: _noServer)]);
    expect(spokenNode(_noServer), isSemantics(isLiveRegion: true));
    expect(spokenLabels(tester), ['Search music', _noServer]);
  });
}

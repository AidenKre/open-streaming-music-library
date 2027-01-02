import 'package:flutter/widgets.dart';

import 'field_clear_button.dart';
import 'sign.dart';
import 'tokens.dart';
import 'typed_frame.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// What the sizes of a text field differ in, at the text scale 1.
class FieldMeasures {
  const FieldMeasures._({
    required this.height,
    required this.marksUnderLabel,
    required this.seedUnderLabel,
    this.hasPatchUnderLabel = false,
    this.underLabel = 7,
    this.typeSize,
    this.lineHeight = _bodyLineHeight,
    this.caret = const Size(9, 22),
    this.caretAmplitude = 0.5,
    this.caretGap = 2,
    this.signSize = .regular,
    this.signRoom = 46,
    this.clearButton = .sign,
    this.aroundClearButton = EdgeInsets.zero,
    this.roomAfterNote = 0,
  });

  /// For a form of many fields or a list, [height] pixels high.
  const FieldMeasures.regular({required double height})
    : this._(
        height: height,
        marksUnderLabel: .brokenLightly,
        seedUnderLabel: 3,
        hasPatchUnderLabel: true,
        caret: const Size(8, 24),
        caretAmplitude: 0.4,
      );

  static const tall = FieldMeasures._(
    height: 48,
    marksUnderLabel: .broken,
    seedUnderLabel: 30,
    underLabel: 5,
    caretGap: 4,
  );

  /// In a compact layout.
  static const large = FieldMeasures._(
    height: 46,
    marksUnderLabel: .broken,
    seedUnderLabel: 30,
    typeSize: .largeField,
    lineHeight: _largeLineHeight,
    caret: Size(8.4, 21),
    caretGap: 6,
    signSize: .large,
    signRoom: 62,
    clearButton: .word,
  );

  static const largeWide = FieldMeasures._(
    height: 50,
    marksUnderLabel: .broken,
    seedUnderLabel: 30,
    typeSize: .largeFieldOnWide,
    lineHeight: _largeLineHeight,
    caret: Size(10, 25),
    caretGap: 6,
    signSize: .large,
    signRoom: 62,
    clearButton: .framed,
    aroundClearButton: EdgeInsets.fromLTRB(0, 3, 6, 3),
    roomAfterNote: 30,
  );

  static const _bodyLineHeight = 1.55;
  static const _largeLineHeight = 1.3;

  /// Of the frame around one line.
  final double height;

  /// Those of the frame under a label, without the focus.
  final FrameMarks marksUnderLabel;

  /// Added to the length of the label, so that each field has its own frame.
  final int seedUnderLabel;

  /// Whether a field with a label stands on a patch also without the focus.
  final bool hasPatchUnderLabel;

  final double underLabel;

  /// Of what is typed; null for that of the body text.
  final OsmlTypeSize? typeSize;
  final double lineHeight;

  /// Of the hint and the note, which are in the size of the body text.
  double get untypedLineHeight => _bodyLineHeight;

  final Size caret;

  /// How far the edges of the caret wander.
  final double caretAmplitude;

  /// From the last letter to the caret after it.
  final double caretGap;

  final SignSize signSize;

  /// From the frame to the text after the sign, which stands in its middle.
  final double signRoom;

  final ClearButtonLook clearButton;
  final EdgeInsets aroundClearButton;

  /// Between the note and the clear button.
  final double roomAfterNote;
}

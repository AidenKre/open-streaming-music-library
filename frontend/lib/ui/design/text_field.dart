import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'block_caret.dart';
import 'box.dart';
import 'contrast.dart';
import 'field_clear_button.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'sign.dart';
import 'spaced_capitals.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_frame.dart';

/// From the frame to the text, on a side where nothing else stands.
const _roomAtSide = 16.0;

/// Between the text, with its caret, and the note.
const _roomBeforeNote = 12.0;

/// Above the label of a field.
const _overLabel = 1.0;

/// From the left of the frame to the first letter of the label.
const _besideLabel = 3.4;

/// From the frame to the line below it.
const _underFrame = 6.0;

const _selectionStrength = 0.4;

/// How large a [TextField] is drawn. Each is higher where the text scale or
/// several lines need it.
enum TextFieldSize {
  /// 38 pixels high, for the search in the head of a wide list. It is drawn as
  /// [regular] otherwise.
  low,

  /// 44 pixels high, for a form with many fields and for the search in a list.
  /// Under a label it stands on a patch of [OsmlColor.panel] also without the
  /// focus.
  regular,

  /// 48 pixels high, for a page of a few fields and little else.
  tall,

  /// For the search a whole page belongs to: 46 pixels high, and 50 in a wide
  /// layout. What is typed is larger than the hint, and the clear button has
  /// its word beside its sign.
  large,
}

/// A frame of typed characters to type in, with a block as its caret.
///
/// With the focus its frame is closed and in [OsmlColor.firstInk], as is the
/// label; without it the frame is broken and stands back, but in the same ink
/// around a text that has a [sign] before it.
///
/// A press anywhere in the frame gives it the focus, opens the keyboard and
/// puts the caret at the nearest letter: a mouse as it goes down, a finger as
/// it lifts, so that a page can be scrolled from here. A press outside takes
/// the focus away, but for that of a finger.
///
/// The text is selected by what each pointer is used to, on every system alike:
///
/// - A mouse selects as it is dragged, or pressed with Shift. Two presses
///   select a word and three the whole text. A right click opens the edit menu
///   at the pointer; a selection it is in stays, and elsewhere it puts the
///   caret there first.
/// - A long press or two taps of a finger select a word. It gets the edit menu
///   and, at the lower corner of its first and of its last letter, a handle in
///   [OsmlColor.firstInk] to drag. A long press beside the text puts the caret
///   there and opens the menu.
///
/// The edit menu is a row of what can be done of Cut, Copy, Paste and Select
/// all. It stands above the selection, or below it where it has no room above,
/// 8 pixels or more from the edges of the window. It closes with a press
/// outside of it, with Escape and as soon as something is typed. Copy leaves
/// the selection as it is, and Select all leaves the menu open.
///
/// A screen reader finds a text field named [label], or [hint] without one. It
/// says the [helper] with it, and the [hint] of an empty field with a [label].
/// It can select in the field, cut, copy and paste.
class TextField extends StatefulWidget {
  const TextField({
    super.key,
    this.label,
    this.hint,
    required this.text,
    required this.onChanged,
    this.helper,
    this.error,
    this.size = TextFieldSize.regular,
    this.enabled = true,
    this.isObscured = false,
    this.isMultiLine = false,
    this.keyboard = TextInputType.text,
    this.action = TextInputAction.done,
    this.onSubmit,
    this.inputFormatters = const [],
    this.autocorrect = true,
    this.autofillHints = const [],
    this.autofocus = false,
    this.focusNode,
    this.sign,
    this.note,
    this.hasClearButton = false,
    this.suggestions = const [],
  }) : assert(
         (label ?? hint ?? '') != '',
         'A field without a label is named by its hint.',
       ),
       assert(helper != '', 'A field without a helper has null.'),
       assert(error != '', 'A field in error says what is wrong.'),
       assert(
         !isMultiLine || (!isObscured && onSubmit == null),
         'In a field of several lines the action key starts a new line.',
       );

  /// What the field holds: 'Username'. It stands above the frame in capitals.
  final String? label;

  /// Stands in the frame while nothing is typed: 'Search music'.
  final String? hint;

  /// What stands in the field. The caller keeps it up to date from
  /// [onChanged]. A new one that differs from what is typed takes its place,
  /// with the caret at its end, and is not reported; any other rebuild leaves
  /// the text and the caret alone, also while an input method composes.
  final String text;

  /// Called once with the whole text for each change the user makes, with ''
  /// for a press on the clear button and with a chosen one of [suggestions].
  final ValueChanged<String> onChanged;

  /// What the text has to be, in a line below the frame: 'At least 8
  /// characters.' An [error] takes its place.
  final String? helper;

  /// What is wrong with the text, a sentence in a line below the frame, which
  /// is then in [OsmlColor.error]. A screen reader says it when it appears.
  final String? error;

  final TextFieldSize size;

  /// Whether it can be typed in. One that cannot takes no press and no focus,
  /// and has no clear button.
  final bool enabled;

  /// Whether each letter is drawn as '*', for a password. Nothing typed is
  /// corrected, suggested or learned then. A phone may show the last typed
  /// letter for a moment, as its system setting has it.
  final bool isObscured;

  /// Whether the text wraps and may hold line breaks. The field then has room
  /// for three lines and grows with its text, and [keyboard] and [action] are
  /// not used.
  final bool isMultiLine;

  final TextInputType keyboard;

  /// What the action key of the keyboard does: `next` gives the focus to the
  /// next field, `done` and `search` give it up. Enter does the same.
  final TextInputAction action;

  /// Called with the text after the action key has moved the focus.
  final ValueChanged<String>? onSubmit;

  /// Applied in order to what is typed or pasted, before it is reported. They
  /// do not touch [text].
  final List<TextInputFormatter> inputFormatters;

  /// Whether the keyboard may correct words, suggest them and turn quotes and
  /// dashes into printed ones. Off for a name or an address.
  final bool autocorrect;

  /// What a password manager may fill in, of [AutofillHints]. It leaves a field
  /// without any alone.
  final List<String> autofillHints;

  final bool autofocus;

  /// For a caller that moves the focus itself, and disposes this. Without one
  /// the field has its own.
  final FocusNode? focusNode;

  /// Stands before the text.
  final OsmlSign? sign;

  /// A few words at the right, before the clear button: '56 tracks'. It is left
  /// out while the text needs its room.
  final String? note;

  /// Whether a button at the right empties the field while something is typed.
  /// It leaves the focus where it is, and Tab passes it by. A screen reader
  /// calls it 'Clear'.
  final bool hasClearButton;

  /// What the user may be about to type, no two the same: names that begin with
  /// [text]. They are not used where [isMultiLine].
  ///
  /// They stand in a list over the page, below the frame and as wide, or above
  /// it where they have no room below and more above. It keeps clear of the
  /// on-screen keyboard, scrolls where it is too long, and stays at the frame
  /// when the page scrolls.
  ///
  /// The list opens once the user has typed or deleted something and there are
  /// any. It closes with a choice, Escape, a press outside of it and the field,
  /// and the loss of the focus, and then stays closed until something is typed
  /// again, whatever new ones are given.
  ///
  /// A press chooses one. So does Enter for the marked one: the arrows down and
  /// up mark the next and the one before, and go round at the ends. None is
  /// marked at first, and Enter is then the [action] key. The marked one stays
  /// marked for as long as it is among those given. The chosen one takes the
  /// place of the whole text, with the caret at its end.
  ///
  /// The focus stays in the field, and Tab passes the list by. A screen reader
  /// finds a button for each, the marked one selected, and says how many there
  /// are when that changes: '3 suggestions'.
  final List<String> suggestions;

  @override
  State<TextField> createState() => _TextFieldState();
}

/// What the sizes of a field differ in, at the text scale 1.
class _Measures {
  const _Measures({
    required this.height,
    required this.marksUnderLabel,
    required this.seedUnderLabel,
    this.hasPatchUnderLabel = false,
    this.underLabel = 7,
    this.typeSize,
    this.lineHeight = _lineHeight,
    this.caret = const Size(9, 22),
    this.caretAmplitude = 0.5,
    this.caretGap = 2,
    this.signSize = .regular,
    this.signRoom = 46,
    this.clearButton = .sign,
    this.aroundClearButton = EdgeInsets.zero,
    this.roomAfterNote = 0,
  });

  factory _Measures.of(TextFieldSize size, OsmlLayout layout) => switch (size) {
    .low || .regular => _Measures(
      height: size == .low ? 38 : 44,
      marksUnderLabel: .brokenLightly,
      seedUnderLabel: 3,
      hasPatchUnderLabel: true,
      caret: const Size(8, 24),
      caretAmplitude: 0.4,
    ),
    .tall => const _Measures(
      height: 48,
      marksUnderLabel: .broken,
      seedUnderLabel: 30,
      underLabel: 5,
      caretGap: 4,
    ),
    .large => layout.responsive(
      compact: const _Measures(
        height: 46,
        marksUnderLabel: .broken,
        seedUnderLabel: 30,
        typeSize: 20,
        lineHeight: 1.3,
        caret: Size(8.4, 21),
        caretGap: 6,
        signSize: .large,
        signRoom: 62,
        clearButton: .word,
      ),
      wide: const _Measures(
        height: 50,
        marksUnderLabel: .broken,
        seedUnderLabel: 30,
        typeSize: 24,
        lineHeight: 1.3,
        caret: Size(10, 25),
        caretGap: 6,
        signSize: .large,
        signRoom: 62,
        clearButton: .framed,
        aroundClearButton: EdgeInsets.fromLTRB(0, 3, 6, 3),
        roomAfterNote: 30,
      ),
    ),
  };

  /// What [lineHeight] is for a text in the size of [OsmlType.body].
  static const _lineHeight = 1.55;

  /// Of the frame around one line.
  final double height;

  /// Those of the frame under a label, without the focus.
  final FrameMarks marksUnderLabel;

  /// Added to the length of the label, so that each field has its own frame.
  final int seedUnderLabel;

  /// Whether a field with a label stands on a patch also without the focus.
  final bool hasPatchUnderLabel;

  final double underLabel;

  /// Of what is typed; null for that of [OsmlType.body].
  final double? typeSize;
  final double lineHeight;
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

class _TextFieldState extends State<TextField> {
  final _typing = GlobalKey<EditableTextState>();
  final _caret = BlockCaret();
  late final _controller = TextEditingController(text: widget.text);
  FocusNode? _ownFocusNode;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode());

  String get _name => widget.label ?? widget.hint!;

  bool get _isEmpty => _controller.text.isEmpty;

  bool get _canClear => widget.hasClearButton && widget.enabled && !_isEmpty;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_caret.startAgain);
  }

  @override
  void didUpdateWidget(TextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = widget.text;
    if (text != oldWidget.text && text != _controller.text) {
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _caret.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  void _clear() {
    _controller.clear();
    widget.onChanged('');
  }

  void _pressAt(Offset position) => _typing.currentState!
    ..renderEditable.selectPositionAt(from: position, cause: .tap)
    ..requestKeyboard();

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    // In one region with every other field, so that a press on the clear
    // button of one does not take the focus from another.
    child: TextFieldTapRegion(
      child: OsmlLayoutBuilder(
        builder: (context, layout) => ListenableBuilder(
          listenable: Listenable.merge([_focusNode, _controller]),
          builder: (context, _) =>
              _buildParts(context, _Measures.of(widget.size, layout)),
        ),
      ),
    ),
  );

  Widget _buildParts(BuildContext context, _Measures measures) {
    final osml = context.osml;
    final aside = osml.space(.xxs);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        if (widget.label case final label?)
          Padding(
            padding: .only(
              left: _besideLabel,
              top: _overLabel,
              bottom: measures.underLabel,
            ),
            child: ExcludeSemantics(
              child: SpacedCapitals(
                label,
                ink: _focusNode.hasFocus ? .firstInk : .textMuted,
              ),
            ),
          ),
        Semantics(
          container: true,
          label: _name,
          hint: _spokenHint,
          enabled: widget.enabled,
          onTap: widget.enabled
              ? () => _typing.currentState!.requestKeyboard()
              : null,
          child: _buildFrame(measures),
        ),
        if (widget.error ?? widget.helper case final line?)
          Padding(
            padding: .only(left: aside, top: _underFrame),
            child: _buildLine(osml, line, isError: widget.error != null),
          ),
      ],
    );
  }

  /// What a screen reader says after the name of the field.
  String? get _spokenHint {
    final parts = [
      if (widget.label != null && _isEmpty) ?widget.hint,
      if (widget.error == null) ?widget.helper,
    ];
    return parts.isEmpty ? null : parts.join('\n');
  }

  /// The [line] below the frame. A helper is spoken with the field instead.
  Widget _buildLine(OsmlTokens osml, String line, {required bool isError}) {
    final text = Text(
      line,
      style: osml
          .type(.detail)
          .copyWith(color: osml.color(isError ? .error : .textMuted)),
    );
    return isError
        ? Semantics(container: true, liveRegion: true, child: text)
        : ExcludeSemantics(child: text);
  }

  Widget _buildFrame(_Measures measures) {
    final hasFocus = _focusNode.hasFocus;
    final (marks, seed, hasPatch) = switch (widget.label) {
      _ when hasFocus => (FrameMarks.closed, 23, true),
      null => (FrameMarks.broken, 21, false),
      final label => (
        measures.marksUnderLabel,
        label.length + measures.seedUnderLabel,
        measures.hasPatchUnderLabel,
      ),
    };

    return Box(
      marks: marks,
      color: _frameInk,
      seed: seed,
      filled: hasPatch,
      cut: (seed: 14, amplitude: 0.8),
      child: Stack(
        children: [
          // Takes the presses beside the clear button.
          Positioned.fill(child: _buildPressArea()),
          Row(
            crossAxisAlignment: _crossAxisAlignment,
            children: [
              Expanded(child: _buildPressArea(child: _buildInside(measures))),
              if (_canClear)
                Container(
                  height: measures.height,
                  padding: measures.aroundClearButton,
                  // Out of reach of the Tab key.
                  child: ExcludeFocus(
                    child: FieldClearButton(
                      look: measures.clearButton,
                      onTap: _clear,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  CrossAxisAlignment get _crossAxisAlignment =>
      widget.isMultiLine ? .start : .center;

  OsmlColor get _frameInk {
    if (widget.error != null) return .error;
    if (!widget.enabled) return .border;
    final isSearching = widget.sign != null && !_isEmpty;
    return _focusNode.hasFocus || isSearching ? .firstInk : .borderStrong;
  }

  Widget _buildPressArea({Widget? child}) => MouseRegion(
    cursor: _cursor,
    child: GestureDetector(
      behavior: .opaque,
      excludeFromSemantics: true,
      onTapDown: widget.enabled
          ? (press) {
              if (press.kind == .mouse) _pressAt(press.globalPosition);
            }
          : null,
      onTapUp: widget.enabled
          ? (press) {
              if (press.kind != .mouse) _pressAt(press.globalPosition);
            }
          : null,
      child: child,
    ),
  );

  MouseCursor get _cursor =>
      widget.enabled ? SystemMouseCursors.text : SystemMouseCursors.basic;

  /// The sign, the text and the note.
  Widget _buildInside(_Measures measures) {
    final sign = widget.sign;
    final isActive = widget.enabled && (_focusNode.hasFocus || !_isEmpty);
    return Container(
      constraints: BoxConstraints(minHeight: measures.height),
      padding: .only(
        left: sign == null ? _roomAtSide : 0,
        right: _canClear ? 0 : _roomAtSide,
      ),
      child: Row(
        crossAxisAlignment: _crossAxisAlignment,
        children: [
          if (sign != null)
            Container(
              width: measures.signRoom,
              height: measures.height,
              padding: const .only(left: 2),
              alignment: .center,
              child: ExcludeSemantics(
                child: Sign(
                  sign,
                  label: _name,
                  size: measures.signSize,
                  ink: isActive ? .firstInk : .textMuted,
                ),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) =>
                  _buildTextAndNote(context, measures, constraints.maxWidth),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextAndNote(
    BuildContext context,
    _Measures measures,
    double room,
  ) {
    final osml = context.osml;
    final scaler = MediaQuery.textScalerOf(context);
    final untyped = osml
        .type(.body)
        .copyWith(
          height: _Measures._lineHeight,
          // Otherwise a higher line would move its letters down.
          leadingDistribution: .even,
          color: osml.color(.textMuted),
        );
    final typed = untyped.copyWith(
      fontSize: measures.typeSize,
      height: measures.lineHeight,
      color: osml.color(widget.enabled ? .text : .textMuted),
    );
    double widthOf(String text, TextStyle style) =>
        TextPainter.computeMaxIntrinsicWidth(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        );

    final note = widget.note;
    final roomAfterNote = _canClear ? measures.roomAfterNote : 0.0;
    final hasRoomForNote =
        note != null &&
        room >=
            (_isEmpty
                    ? widthOf(widget.hint ?? '', untyped)
                    : widthOf(_controller.text, typed)) +
                measures.caretGap +
                scaler.scale(measures.caret.width) +
                _roomBeforeNote +
                widthOf(note, untyped) +
                roomAfterNote;

    final line = scaler.scale(typed.fontSize!) * typed.height!;
    final text = _buildText(context, measures, untyped: untyped, typed: typed);
    return Row(
      crossAxisAlignment: _crossAxisAlignment,
      children: [
        Expanded(
          child: widget.isMultiLine
              // Its first line stands where that of a field of one line does.
              ? Padding(
                  padding: .symmetric(vertical: (measures.height - line) / 2),
                  child: text,
                )
              : text,
        ),
        if (hasRoomForNote)
          Padding(
            padding: .only(left: _roomBeforeNote, right: roomAfterNote),
            child: Semantics(
              container: true,
              child: Text(note, style: untyped),
            ),
          ),
      ],
    );
  }

  Widget _buildText(
    BuildContext context,
    _Measures measures, {
    required TextStyle untyped,
    required TextStyle typed,
  }) {
    final osml = context.osml;
    final scaler = MediaQuery.textScalerOf(context);
    final hint = widget.hint;
    final caret = Size(
      scaler.scale(measures.caret.width),
      scaler.scale(measures.caret.height),
    );
    _caret.update(
      print: _focusNode.hasFocus && TickerMode.valuesOf(context).enabled
          ? (
              size: caret,
              amplitude: measures.caretAmplitude,
              ink: osml.color(.text),
              paper: osml.color(.panel),
            )
          : null,
      hint: hint == null ? null : TextSpan(text: hint, style: untyped),
    );

    return Stack(
      alignment: widget.isMultiLine ? .topLeft : .centerLeft,
      children: [
        if (_isEmpty && hint != null)
          ExcludeSemantics(
            child: Text(
              hint,
              maxLines: widget.isMultiLine ? null : 1,
              overflow: widget.isMultiLine ? null : .ellipsis,
              style: untyped,
            ),
          ),
        ExcludeFocus(
          excluding: !widget.enabled,
          // The editable would cut the caret off where it is higher than the
          // line.
          child: ClipRect(
            clipper: const _RoomForCaret(),
            child: _buildTyped(context, measures, caret: caret, style: typed),
          ),
        ),
      ],
    );
  }

  Widget _buildTyped(
    BuildContext context,
    _Measures measures, {
    required Size caret,
    required TextStyle style,
  }) {
    // Not before now: under another page a field is built without this part.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _typing.currentState?.renderEditable.foregroundPainter = _caret,
    );

    final osml = context.osml;
    final isCorrected = widget.autocorrect && !widget.isObscured;
    return EditableText(
      key: _typing,
      controller: _controller,
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      readOnly: !widget.enabled,
      enableInteractiveSelection: widget.enabled,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmit,
      onTapOutside: (press) {
        if (press.kind != .touch) _focusNode.unfocus();
      },
      inputFormatters: widget.inputFormatters,
      keyboardAppearance: brightnessOf(osml.color(.background)),
      keyboardType: widget.isMultiLine ? .multiline : widget.keyboard,
      textInputAction: widget.isMultiLine ? .newline : widget.action,
      obscureText: widget.isObscured,
      obscuringCharacter: '*',
      autocorrect: isCorrected,
      enableSuggestions: isCorrected,
      smartDashesType: isCorrected ? .enabled : .disabled,
      smartQuotesType: isCorrected ? .enabled : .disabled,
      enableIMEPersonalizedLearning: !widget.isObscured,
      // An empty list would still offer the field to password managers.
      autofillHints: widget.autofillHints.isEmpty ? null : widget.autofillHints,
      maxLines: widget.isMultiLine ? null : 1,
      minLines: widget.isMultiLine ? 3 : null,
      style: style,
      // [_caret] prints it. The one a finger drags about gets its ink from
      // here all the same.
      cursorColor: osml.color(.text).withValues(alpha: 0),
      // Painted anew together with [_caret], which makes way for it.
      paintCursorAboveText: true,
      backgroundCursorColor: osml.color(.textMuted),
      cursorWidth: caret.width,
      cursorHeight: caret.height,
      cursorOffset: Offset(_isCaretAfterText ? measures.caretGap : 0, 0),
      selectionColor: osml
          .color(.firstInk)
          .withValues(alpha: _selectionStrength),
      // These differ between systems unless they are set.
      selectAllOnFocus: false,
      selectionHeightStyle: ui.BoxHeightStyle.max,
      selectionWidthStyle: ui.BoxWidthStyle.tight,
      mouseCursor: _cursor,
      rendererIgnoresPointer: true,
      clipBehavior: .none,
    );
  }

  bool get _isCaretAfterText =>
      !_isEmpty &&
      _controller.selection.extentOffset == _controller.text.length;
}

/// Lets the caret stand out of the typed text a little.
class _RoomForCaret extends CustomClipper<Rect> {
  const _RoomForCaret();

  @override
  Rect getClip(Size size) => (Offset.zero & size).inflate(2);

  @override
  bool shouldReclip(_RoomForCaret oldClipper) => false;
}

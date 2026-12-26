import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'block_caret.dart';
import 'box.dart';
import 'button.dart';
import 'contrast.dart';
import 'field_clear_button.dart';
import 'field_measures.dart';
import 'field_overlay.dart';
import 'field_press_area.dart';
import 'field_selection.dart';
import 'field_suggestions.dart';
import 'key_press.dart';
import 'layout.dart';
import 'muted_detail.dart';
import 'osml_theme.dart';
import 'selection_tools.dart';
import 'sign.dart';
import 'spaced_capitals.dart';
import 'suggestion_list.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_frame.dart';

// The measures here are from the approved drawing: see tokens.dart.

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

final _controls = FieldSelectionControls();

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
///   [OsmlColor.firstInk] to drag, which opens the menu again. A long press
///   beside the text puts the caret there and opens the menu.
///
/// The edit menu is a row of what can be done of Cut, Copy, Paste and Select
/// all. It stands above the selection, or below it where it has no room above,
/// 8 pixels or more from the edges of the window. It closes with a press
/// outside of it, with Escape and as soon as something is typed. Copy leaves
/// the selection as it is, and Select all leaves the menu open. It and the
/// handles are not shown while a scroll view around the field has what they
/// belong to out of sight.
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
    this.isReadOnly = false,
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
    this.hintIsContent = false,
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
  /// has no clear button, and has its frame and its text in fainter inks.
  final bool enabled;

  /// Whether it only shows its [text]. It then takes as little as one that is
  /// not [enabled], and is drawn like one that is. A text that is too long for
  /// one line wraps, and the field grows with it, unless it [isObscured].
  final bool isReadOnly;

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
  /// when the page scrolls. It is not shown while the frame is out of sight.
  ///
  /// The list opens once the user has typed or deleted something and there are
  /// any. It closes with a choice, Escape, a press outside of it and the frame,
  /// and the loss of the focus, and then stays closed until something is typed
  /// again, whatever new ones are given.
  ///
  /// A press chooses one. So does Enter for the marked one: the arrows down and
  /// up mark the next and the one before, and go round at the ends. None is
  /// marked at first, and Enter is then the [action] key. The marked one stays
  /// marked until something is typed again, or it is not among those given. The
  /// chosen one takes the place of the whole text, with the caret at its end.
  /// While an input method composes, all these keys are its own.
  ///
  /// The focus stays in the field, and Tab passes the list by. A screen reader
  /// finds a button for each, the marked one selected, and says how many there
  /// are when that changes: '3 suggestions'.
  final List<String> suggestions;

  /// Whether the [hint] stands for what the field holds, such as several values
  /// at once. It is then shown whole, and while nothing is typed and the field
  /// has no focus its frame is fainter and has no ground.
  final bool hintIsContent;

  @override
  State<TextField> createState() => _TextFieldState();
}

class _TextFieldState extends State<TextField> {
  final _typing = GlobalKey<EditableTextState>();
  final _caret = BlockCaret();
  late final _controller = TextEditingController(text: widget.text);
  late final _selection = FieldSelection(_typing, _controller);
  late final _suggestions = FieldSuggestions(onChosen: _choose);
  FocusNode? _ownFocusNode;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode());

  String get _name => widget.label ?? widget.hint!;

  FieldMeasures _measuresIn(OsmlLayout layout) => switch (widget.size) {
    .low => const .regular(height: 38),
    .regular => .regular(height: Button.leastSize.height),
    .tall => .tall,
    .large => layout.responsive(
      compact: FieldMeasures.large,
      wide: FieldMeasures.largeWide,
    ),
  };

  TextInputType get _keyboard => switch (widget.keyboard) {
    _ when widget.isMultiLine => .multiline,
    // Without a sign, an iPhone shows a keyboard that has no action key.
    .number => const .numberWithOptions(signed: true),
    final asked => asked,
  };

  bool get _isEmpty => _controller.text.isEmpty;

  bool get _isFaint => widget.hintIsContent && _isEmpty && !_focusNode.hasFocus;

  bool get _canType => widget.enabled && !widget.isReadOnly;

  bool get _wraps =>
      widget.isMultiLine || (widget.isReadOnly && !widget.isObscured);

  bool get _canClear => widget.hasClearButton && _canType && !_isEmpty;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_caret.startAgain);
    _giveSuggestions();
  }

  void _giveSuggestions() =>
      _suggestions.give(widget.isMultiLine ? const [] : widget.suggestions);

  @override
  void didUpdateWidget(TextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _giveSuggestions();
    final text = widget.text;
    if (text != oldWidget.text && text != _controller.text) _replaceText(text);
  }

  void _replaceText(String text) => _controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  @override
  void dispose() {
    _suggestions.dispose();
    _selection.dispose();
    _controller.dispose();
    _caret.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  void _clear() {
    _controller.clear();
    _report('');
  }

  void _choose(String suggestion) {
    _replaceText(suggestion);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _typing.currentState?.bringIntoView(_controller.selection.extent),
    );
    widget.onChanged(suggestion);
  }

  /// Reports a [text] that the user has typed or deleted something of.
  void _report(String text) {
    // A password manager and the clear button need no focus.
    if (_focusNode.hasFocus) _suggestions.openAfterTyping();
    widget.onChanged(text);
  }

  void _closeOverlays() {
    _selection.closeMenu();
    _suggestions.close();
  }

  void _focusMoved(bool hasFocus) {
    if (hasFocus) return;
    _selection.letGo();
    _suggestions.close();
  }

  KeyEventResult _keyPressed(FocusNode _, KeyEvent event) {
    // The input method has the keys until it is done.
    if (!_controller.value.composing.isCollapsed) return .ignored;
    if (_selection.isMenuOpen && event.isPressOf(.escape)) {
      _selection.closeMenu();
      return .handled;
    }
    return _suggestions.pressKey(event);
  }

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    // In one region with every other field, so that a press on the clear
    // button of one does not take the focus from another.
    child: TextFieldTapRegion(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: _focusMoved,
        onKeyEvent: _keyPressed,
        child: OsmlLayoutBuilder(
          builder: (context, layout) => ListenableBuilder(
            listenable: Listenable.merge([
              _focusNode,
              _controller,
              _selection,
              _suggestions,
            ]),
            builder: (context, _) => _buildParts(context, _measuresIn(layout)),
          ),
        ),
      ),
    ),
  );

  Widget _buildParts(BuildContext context, FieldMeasures measures) {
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
        TapRegion(
          groupId: this,
          onTapOutside: (_) => _closeOverlays(),
          child: Stack(
            fit: .passthrough,
            children: [
              Semantics(
                container: true,
                label: _name,
                hint: _spokenHint,
                enabled: widget.enabled,
                onTap: _canType
                    ? () => _typing.currentState!.requestKeyboard()
                    : null,
                child: _buildFrame(measures),
              ),
              ..._buildOverlays(),
            ],
          ),
        ),
        if (widget.error ?? widget.helper case final line?)
          Padding(
            padding: .only(left: aside, top: _underFrame),
            child: _buildLine(osml, line, isError: widget.error != null),
          ),
      ],
    );
  }

  List<Widget> _buildOverlays() => [
    if (_suggestions.open.isNotEmpty)
      Positioned.fill(
        key: const ValueKey(SuggestionList),
        child: FieldOverlay(
          region: this,
          builder: (_, place, _) => SuggestionList(_suggestions, frame: place),
        ),
      ),
    if (_selection.hasHandles || _selection.isMenuOpen)
      Positioned.fill(
        key: const ValueKey(SelectionTools),
        child: FieldOverlay(
          region: this,
          builder: (_, _, sight) => SelectionTools(_selection, sight: sight),
        ),
      ),
  ];

  /// What a screen reader says after the name of the field.
  String? get _spokenHint {
    final parts = [
      if (widget.label != null && _isEmpty) ?widget.hint,
      if (widget.error == null) ?widget.helper,
    ];
    return parts.isEmpty ? null : parts.join('\n');
  }

  /// The [line] below the frame. A helper is spoken with the field instead.
  Widget _buildLine(OsmlTokens osml, String line, {required bool isError}) =>
      isError
      ? Semantics(
          container: true,
          liveRegion: true,
          child: Text(
            line,
            style: osml.type(.detail).copyWith(color: osml.color(.error)),
          ),
        )
      : ExcludeSemantics(child: MutedDetail(line));

  Widget _buildFrame(FieldMeasures measures) {
    final hasFocus = _focusNode.hasFocus;
    final (marks, seed, hasPatch) = switch (widget.label) {
      _ when hasFocus => (FrameMarks.closed, 23, true),
      _ when _isFaint => (FrameMarks.sparse, 21, false),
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
    if (!widget.enabled || _isFaint) return .border;
    final isSearching = widget.sign != null && !_isEmpty;
    return _focusNode.hasFocus || isSearching ? .firstInk : .borderStrong;
  }

  Widget _buildPressArea({Widget? child}) =>
      FieldPressArea(selection: _selection, enabled: _canType, child: child);

  /// The sign, the text and the note.
  Widget _buildInside(FieldMeasures measures) {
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
    FieldMeasures measures,
    double room,
  ) {
    final osml = context.osml;
    final scaler = MediaQuery.textScalerOf(context);
    final untyped = osml
        .type(.body)
        .copyWith(
          height: measures.untypedLineHeight,
          // Otherwise a higher line would move its letters down.
          leadingDistribution: .even,
          color: osml.color(.textMuted),
        );
    final typeSize = measures.typeSize;
    final typed = untyped.copyWith(
      fontSize: typeSize == null ? null : osml.typeSize(typeSize),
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
          child: _wraps || widget.hintIsContent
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
    FieldMeasures measures, {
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

    final isHintWhole = widget.isMultiLine || widget.hintIsContent;
    return Stack(
      alignment: isHintWhole ? .topLeft : .centerLeft,
      children: [
        if (_isEmpty && hint != null)
          ExcludeSemantics(
            child: Text(
              hint,
              maxLines: isHintWhole ? null : 1,
              overflow: isHintWhole ? null : .ellipsis,
              style: untyped,
            ),
          ),
        ExcludeFocus(
          excluding: !_canType,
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
    FieldMeasures measures, {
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
      readOnly: !_canType,
      enableInteractiveSelection: _canType,
      onChanged: _report,
      onSelectionChanged: (_, cause) {
        if (cause == .keyboard) _selection.letGo();
      },
      selectionControls: _controls,
      scrollController: _selection.scroll,
      onSubmitted: widget.onSubmit,
      onTapOutside: (press) {
        if (press.kind != .touch) _focusNode.unfocus();
      },
      inputFormatters: widget.inputFormatters,
      keyboardAppearance: brightnessOf(osml.color(.background)),
      keyboardType: _keyboard,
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
      maxLines: _wraps ? null : 1,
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
      // That of the press area around it.
      mouseCursor: MouseCursor.defer,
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

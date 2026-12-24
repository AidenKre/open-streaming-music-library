import 'dart:async';
import 'dart:ui' show clampDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What the edit menu of a field can do, in the order it offers it.
enum FieldEdit {
  cut('Cut'),
  copy('Copy'),
  paste('Paste'),
  selectAll('Select all');

  const FieldEdit(this.label);

  final String label;
}

/// An end of a selection, by where it stands in the text.
enum SelectionEnd { first, last }

/// For the [EditableText] of a [FieldSelection]. It draws no handles; with it
/// a screen reader can cut, copy and paste.
class FieldSelectionControls extends EmptyTextSelectionControls
    with TextSelectionHandleControls {}

/// What is selected in a field, by what each pointer does, and whether its edit
/// menu is open. All places are places in the window.
class FieldSelection extends ChangeNotifier {
  /// [_typing] is the key of the [EditableText] that has [_controller].
  FieldSelection(this._typing, this._controller) : _text = _controller.text {
    _controller.addListener(_letGoOfNewText);
  }

  final GlobalKey<EditableTextState> _typing;
  final TextEditingController _controller;

  String _text;
  bool _isByFinger = false;
  bool _isMenuOpen = false;
  Offset? _pointer;

  /// What the last two presses of a mouse selected, by where it stands in the
  /// text: that may scroll while the mouse is dragged on from there.
  TextRange? _pressedWord;

  /// For the [EditableText].
  final scroll = ScrollController();

  /// Tells when Paste comes to be offered or not, and when the text scrolls in
  /// the field. All else is told by this and by the controller of the text.
  Listenable get surroundings =>
      Listenable.merge([scroll, _editing.clipboardStatus]);

  EditableTextState get _editing => _typing.currentState!;

  RenderEditable get _editable => _editing.renderEditable;

  TextSelection get _selection => _controller.selection;

  bool get hasHandles => _isByFinger && !_selection.isCollapsed;

  /// Also while there is nothing to offer in it.
  bool get isMenuOpen => _isMenuOpen;

  /// Where a right click has opened the edit menu, null for one that belongs to
  /// the selection.
  Offset? get pointer => _pointer;

  /// What can be done now.
  List<FieldEdit> get offered => [
    for (final edit in FieldEdit.values)
      if (switch (edit) {
        .cut => _editing.cutEnabled,
        .copy => _editing.copyEnabled,
        .paste => _editing.pasteEnabled,
        .selectAll =>
          _selection.end - _selection.start < _controller.text.length,
      })
        edit,
  ];

  @override
  void dispose() {
    _controller.removeListener(_letGoOfNewText);
    scroll.dispose();
    super.dispose();
  }

  void _letGoOfNewText() {
    if (_controller.text == _text) return;
    _text = _controller.text;
    _pressedWord = null;
    letGo();
  }

  /// Closes the menu and takes the handles away. The selection stays.
  void letGo() => _show(isByFinger: false);

  void closeMenu() => _show(isByFinger: _isByFinger);

  /// Opens the menu at the selection, after its handles were moved.
  void openMenu() => _show(isByFinger: _isByFinger, isMenuOpen: true);

  void _show({
    required bool isByFinger,
    bool isMenuOpen = false,
    Offset? pointer,
  }) {
    // Something else in the app may have copied.
    if (isMenuOpen) unawaited(_editing.clipboardStatus.update());
    if (isByFinger == _isByFinger &&
        isMenuOpen == _isMenuOpen &&
        pointer == _pointer) {
      return;
    }
    _isByFinger = isByFinger;
    _isMenuOpen = isMenuOpen;
    _pointer = pointer;
    notifyListeners();
  }

  /// A mouse went down at [place], the [count]th time in quick succession.
  void pressWithMouse(Offset place, {required int count}) {
    if (count > 2) {
      _selectAll(.tap);
    } else if (count == 2) {
      final word = _pressedWord = _wordAt(place);
      _selectBetween(word, word, .doubleTap);
    } else if (HardwareKeyboard.instance.isShiftPressed && _selection.isValid) {
      _selectUpTo(place, .tap);
    } else {
      _putCaretAt(place, .tap);
    }
    letGo();
  }

  /// A mouse is dragged to [place] after [count] presses.
  void dragWithMouse(Offset place, {required int count}) {
    if (count == 1) {
      _selectUpTo(place, .drag);
    } else if (_pressedWord case final word? when count == 2) {
      _selectBetween(word, _wordAt(place), .drag);
    }
  }

  void rightClick(Offset place) {
    if (!_selection.isCollapsed && _isOver(_selection, place)) {
      _editing.requestKeyboard();
    } else {
      _putCaretAt(place, .tap);
    }
    _show(isByFinger: false, isMenuOpen: true, pointer: place);
  }

  /// A finger was lifted at [place], the [count]th time in quick succession.
  void tapWithFinger(Offset place, {required int count}) {
    if (count == 1) {
      _putCaretAt(place, .tap);
      letGo();
    } else {
      _selectWordAt(place, .doubleTap);
    }
  }

  void longPress(Offset place) => _selectWordAt(place, .longPress);

  /// Selects the word a finger is on and opens the menu. Beside the text it
  /// puts the caret there.
  void _selectWordAt(Offset place, SelectionChangedCause cause) {
    if (_isOver(TextRange(start: 0, end: _controller.text.length), place)) {
      final word = _wordAt(place);
      _selectBetween(word, word, cause);
    } else {
      _putCaretAt(place, cause);
    }
    _show(isByFinger: true, isMenuOpen: true);
  }

  /// Moves [end] of the selection to the letter at [place], but not past the
  /// other end.
  void moveEnd(SelectionEnd end, Offset place) {
    final offset = _positionAt(place).offset;
    final (fixed, isPast) = switch (end) {
      .first => (_selection.end, offset >= _selection.end),
      .last => (_selection.start, offset <= _selection.start),
    };
    if (isPast) return;
    // As a drag it would scroll to the other end on Android.
    _select(TextSelection(baseOffset: fixed, extentOffset: offset), .toolbar);
    _editing.bringIntoView(TextPosition(offset: offset));
  }

  /// Does [edit] and closes the menu, but for one that selects.
  void apply(FieldEdit edit) {
    switch (edit) {
      case .cut:
        _editing.cutSelection(.toolbar);
      case .copy:
        // As from the toolbar it would let go of the selection on Android.
        _editing.copySelection(.keyboard);
      case .paste:
        unawaited(_editing.pasteText(.toolbar));
      case .selectAll:
        return _selectAll(.toolbar);
    }
    closeMenu();
  }

  TextPosition _positionAt(Offset place) =>
      _editable.getPositionForPoint(place);

  void _putCaretAt(Offset place, SelectionChangedCause cause) =>
      _select(TextSelection.fromPosition(_positionAt(place)), cause);

  void _selectUpTo(Offset place, SelectionChangedCause cause) => _select(
    TextSelection(
      baseOffset: _selection.baseOffset,
      extentOffset: _positionAt(place).offset,
    ),
    cause,
  );

  void _selectAll(SelectionChangedCause cause) => _select(
    TextSelection(baseOffset: 0, extentOffset: _controller.text.length),
    cause,
  );

  /// Selects both words and all between them.
  void _selectBetween(
    TextRange from,
    TextRange to,
    SelectionChangedCause cause,
  ) {
    final isForward = from.start <= to.start;
    _select(
      TextSelection(
        baseOffset: isForward ? from.start : from.end,
        extentOffset: isForward ? to.end : to.start,
      ),
      cause,
    );
  }

  /// The word at [place], or before the space there. An obscured text is one
  /// word, so that it does not show where its words end.
  TextRange _wordAt(Offset place) {
    final text = _editable.plainText;
    if (_editable.obscureText) return TextRange(start: 0, end: text.length);
    final word = _editable.getWordBoundary(_positionAt(place));
    return word.start > 0 && word.textInside(text).trim().isEmpty
        ? _editable.getWordBoundary(TextPosition(offset: word.start - 1))
        : word;
  }

  /// Whether [place] is right above, below or on a letter of [range].
  bool _isOver(TextRange range, Offset place) {
    final line = _editable.getLocalRectForCaret(_positionAt(place)).center.dy;
    final onLine = Offset(_editable.globalToLocal(place).dx, line);
    return _boxesOf(range).any((box) => box.contains(onLine));
  }

  Iterable<Rect> _boxesOf(TextRange range) => _editable
      .getBoxesForSelection(
        TextSelection(baseOffset: range.start, extentOffset: range.end),
      )
      .map((box) => box.toRect());

  void _select(TextSelection selection, SelectionChangedCause cause) {
    final value = _controller.value.copyWith(selection: selection);
    if (value == _controller.value) {
      // It may have lost the focus or its keyboard since.
      _editing.requestKeyboard();
    } else {
      _editing.userUpdateTextEditingValue(value, cause);
    }
  }

  /// Around what is selected, or the line of the caret, as far as it is not
  /// scrolled out of the field.
  Rect get selectedArea {
    final foot = _editable.getEndpointsForSelection(_selection).first.point;
    final area = _boxesOf(_selection).fold(
      Rect.fromLTRB(
        foot.dx,
        foot.dy - _editable.preferredLineHeight,
        foot.dx,
        foot.dy,
      ),
      (area, box) => area.expandToInclude(box),
    );
    final width = _editable.size.width;
    return Rect.fromLTRB(
      clampDouble(area.left, 0, width),
      area.top,
      clampDouble(area.right, 0, width),
      area.bottom,
    ).shift(_editable.localToGlobal(Offset.zero));
  }

  /// The lower corner of the first or the last selected letter, null while that
  /// is scrolled out of the field.
  Offset? footOf(SelectionEnd end) {
    final feet = _editable.getEndpointsForSelection(_selection);
    final foot = switch (end) {
      .first => feet.first.point,
      .last => feet.last.point,
    };
    final isInSight = foot.dx >= -1 && foot.dx <= _editable.size.width + 1;
    return isInSight ? _editable.localToGlobal(foot) : null;
  }

  double get lineHeight => _editable.preferredLineHeight;
}

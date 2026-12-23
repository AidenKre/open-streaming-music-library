import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'sign.dart';
import 'tokens.dart';

/// How large a [TextField] is drawn. Each is higher where the text scale or
/// several lines need it.
enum TextFieldSize {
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
/// A screen reader finds a text field named [label], or [hint] without one.
class TextField extends StatefulWidget {
  const TextField({
    super.key,
    this.label,
    this.hint,
    required this.text,
    required this.onChanged,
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
  }) : assert(
         (label ?? hint ?? '') != '',
         'A field without a label is named by its hint.',
       ),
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
  /// the text and the caret alone.
  final String text;

  /// Called once with the whole text for each change the user makes, and with
  /// '' for a press on the clear button.
  final ValueChanged<String> onChanged;

  /// What is wrong with the text, a sentence in a line below the frame, which
  /// is then in [OsmlColor.error]. A screen reader says it when it appears.
  final String? error;

  final TextFieldSize size;

  /// Whether it can be typed in. One that cannot takes no press and no focus,
  /// and has no clear button.
  final bool enabled;

  /// Whether each letter is drawn as '*', for a password. Nothing typed is
  /// corrected, suggested or learned then.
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

  @override
  State<TextField> createState() => _TextFieldState();
}

class _TextFieldState extends State<TextField> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

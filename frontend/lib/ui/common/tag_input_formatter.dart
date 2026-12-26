import 'package:flutter/services.dart';

/// Keeps a tag field to what the server takes. Only what is typed or pasted is
/// read and cut; what stood round it stays as it was.
class TagInputFormatter extends TextInputFormatter {
  /// Any text, of at most [most] characters as the server counts them.
  TagInputFormatter.text(int most) : this._(most, const []);

  /// A number of at most [most] digits: of '2/11' the 2.
  TagInputFormatter.number(int most) : this._(most, [_digits]);

  /// A year: of '8 March 2019' the 2019.
  TagInputFormatter.year() : this._(4, [_fourDigits, _digits]);

  TagInputFormatter._(this._most, this._runs);

  static final _digits = RegExp('[0-9]+');
  static final _fourDigits = RegExp(r'(?<![0-9])[0-9]{4}(?![0-9])');

  final int _most;

  /// What is looked for in a number, the best first; none for a text.
  final List<RegExp> _runs;

  bool get isNumber => _runs.isNotEmpty;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final (before, after) = _keptRound(oldValue, newValue.text);
    final inserted = newValue.text.substring(
      before.length,
      newValue.text.length - after.length,
    );
    if (inserted.isEmpty) return newValue;

    var taken = inserted;
    if (isNumber) {
      final found = _runs.map((run) => run.firstMatch(inserted)).nonNulls;
      if (found.isEmpty) return oldValue;
      taken = found.first[0]!;
    }
    final room = _most - before.runes.length - after.runes.length;
    if (taken.runes.length > room) {
      if (room <= 0) return oldValue;
      taken = String.fromCharCodes(taken.runes.take(room));
    }
    if (taken == inserted) return newValue;
    return TextEditingValue(
      text: '$before$taken$after',
      selection: .collapsed(offset: before.length + taken.length),
    );
  }

  /// What stood before and after the selection that [text] was put into; two
  /// empty texts where it is no such insertion, as after a deletion.
  static (String, String) _keptRound(TextEditingValue old, String text) {
    final selection = old.selection;
    if (!selection.isValid) return ('', '');
    final before = selection.textBefore(old.text);
    final after = selection.textAfter(old.text);
    final isInsertion =
        text.length >= before.length + after.length &&
        text.startsWith(before) &&
        text.endsWith(after);
    return isInsertion ? (before, after) : ('', '');
  }
}

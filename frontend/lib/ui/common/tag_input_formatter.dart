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

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => throw UnimplementedError();
}

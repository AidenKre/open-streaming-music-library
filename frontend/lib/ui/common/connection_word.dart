import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// 'online' or 'offline' behind its sign, each in its ink.
class ConnectionWord extends StatelessWidget {
  const ConnectionWord({
    super.key,
    required this.isOnline,
    this.step = OsmlType.body,
  });

  final bool isOnline;

  /// The type step of the word.
  final OsmlType step;

  static String wordFor({required bool isOnline}) =>
      isOnline ? 'online' : 'offline';

  /// How far each sign stands from the middle of its room in the line. The star
  /// is drawn in the upper half of its box.
  static const _starShift = Offset(-0.5, 2.25);
  static const _crossShift = Offset(-2.5, -0.75);

  @override
  Widget build(BuildContext context) {
    final word = wordFor(isOnline: isOnline);
    final OsmlColor ink = isOnline ? .success : .error;
    return Semantics(
      label: word,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Transform.translate(
            offset:
                (isOnline ? _starShift : _crossShift) * textScaleOf(context),
            child: Sign(isOnline ? .done : .close, label: word, ink: ink),
          ),
          const SizedBox(width: 5),
          RowWords(
            [RowWord(word, weight: isOnline ? null : const FontWeight(520))],
            step: step,
            ink: ink,
          ),
        ],
      ),
    );
  }
}

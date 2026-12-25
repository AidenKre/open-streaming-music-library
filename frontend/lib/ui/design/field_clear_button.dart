import 'package:flutter/widgets.dart';

import 'button.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'sign.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How the button that empties a field is drawn.
enum ClearButtonLook {
  /// The sign alone.
  sign,

  /// The word, and the sign after it.
  word,

  /// A small [Button] with the sign.
  framed,
}

/// The button at the right end of a field that empties it. It is as high as
/// its parent makes it. A screen reader calls it 'Clear'.
class FieldClearButton extends StatelessWidget {
  const FieldClearButton({super.key, required this.look, required this.onTap});

  final ClearButtonLook look;
  final VoidCallback onTap;

  static const _word = 'Clear';

  /// Puts a part this much lower than the middle, on the line of the typed
  /// text.
  static const _ontoLine = 1.0;

  @override
  Widget build(BuildContext context) => switch (look) {
    .sign => _buildBare(
      const SizedBox(
        width: 48,
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.only(top: 2 * _ontoLine, right: 12),
            child: Sign(.close, label: _word, size: .small),
          ),
        ),
      ),
    ),
    .word => _buildBare(_buildWord(context)),
    .framed => Button(label: _word, sign: .close, size: .small, onTap: onTap),
  };

  Widget _buildBare(Widget drawing) => Pressable(
    onTap: onTap,
    builder: (_, _) => Semantics(
      label: _word,
      button: true,
      excludeSemantics: true,
      child: drawing,
    ),
  );

  Widget _buildWord(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 10, top: 2 * _ontoLine, right: 30),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: context.osml.space(.lg),
      children: [
        Text(
          _word,
          style: context.osml
              .type(.body)
              .copyWith(
                fontWeight: FontWeight.w500,
                color: context.osml.color(.text),
              ),
        ),
        const Sign(.close, label: _word, size: .small, weight: .regular),
      ],
    ),
  );
}

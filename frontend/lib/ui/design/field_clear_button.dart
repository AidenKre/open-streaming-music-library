import 'package:flutter/widgets.dart';

import 'field_frame.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'sign.dart';

/// How the button that empties a field is drawn.
enum ClearButtonLook {
  /// The sign alone.
  sign,

  /// The word, and the sign after it.
  word,

  /// The sign and the word in capitals, in a frame of their own.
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
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, _) => Semantics(
      label: _word,
      button: true,
      excludeSemantics: true,
      child: switch (look) {
        .sign => const SizedBox(
          width: 48,
          child: Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.only(top: 2 * _ontoLine, right: 12),
              child: Sign(.close, label: _word, size: .small),
            ),
          ),
        ),
        .word => _buildWord(context),
        .framed => _buildFramed(context),
      },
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

  Widget _buildFramed(BuildContext context) => FieldFrame(
    marks: .button,
    ink: .borderStrong,
    seed: 10,
    child: Padding(
      // Capitals have nothing below the line, so they stand a little higher.
      padding: EdgeInsets.symmetric(
        horizontal: context.osml.space(.md),
      ).copyWith(bottom: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: context.osml.space(.sm),
        children: [
          const Sign(.close, label: _word, size: .chip, ink: .firstInk),
          Text(
            _word.toUpperCase(),
            style: context.osml
                .type(.detail)
                .copyWith(
                  fontSize: 12,
                  fontWeight: const FontWeight(540),
                  letterSpacing: 0.6,
                  color: context.osml.color(.text),
                ),
          ),
        ],
      ),
    ),
  );
}

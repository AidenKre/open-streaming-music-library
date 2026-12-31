import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/design/button.dart';

/// A line about several downloads with the one [button] for all of them, which
/// stands under a [text] that has too little room beside it.
class TextBesideButton extends StatelessWidget {
  const TextBesideButton({super.key, required this.text, required this.button});

  final Text text;
  final Button button;

  @override
  Widget build(BuildContext context) => ButtonsBesideTexts(
    place: const (
      leastTexts: 220,
      gap: 16,
      textsEnd: 0,
      belowTexts: 0,
      isInMiddle: true,
    ),
    texts: Container(
      constraints: const BoxConstraints(minHeight: 50),
      alignment: .centerLeft,
      child: text,
    ),
    buttons: [button],
  );
}

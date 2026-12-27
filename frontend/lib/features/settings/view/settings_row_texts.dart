import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/view/matched_text.dart';

class SettingsRowTitle extends StatelessWidget {
  const SettingsRowTitle(
    this.title, {
    super.key,
    required this.searched,
    this.isSmall = false,
  });

  final String title;
  final String searched;
  final bool isSmall;

  @override
  Widget build(BuildContext context) => MatchedText(
    title,
    searched: searched,
    step: isSmall ? .body : .title,
    ink: .text,
    isBold: true,
  );
}

/// What else there is to say of a row, under its title.
class SettingsRowNote extends StatelessWidget {
  const SettingsRowNote(this.note, {super.key, required this.searched});

  final String note;
  final String searched;

  @override
  Widget build(BuildContext context) =>
      MatchedText(note, searched: searched, step: .detail, ink: .textMuted);
}

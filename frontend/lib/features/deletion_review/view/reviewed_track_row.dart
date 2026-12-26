import 'package:flutter/widgets.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/ui/common/buttons_beside_texts.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// One track of a deletion review: its title and length, what tells it from
/// another one, the size of its file with what the server says of its deletion,
/// and Refresh, where it is offered, and Remove.
class ReviewedTrackRow extends StatelessWidget {
  const ReviewedTrackRow(
    this.track, {
    super.key,
    required this.isEnabled,
    required this.onRefresh,
    required this.onRemove,
  });

  final ReviewedTrack track;

  /// Whether the buttons can be pressed.
  final bool isEnabled;

  final VoidCallback onRefresh;
  final VoidCallback onRemove;

  /// Of the title from the dot, as [ValueLine] types it.
  static const _indent = 27.0;

  @override
  Widget build(BuildContext context) => ButtonsBesideTexts(
    place: (
      leastTexts: 230,
      gap: 12,
      textsEnd: 0,
      belowTexts: 4,
      isInMiddle: false,
    ),
    texts: Padding(
      padding: EdgeInsets.only(top: _aboveTitle(context)),
      child: _texts(context.osml),
    ),
    buttons: [
      if (track.offersRefresh)
        _button('Refresh', kind: .outlined, onTap: onRefresh),
      _button('Remove', kind: .textOnly, onTap: onRemove),
    ],
  );

  /// Puts the title on the line of the word 'Remove', whose middle is 20 pixels
  /// below the top of its button.
  static double _aboveTitle(BuildContext context) {
    final title = context.osml.type(.body);
    final size = MediaQuery.textScalerOf(context).scale(title.fontSize!);
    final line = size * title.height!;
    return 20 - line / 2;
  }

  Widget _button(
    String label, {
    required ButtonKind kind,
    required VoidCallback onTap,
  }) => Button(
    label: label,
    spokenLabel: '$label ${track.title}',
    kind: kind,
    size: .low,
    enabled: isEnabled,
    onTap: onTap,
  );

  Widget _texts(OsmlTokens osml) {
    final bytes = track.bytes;
    final facts = joinKnownFacts([
      if (bytes != null) formatBytesBriefly(bytes),
      track.verdict,
    ]);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      children: [
        _titleLine(osml),
        for (final line in track.details) _line(osml, line, ink: .textMuted),
        if (facts != null)
          _line(osml, facts, ink: track.isBlocking ? .error : .textMuted),
      ],
    );
  }

  Widget _titleLine(OsmlTokens osml) {
    if (track.length case final length?) {
      return ValueLine(
        hasBullet: true,
        label: track.title,
        value: formatTrackDuration(length.inMilliseconds / 1000),
      );
    }
    return Text(
      '${ValueLine.bullet}${track.title}',
      semanticsLabel: track.title,
      style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
    );
  }

  static Widget _line(OsmlTokens osml, String text, {required OsmlColor ink}) =>
      Padding(
        padding: const .only(left: _indent),
        child: Text(
          text,
          style: osml.type(.detail).copyWith(color: osml.color(ink)),
        ),
      );
}

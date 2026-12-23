import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The three tracks of an album that the approved questions delete.
final deletedTracks = _deletedFrom(
  sampleLibrary.tracksOf(sampleLibrary.albums.first),
);

List<TrackUI> _deletedFrom(List<TrackUI> album) => [
  album[0],
  album[2],
  album[4],
];

/// Words as the approved sheets and dialogs print them.
class PanelWords extends StatelessWidget {
  const PanelWords(
    this.words, {
    super.key,
    this.step = OsmlType.body,
    this.color = OsmlColor.text,
    this.isBold = false,
    this.letterSpacing,
    this.maxLines,
  });

  final String words;
  final OsmlType step;
  final OsmlColor color;
  final bool isBold;
  final double? letterSpacing;

  /// What is longer is cut and ends in '…'; null for no limit.
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final style = context.osml.type(step);
    return Text(
      words,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: style.copyWith(
        color: context.osml.color(color),
        fontWeight: isBold ? FontWeight.w600 : null,
        letterSpacing: letterSpacing,
      ),
    );
  }
}

/// A sentence behind a sign.
class PanelRemark extends StatelessWidget {
  const PanelRemark(
    this.sign,
    this.words, {
    super.key,
    this.ink = OsmlColor.text,
    OsmlColor? signInk,
    this.isBold = false,
    required this.indent,
    required this.signAt,
    required this.width,
  }) : _signInk = signInk ?? ink;

  final OsmlSign sign;
  final String words;
  final OsmlColor ink;
  final OsmlColor _signInk;
  final bool isBold;

  /// Where the words begin, and where the middle of the sign is.
  final double indent;
  final double signAt;

  /// How wide a line of the words may be, at the text scale 1.
  final double width;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 2 * signAt,
        child: Center(
          child: Sign(sign, label: sign.name, ink: _signInk),
        ),
      ),
      SizedBox(width: indent - 2 * signAt),
      Flexible(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.textScalerOf(context).scale(width),
          ),
          child: PanelWords(words, color: ink, isBold: isBold),
        ),
      ),
    ],
  );
}

/// A track with its cover, its title and a line about it.
class PanelTrack extends StatelessWidget {
  const PanelTrack(
    this.cover, {
    super.key,
    this.coverSize = 40,
    this.gap = 12,
    this.lineGap = 0,
    required this.title,
    required this.detail,
  });

  final ui.Image cover;
  final double coverSize;

  /// The room between the cover and the words.
  final double gap;

  /// The room between the lines of [title] and [detail].
  final double lineGap;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      RawImage(image: cover, width: coverSize, height: coverSize),
      SizedBox(width: gap),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: lineGap,
          children: [
            PanelWords(title, isBold: true),
            PanelWords(detail, step: .detail, color: .textMuted),
          ],
        ),
      ),
    ],
  );
}

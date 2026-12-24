import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';

import 'album_strip.dart';
import 'artist_card.dart';
import 'collection_words.dart';
import 'item_cover.dart';
import 'row_buttons.dart';
import 'row_parts.dart';
import 'row_press.dart';
import 'row_words.dart';

/// How an [ArtistCard] is drawn.
class ArtistCardFace extends StatelessWidget {
  const ArtistCardFace(this.card, this.input, {super.key});

  final ArtistCard card;
  final RowInput input;

  static const _pictureSize = 80.0;

  bool get _hasMore => input.hasMoreWhile(isPicking: false);

  bool get _showsMore =>
      _hasMore &&
      input.showsMore(always: card.alwaysShowsMore, isPicking: false);

  bool get _hasActions => input.isWide && card.actions.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final buttons = _playButtons;
    return Box(
      marks: .sparse,
      color: .border,
      seed: card.name.length,
      child: RowFrame(
        isPressed: input.isPressed,
        emphasis: input.emphasisOf(null),
        groundInsets: const EdgeInsets.all(2),
        seed: card.name.length,
        minHeight: 0,
        rule: null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _part(_head(context)),
            if (buttons.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 14, 17),
                child: ButtonLines.fromLeft(
                  widths: [for (final (:width, button: _) in buttons) width],
                  spacing: 14,
                  children: [
                    for (final (width: _, :button) in buttons)
                      SizedBox(height: 44, child: button),
                  ],
                ),
              ),
            if (card.albumCovers.isNotEmpty || _hasActions || _hasMore) _foot(),
          ],
        ),
      ),
    );
  }

  Widget _part(Widget child) =>
      RowPart(canPlay: card.canPlay, tickBox: null, child: child);

  Widget _head(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 18, 18),
        child: SizedBox.square(
          dimension: _pictureSize,
          child: ItemCover(
            shape: .round,
            isPlaying: card.isPlaying,
            seed: card.name.length,
            child: card.cover,
          ),
        ),
      ),
      Expanded(
        child: Padding(
          // A line of facts goes on up to the frame.
          padding: const EdgeInsets.fromLTRB(0, 24, 1, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5.5,
            children: [
              Text(
                card.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.osml
                    .type(.title)
                    .copyWith(
                      color: context.osml.color(.text),
                      fontWeight: const FontWeight(650),
                    ),
              ),
              ...factLinesWithState(
                card.factLines,
                card.download.stateOn(isWide: input.isWide),
              ),
            ],
          ),
        ),
      ),
    ],
  );

  List<({double width, Widget button})> get _playButtons => [
    if (card.onPlay case final onPlay?)
      (width: 120, button: _playButton('Play', .play, onPlay, kind: .primary)),
    if (card.onShuffle case final onShuffle?)
      (
        width: 140,
        button: _playButton('Shuffle', .shuffle, onShuffle, kind: .outlined),
      ),
  ];

  Widget _playButton(
    String verb,
    OsmlSign sign,
    ValueChanged<String> report, {
    required ButtonKind kind,
  }) => Button(
    label: verb,
    spokenLabel: '$verb ${card.name}',
    sign: sign,
    kind: kind,
    enabled: card.canPlay,
    onTap: () => report(card.id),
  );

  /// The strip of covers, and at the right end what comes with a pointer.
  Widget _foot() {
    final showsActions = _hasActions && input.isActive;
    final albums = math.max(card.albumCount ?? 0, card.albumCovers.length);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 14, 9),
      child: SizedBox(
        height: 44,
        child: LayoutBuilder(
          builder: (context, room) => Row(
            children: [
              Expanded(
                child: _part(
                  AlbumStrip(
                    card.albumCovers,
                    most: showsActions ? 4 : 6,
                    albumCount: showsActions ? null : albums,
                  ),
                ),
              ),
              if (_hasActions)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(
                      0,
                      room.maxWidth -
                          AlbumStrip.coverSize -
                          (_showsMore ? 48 : 0),
                    ),
                  ),
                  child: RowActionButtons(
                    card.actions,
                    isShown: input.isActive,
                    isSmall: true,
                    gapBefore: 2,
                  ),
                ),
              if (_showsMore)
                RowMoreSlot(
                  look: .framed,
                  gap: 4,
                  isShown: true,
                  onTap: input.onMore!,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

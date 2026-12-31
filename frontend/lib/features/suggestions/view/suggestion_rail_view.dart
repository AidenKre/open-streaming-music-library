import 'package:flutter/widgets.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/suggestions.dart'
    show SuggestionRail, recentArtistWindow, rediscoverMinAge;
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/card_face.dart';
import 'package:frontend/ui/common/collection_words.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/loading_cover.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/tooltip.dart';

extension on SuggestionRail {
  /// The heading, and the sentence below it that says what is suggested.
  ({String heading, String sentence}) get _words => switch (this) {
    .rediscover => (
      heading: 'Rediscover',
      sentence:
          'Tracks you enjoyed, but haven’t played in '
          '${rediscoverMinAge.inDays} days',
    ),
    .moreFromArtists => (
      heading: 'More from your artists',
      sentence:
          'Music you haven’t played through yet, from artists you listened to '
          'in the last ${recentArtistWindow.inDays} days',
    ),
  };
}

/// One rail: its heading, what it suggests, and its cards or what stands in
/// their place.
class SuggestionRailView extends StatelessWidget {
  const SuggestionRailView(
    this.rail,
    this.state,
    this.commands, {
    super.key,
    required this.layout,
  });

  final ShownSuggestionRail rail;

  /// What holds for the cards of every rail.
  final SuggestionsState state;
  final SuggestionsCommands commands;
  final OsmlLayout layout;

  /// The covers stand a little further in than the words, for their crop marks.
  static const _coverInset = 2.0;

  /// The room for the tape of the covers, which reaches past the cards.
  static const _aboveCards = 4.0;

  bool get _isRoomy => layout.atLeast(.medium);

  double get _cardWidth => _isRoomy ? 164 : 150;
  double get _besideCover => CardFace.besideSquareCover(isWide: _isRoomy);
  double get _coverSize => _isRoomy ? 118 : _cardWidth - 2 * _besideCover;

  EdgeInsets get _margins =>
      layout.responsive(compact: PageMargins.compact, wide: PageMargins.wide);
  double get _coversLeft => _margins.left + _coverInset;

  @override
  Widget build(BuildContext context) {
    final (:heading, :sentence) = rail.rail._words;
    final osml = context.osml;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: _margins,
          child: Section(heading, heading: .display, ruled: false),
        ),
        Padding(
          padding: _margins,
          child: Text(
            sentence,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
        ),
        SizedBox(height: osml.space(.sm)),
        ...switch (rail.status) {
          ReadyStatus() => [
            _cards(),
            if (rail.updateStatus case final ErrorStatus failure)
              _failureLine(failure),
          ],
          LoadingStatus() => [_loadingCovers()],
          EmptyStatus(:final message) => [
            Padding(
              padding: _margins,
              child: Text(
                message!,
                style: osml.type(.body).copyWith(color: osml.color(.text)),
              ),
            ),
          ],
          final ErrorStatus failure => [_failureLine(failure)],
        },
      ],
    );
  }

  Widget _failureLine(ErrorStatus failure) => Padding(
    padding: _margins,
    child: StatusLine.failed(
      failure.message,
      action: (label: 'Try again', onTap: commands.retry),
    ),
  );

  Widget _cards() => SingleChildScrollView(
    key: ValueKey(rail.pickRound),
    scrollDirection: .horizontal,
    padding: EdgeInsets.only(
      left: _coversLeft - _besideCover,
      top: _aboveCards,
      right: _margins.right,
    ),
    child: Row(
      crossAxisAlignment: .start,
      children: [
        for (final track in rail.rows)
          SizedBox(
            key: ValueKey(track.id),
            width: _cardWidth,
            child: _card(track),
          ),
      ],
    ),
  );

  Widget _card(LibraryTrackRow track) {
    final card = Card(
      id: track.id,
      kind: .track,
      cover: Cover(track.coverArtId, seed: track.title.length),
      coverSize: _coverSize,
      title: track.title,
      factLines: [?track.artist],
      isPlaying: track.isPlaying,
      download: track.download.onCard,
      canPlay: track.canPlay,
      actions: hoverRowActions(
        track.id,
        canPlay: track.canPlay,
        isBusy: state.isBusy,
        onPress: (id, action) => commands.pressRowAction(rail.rail, id, action),
      ),
      alwaysShowsMore: state.alwaysShowsRowMenu,
      onTap: (id) => commands.tapRow(rail.rail, id),
      onLongPress: (id, at) => commands.longPressRow(rail.rail, id, at),
      onRightClick: (id, at) => commands.rightClickRow(rail.rail, id, at),
      // Beside it a compact card would have too little room for its title.
      onMore: _isRoomy
          ? (id, at) => commands.pressRowMore(rail.rail, id, at)
          : null,
    );
    return switch (state.playOffReason) {
      final reason? when !track.canPlay => Tooltip(
        message: reason,
        child: card,
      ),
      _ => card,
    };
  }

  /// As many as are in sight, at the places of the first cards.
  Widget _loadingCovers() => Semantics(
    container: true,
    label: 'Loading…',
    child: LayoutBuilder(
      builder: (_, room) => SingleChildScrollView(
        scrollDirection: .horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(
          left: _coversLeft,
          top: _aboveCards + _besideCover,
        ),
        child: Row(
          spacing: _cardWidth - _coverSize,
          children: [
            for (var i = 0; i * _cardWidth < room.maxWidth; i++)
              LoadingCover(size: _coverSize, seed: i),
          ],
        ),
      ),
    ),
  );
}

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/view/played_artist_tile.dart';
import 'package:frontend/features/recently_played/view/played_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/cover_line.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';

/// The key of the row or cover of the item [id] in the list of [kind].
typedef PlayedRowKey = Key Function(MediaKind kind, String id);

/// The rows and covers that the short sections and the full lists share.
extension PlayedItems on RecentlyPlayedState {
  List<RowAction> _actionsOf(
    MediaKind kind,
    LibraryRow item,
    RecentlyPlayedCommands commands,
  ) => hoverRowActions(
    item.id,
    canPlay: item.canPlay,
    isBusy: isBusy,
    onPress: (id, action) => commands.pressRowAction(kind, id, action),
  );

  /// One of [kind] with its name below its cover, for a grid: an album with its
  /// artist, a single with its artist and when it was played, an artist with
  /// the number of plays.
  ///
  /// One that [isShort] stands in a section: its title has one line, a single
  /// does not say when it was played, and '...' waits for a pointer everywhere.
  /// Its cover is [coverSize] wide, or as wide as the card.
  Card playedCard(
    MediaKind kind,
    PlayedRow played,
    RecentlyPlayedCommands commands, {
    bool isShort = false,
    double? coverSize,
  }) {
    final item = played.item;
    final (itemKind, title, facts, download) = switch (item) {
      LibraryArtistRow(:final name, :final download) => (
        ItemKind.artist,
        name,
        [?played.detail],
        download,
      ),
      LibraryAlbumRow(:final title, :final artist, :final download) => (
        ItemKind.album,
        title,
        [?artist],
        download,
      ),
      LibraryTrackRow(:final title, :final artist, :final download) => (
        ItemKind.track,
        title,
        // The label on the cover says that it plays.
        [?artist, if (!isShort && !item.isPlaying) ?played.detail],
        download.onCard,
      ),
    };
    return Card(
      id: item.id,
      kind: itemKind,
      cover: Cover(
        item.coverArtId,
        shape: itemKind == .artist ? .round : .square,
        seed: title.length,
      ),
      coverSize: coverSize,
      title: title,
      titleLines: isShort ? 1 : 2,
      factLines: facts,
      isPlaying: item.isPlaying,
      download: download ?? const CollectionNotDownloaded(),
      canPlay: item.canPlay,
      actions: _actionsOf(kind, item, commands),
      alwaysShowsMore: !isShort && alwaysShowsRowMenu,
      onTap: (id) => commands.tapRow(kind, id),
      onLongPress: (id, anchor) => commands.longPressRow(kind, id, anchor),
      onRightClick: (id, anchor) => commands.rightClickRow(kind, id, anchor),
      onMore: (id, anchor) => commands.pressRowMore(kind, id, anchor),
    );
  }

  /// The first covers of [list], as many as stand on the [line] of a section.
  ///
  /// The first cover begins [left] from the left edge. The card around a cover
  /// is [inset] wider at either side. With a [room] its words have the width up
  /// to the next card, but never go past the [room], where no press meets them.
  PlayedLine playedCovers(
    PlayedList list,
    RecentlyPlayedCommands commands, {
    required CoverLine line,
    required double inset,
    double left = 0,
    double? room,
    required PlayedRowKey keyOf,
  }) => PlayedLine(
    step: line.step,
    reach: inset - left,
    tiles: [
      for (final (index, played) in list.rows.take(line.count).indexed)
        (
          width: math.max(
            line.cover + 2 * inset,
            room == null ? 0 : math.min(line.step, room - index * line.step),
          ),
          child: KeyedSubtree(
            key: keyOf(list.kind, played.item.id),
            child: playedCard(
              list.kind,
              played,
              commands,
              isShort: true,
              coverSize: line.cover,
            ),
          ),
        ),
    ],
  );

  /// An artist of the short section.
  PlayedArtistTile playedArtist(
    PlayedRow played,
    RecentlyPlayedCommands commands,
  ) {
    final artist = played.item as LibraryArtistRow;
    return PlayedArtistTile(
      artist,
      plays: played.detail,
      actions: _actionsOf(.artists, artist, commands),
      onTap: (id) => commands.tapRow(.artists, id),
      onLongPress: (id, anchor) => commands.longPressRow(.artists, id, anchor),
      onRightClick: (id, anchor) =>
          commands.rightClickRow(.artists, id, anchor),
      onMore: (id, anchor) => commands.pressRowMore(.artists, id, anchor),
    );
  }

  /// A track with when it was played, or that it plays, in the place of its
  /// length.
  TrackRow playedTrack(PlayedRow played, RecentlyPlayedCommands commands) {
    final track = played.item as LibraryTrackRow;
    return TrackRow(
      id: track.id,
      cover: Cover(track.coverArtId, seed: track.title.length),
      title: track.title,
      artist: track.artist,
      album: track.album,
      detail: track.isPlaying ? null : played.detail,
      isPlaying: track.isPlaying,
      download: track.download,
      isConverting: track.isConverting,
      unsupportedCodec: track.unsupportedCodec,
      canPlay: track.canPlay,
      ruled: true,
      actions: _actionsOf(.tracks, track, commands),
      alwaysShowsMore: alwaysShowsRowMenu,
      onTap: (id) => commands.tapRow(.tracks, id),
      onLongPress: (id, anchor) => commands.longPressRow(.tracks, id, anchor),
      onRightClick: (id, anchor) => commands.rightClickRow(.tracks, id, anchor),
      onMore: (id, anchor) => commands.pressRowMore(.tracks, id, anchor),
    );
  }
}

extension on RowDownload {
  /// How a card says it, which has no words for a waiting or damaged one.
  CollectionDownload get onCard => switch (this) {
    DownloadSaved() => const CollectionDownloaded(),
    DownloadRunning() => const CollectionDownloading(counts: null),
    NotDownloaded() ||
    DownloadWaiting() ||
    DownloadDamaged() => const CollectionNotDownloaded(),
  };
}

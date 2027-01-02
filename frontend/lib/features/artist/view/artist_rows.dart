import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/single_card.dart';
import 'package:frontend/ui/common/track_row.dart';

/// The key of the row or card of the item [id] in [section].
typedef ArtistRowKey = Key Function(ArtistSection section, String id);

/// The rows and cards that the overview and the full lists share.
extension ArtistRows on ArtistState {
  List<RowAction> actionsOf(LibraryRow row, ArtistCommands commands) =>
      hoverRowActions(
        row.id,
        canPlay: row.canPlay,
        isBusy: isBusy,
        onPress: commands.pressRowAction,
      );

  /// An album with a button on its cover that plays it, or pauses it while it
  /// is heard. '2019 · 11 tracks' stands below its title, without
  /// [hasTrackCount] only the year. The number gives way to how much of the
  /// album is downloaded, for there is no room for both.
  Card albumCard(
    LibraryAlbumRow album,
    ArtistCommands commands, {
    double? coverSize,
    bool hasTrackCount = true,
    bool hasMore = true,
  }) {
    final download = album.download ?? const CollectionNotDownloaded();
    final trackCount = hasTrackCount && download is CollectionNotDownloaded
        ? trackCountOf(album)
        : null;
    return Card(
      id: album.id,
      kind: .album,
      cover: Cover(album.coverArtId, seed: album.title.length),
      coverSize: coverSize,
      title: album.title,
      factLines: [
        ?joinKnownFacts([
          if (album.year case final year?) '$year',
          if (trackCount != null) MediaKind.tracks.countLine(trackCount),
        ]),
      ],
      isPlaying: album.isPlaying,
      download: download,
      canPlay: album.canPlay,
      actions: actionsOf(album, commands),
      alwaysShowsMore: alwaysShowsRowMenu,
      onTap: commands.pressAlbum,
      onPlay: commands.pressPlayAlbum,
      onPause: isHeard(album) ? commands.pressPauseAlbum : null,
      onLongPress: commands.longPressRow,
      onRightClick: commands.rightClickRow,
      onMore: hasMore ? commands.pressRowMore : null,
    );
  }

  /// Who performs [track], where that is another artist than the one of the
  /// page: the library files a track under the artist of its album.
  String? _otherArtistOf(LibraryTrackRow track) =>
      track.artist == header?.name ? null : track.artist;

  /// A single without '...' has no room for it, as on a shelf.
  SingleCard singleCard(
    LibraryTrackRow single,
    ArtistCommands commands, {
    required bool hasMore,
  }) => SingleCard(
    single,
    facts: [
      ?_otherArtistOf(single),
      if (single.year case final year?) '$year',
      if (single.length case final length?)
        formatTrackDuration(
          length.inMilliseconds / Duration.millisecondsPerSecond,
        ),
    ],
    actions: actionsOf(single, commands),
    alwaysShowsMore: alwaysShowsRowMenu,
    onTap: (id) => commands.tapTrack(.singles, id),
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: hasMore ? commands.pressRowMore : null,
  );

  /// A track of [section]. With [hasCover] it has its picture and, for a list
  /// of singles, its year. Another artist stands before its album. Without
  /// [hasAlbumColumn] it says nothing of the two, for a place with too little
  /// room. With [isRuled] a rule parts it
  /// from the next one.
  TrackRow trackRow(
    ArtistSection section,
    LibraryTrackRow track,
    ArtistCommands commands, {
    bool hasCover = false,
    bool isWide = false,
    bool hasAlbumColumn = true,
    bool isRuled = true,
  }) {
    final isSingle = section == .singles;
    final names = joinKnownFacts([
      _otherArtistOf(track),
      albumOrSingle(track.album),
      if (isSingle && isWide) 'no album',
    ]);
    return TrackRow(
      id: track.id,
      cover: hasCover ? Cover(track.coverArtId) : null,
      title: track.title,
      album: hasAlbumColumn ? names : null,
      columns: {if (!isSingle && hasAlbumColumn) .album, .state},
      length: track.length,
      detail: isSingle && track.year != null ? '${track.year}' : null,
      isPlaying: track.isPlaying,
      download: track.download,
      isConverting: track.isConverting,
      unsupportedCodec: track.unsupportedCodec,
      canPlay: track.canPlay,
      ruled: isRuled,
      actions: actionsOf(track, commands),
      alwaysShowsMore: alwaysShowsRowMenu,
      onTap: (id) => commands.tapTrack(section, id),
      onLongPress: commands.longPressRow,
      onRightClick: commands.rightClickRow,
      onMore: commands.pressRowMore,
      onDownload: track.offersDownload ? commands.pressRowDownload : null,
    );
  }
}

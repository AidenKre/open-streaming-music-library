import 'package:flutter/widgets.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_added/view/added_artist_tile.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/single_card.dart';
import 'package:frontend/ui/common/track_row.dart';

/// The key of the row, card or tile of the item [id] in the list of [kind].
typedef RecentlyAddedItemKey = Key Function(MediaKind kind, String id);

/// The rows, cards and tiles of the page and of Home's section. Each says when
/// its item came: 'Added today' on a wide page, only 'today' where there is
/// less room. None has a play button: a press opens an artist or an album and
/// plays a track.
class RecentlyAddedItems {
  const RecentlyAddedItems(this.state, this.commands, {required this.isWide});

  final RecentlyAddedState state;
  final RecentlyAddedCommands commands;
  final bool isWide;

  String _whenOf(RecentlyAddedRow row) => isWide ? row.added : row.when;

  List<RowAction> _actionsOf(MediaKind kind, LibraryRow row) => hoverRowActions(
    row.id,
    canPlay: row.canPlay,
    isBusy: state.isBusy,
    onPress: (id, action) => commands.pressRowAction(kind, id, action),
  );

  ValueChanged<String> _tap(MediaKind kind) =>
      (id) => commands.tapRow(kind, id);

  RowMenuCallback _longPress(MediaKind kind) =>
      (id, anchor) => commands.longPressRow(kind, id, anchor);

  RowMenuCallback _rightClick(MediaKind kind) =>
      (id, anchor) => commands.rightClickRow(kind, id, anchor);

  RowMenuCallback _more(MediaKind kind) =>
      (id, anchor) => commands.pressRowMore(kind, id, anchor);

  static Cover _pictureOf(LibraryArtistRow artist) =>
      Cover(artist.coverArtId, shape: .round, seed: artist.name.length);

  AddedArtistTile artistTile(RecentlyAddedRow<LibraryArtistRow> added) =>
      AddedArtistTile(
        added.row,
        picture: _pictureOf(added.row),
        when: _whenOf(added),
        isWide: isWide,
        actions: _actionsOf(.artists, added.row),
        alwaysShowsMore: state.alwaysShowsRowMenu,
        onTap: _tap(.artists),
        onLongPress: _longPress(.artists),
        onRightClick: _rightClick(.artists),
        onMore: _more(.artists),
      );

  ArtistRow artistRow(RecentlyAddedRow<LibraryArtistRow> added) {
    final artist = added.row;
    return ArtistRow(
      id: artist.id,
      cover: _pictureOf(artist),
      name: artist.name,
      detail: _whenOf(added),
      isPlaying: artist.isPlaying,
      download: artist.download ?? const CollectionNotDownloaded(),
      canPlay: artist.canPlay,
      ruled: true,
      actions: _actionsOf(.artists, artist),
      alwaysShowsMore: state.alwaysShowsRowMenu,
      onTap: _tap(.artists),
      onLongPress: _longPress(.artists),
      onRightClick: _rightClick(.artists),
      onMore: _more(.artists),
    );
  }

  /// A cover with the title, the artist and when it came. There is no room for
  /// how much of the album is on the device: its row says that.
  Card albumCard(RecentlyAddedRow<LibraryAlbumRow> added) {
    final album = added.row;
    return Card(
      id: album.id,
      kind: .album,
      cover: Cover(album.coverArtId, seed: album.title.length),
      title: album.title,
      factLines: [?album.artist, _whenOf(added)],
      isPlaying: album.isPlaying,
      canPlay: album.canPlay,
      actions: _actionsOf(.albums, album),
      alwaysShowsMore: state.alwaysShowsRowMenu,
      onTap: _tap(.albums),
      onLongPress: _longPress(.albums),
      onRightClick: _rightClick(.albums),
      onMore: isWide ? _more(.albums) : null,
    );
  }

  AlbumRow albumRow(RecentlyAddedRow<LibraryAlbumRow> added) {
    final album = added.row;
    return AlbumRow(
      id: album.id,
      cover: Cover(album.coverArtId, seed: album.title.length),
      title: album.title,
      facts: [
        ?album.artist,
        if (isWide) ...[
          if (album.year case final year?) '$year',
          if (state.trackCountOf(album) case final count?)
            MediaKind.tracks.countLine(count),
        ],
      ],
      detail: _whenOf(added),
      isPlaying: album.isPlaying,
      download: album.download ?? const CollectionNotDownloaded(),
      canPlay: album.canPlay,
      ruled: true,
      actions: _actionsOf(.albums, album),
      alwaysShowsMore: state.alwaysShowsRowMenu,
      onTap: _tap(.albums),
      onLongPress: _longPress(.albums),
      onRightClick: _rightClick(.albums),
      onMore: _more(.albums),
    );
  }

  /// For All on a wide page.
  SingleCard singleCard(RecentlyAddedRow<LibraryTrackRow> added) => SingleCard(
    added.row,
    facts: [?added.row.artist, added.when],
    hasLinesApart: true,
    actions: _actionsOf(.singles, added.row),
    alwaysShowsMore: state.alwaysShowsRowMenu,
    onTap: _tap(.singles),
    onLongPress: _longPress(.singles),
    onRightClick: _rightClick(.singles),
    onMore: _more(.singles),
  );

  /// A row in a list of [kind], tracks or singles. Without [hasMore] its menu
  /// only opens by a long press or a right click.
  TrackRow trackRow(
    MediaKind kind,
    RecentlyAddedRow<LibraryTrackRow> added, {
    bool isRuled = true,
    bool hasMore = true,
  }) {
    final track = added.row;
    return TrackRow(
      id: track.id,
      cover: Cover(track.coverArtId, seed: track.title.length),
      title: track.title,
      artist: track.artist,
      album: isWide && kind == .tracks ? albumOrSingle(track.album) : null,
      detail: _whenOf(added),
      isPlaying: track.isPlaying,
      download: track.download,
      isConverting: track.isConverting,
      unsupportedCodec: track.unsupportedCodec,
      canPlay: track.canPlay,
      ruled: isRuled,
      actions: _actionsOf(kind, track),
      alwaysShowsMore: state.alwaysShowsRowMenu,
      onTap: _tap(kind),
      onLongPress: _longPress(kind),
      onRightClick: _rightClick(kind),
      onMore: hasMore ? _more(kind) : null,
      onDownload: track.offersDownload
          ? (id) => commands.pressRowDownload(kind, id)
          : null,
    );
  }
}

import 'package:flutter/foundation.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/picked_items.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart' show AudioCodecFamily;
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/browse/library_follower.dart';
import 'package:riverpod/riverpod.dart';

/// The selection of a provider that holds nothing else: it tells the listeners
/// of the provider each time what is picked, or known of it, changes. It rests
/// while nobody listens, and ends with the provider.
LibrarySelection startLibrarySelection(Ref ref) {
  final selection = LibrarySelection(
    ref.watch(browseRepositoryProvider),
    onChanged: ref.notifyListeners,
  );
  selection._follower.restWith(ref);
  ref.onDispose(selection.dispose);
  return selection;
}

/// What the picks stand for with one filter.
typedef _Found = ({PickedItems summary, List<TrackUI>? tracks});

extension on LibraryFilter {
  /// Whether a list with this filter has [track], as the library's own queries
  /// have it. None of them has a [track] that is gone.
  bool _keeps(TrackUI? track) =>
      track != null &&
      switch (this) {
        LibraryFilter.all => true,
        LibraryFilter.downloaded => track.isDownloaded,
        LibraryFilter.notOnDevice => !track.isDownloaded,
        LibraryFilter.flacOnly =>
          AudioCodecFamily.of(track.codec) == AudioCodecFamily.flac,
      };
}

/// The rows that the user has picked in lists of the library, whatever list
/// shows them, and the tracks they stand for.
///
/// It follows the library: a picked row that leaves it is no longer picked, and
/// the numbers change with the tracks and downloads.
class LibrarySelection {
  LibrarySelection(this._library, {required VoidCallback onChanged})
    : _onChanged = onChanged;

  final BrowseRepository _library;
  final VoidCallback _onChanged;

  /// The picks of each kind by their id, in the order they were picked.
  final _picks = {
    for (final kind in MediaKind.values) kind: <String, LibraryItem>{},
  };
  final _rows = <MediaKind, List<LibraryItem>>{};

  /// The last answer of the library. It can lack what was picked since.
  PickedTracks? _known;
  late final _follower = LibraryFollower<PickedTracks>(_onTracks);
  bool _isDisposed = false;

  /// What was made of [_known] since the last change.
  final _found = <LibraryFilter, _Found>{};

  bool _takesDownloaded = true;

  /// Another number after every [toggle] and [clear]. What the library changes
  /// does not count.
  int get revision => _revision;
  int _revision = 0;

  bool get isEmpty => _picks.values.every((picked) => picked.isEmpty);

  /// The picked rows of [kind], by `LibraryItem.id`.
  Set<String> idsOf(MediaKind kind) => {..._picks[kind]!.keys};

  /// Whether [item] can be picked.
  bool takes(LibraryItem item) =>
      _takesDownloaded || item is! TrackItem || !item.track.isDownloaded;

  /// Picks [item] of a list of [kind] if it [takes] it, or takes the pick back.
  void toggle(MediaKind kind, LibraryItem item) {
    final picked = _picks[kind]!;
    if (picked.remove(item.id) == null) {
      if (!takes(item)) return;
      picked[item.id] = item;
    }
    _follow();
  }

  /// Takes every pick back. From now on a track that is on this device is
  /// picked, and stays so, only when it [takesDownloaded] ones.
  void clear({bool takesDownloaded = true}) {
    _takesDownloaded = takesDownloaded;
    for (final picked in _picks.values) {
      picked.clear();
    }
    _follow();
  }

  /// The list of [kind] now has [rows], in this order. The picks among them
  /// come in that order, before the others of their kind.
  void showRows(MediaKind kind, List<LibraryItem> rows) => _rows[kind] = rows;

  /// What is picked. An artist or album stands for those of its tracks that
  /// [filter] keeps, a picked track for itself.
  PickedItems summary({required LibraryFilter filter}) =>
      _foundWith(filter).summary;

  /// The tracks that [summary] counts, in no order; null while one of them is
  /// not read.
  List<TrackUI>? tracks({required LibraryFilter filter}) =>
      _foundWith(filter).tracks;

  _Found _foundWith(LibraryFilter filter) => _found[filter] ??= _find(filter);

  _Found _find(LibraryFilter filter) {
    final known = _known;
    final uuids = <String>{};
    var isCounted = true;
    var isRead = isEmpty || known != null;
    for (final item in _picks.values.expand((picked) => picked.values)) {
      final found = _tracksOf(item, known, filter);
      if (found == null) isRead = false;
      if (found == null && item is! TrackItem) isCounted = false;
      uuids.addAll(found ?? [if (item is TrackItem) item.id]);
    }
    final tracks = isRead
        ? [for (final uuid in uuids) ?known?.tracks[uuid]]
        : null;
    return (
      summary: PickedItems(
        counts: {
          for (final MapEntry(key: kind, value: picked) in _picks.entries)
            if (picked.isNotEmpty) kind: picked.length,
        },
        trackCount: isCounted ? uuids.length : null,
        downloadedCount: tracks?.where((track) => track.isDownloaded).length,
      ),
      tracks: tracks,
    );
  }

  /// Gives a read of the picked tracks, each once: those of the artists, of the
  /// albums, the singles and then the tracks. Inside a kind the picks among the
  /// rows of [showRows] come first and then the others as they were picked; an
  /// artist or album has its own order, and [filter] is as in [summary].
  ///
  /// Every read takes the picks and their order as they are at this call, and
  /// the tracks as the library has them when it runs.
  Future<List<TrackUI>> Function() trackReader({
    required LibraryFilter filter,
  }) {
    final ids = _ids;
    final items = [for (final kind in MediaKind.values) ..._inOrder(kind)];
    return () async {
      final found = await _library.getPickedTracks(ids);
      final uuids = {
        for (final item in items) ...?_tracksOf(item, found, filter),
      };
      return [for (final uuid in uuids) ?found.tracks[uuid]];
    };
  }

  Iterable<LibraryItem> _inOrder(MediaKind kind) {
    final picked = _picks[kind]!;
    return {
      for (final row in _rows[kind] ?? const <LibraryItem>[])
        if (picked[row.id] case final item?) row.id: item,
      ...picked,
    }.values;
  }

  /// The uuids that [item] stands for as [known] has it; null when it is not in
  /// it.
  static List<String>? _tracksOf(
    LibraryItem item,
    PickedTracks? known,
    LibraryFilter filter,
  ) {
    if (known == null) return null;
    final tracks = switch (item) {
      ArtistItem(:final artist) => known.byArtist[artist.id],
      AlbumItem(:final album) => known.byAlbum[album.id],
      TrackItem(:final id) => known.tracks.containsKey(id) ? [id] : null,
    };
    if (item is TrackItem) return tracks;
    return tracks?.where((uuid) => filter._keeps(known.tracks[uuid])).toList();
  }

  PickedIds get _ids {
    final PickedIds ids = (artistIds: [], albumIds: [], uuids: {});
    for (final item in _picks.values.expand((picked) => picked.values)) {
      switch (item) {
        case ArtistItem(:final artist):
          ids.artistIds.add(artist.id);
        case AlbumItem(:final album):
          ids.albumIds.add(album.id);
        case TrackItem(:final id):
          ids.uuids.add(id);
      }
    }
    return ids;
  }

  /// The user has changed the picks: the library is followed for those of now,
  /// and an answer for the ones before no longer comes.
  void _follow() {
    if (_isDisposed) return;
    _revision++;
    if (isEmpty) _known = null;
    _follower.follow(isEmpty ? null : _library.watchPickedTracks(_ids));
    _tell();
  }

  void _onTracks(PickedTracks tracks) {
    _known = tracks;
    for (final picked in _picks.values) {
      picked.removeWhere((_, item) => !_staysPicked(item, tracks));
    }
    _tell();
  }

  bool _staysPicked(LibraryItem item, PickedTracks known) => switch (item) {
    TrackItem(:final id) => switch (known.tracks[id]) {
      final track? => takes(TrackItem(track)),
      null => false,
    },
    _ => _tracksOf(item, known, LibraryFilter.all) != null,
  };

  void _tell() {
    _found.clear();
    _onChanged();
  }

  void dispose() {
    _isDisposed = true;
    _follower.dispose();
  }
}

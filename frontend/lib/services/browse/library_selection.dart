import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/picked_items.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:riverpod/riverpod.dart';

/// The selection of a provider that holds nothing else: it tells the listeners
/// of the provider each time what is picked, or known of it, changes. It rests
/// while nobody listens, and ends with the provider.
LibrarySelection startLibrarySelection(Ref ref) {
  final selection = LibrarySelection(
    ref.watch(browseRepositoryProvider),
    onChanged: ref.notifyListeners,
  );
  ref
    ..onCancel(selection.pause)
    ..onResume(selection.resume)
    ..onDispose(selection.dispose);
  return selection;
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
  StreamSubscription<PickedTracks>? _following;
  bool _isPaused = false;
  bool _isDisposed = false;

  /// What [summary] gave since the last change.
  final _summaries = <bool, PickedItems>{};

  /// Another number after every [toggle] and [clear]. What the library changes
  /// does not count.
  int get revision => _revision;
  int _revision = 0;

  bool get isEmpty => _picks.values.every((picked) => picked.isEmpty);

  /// The picked rows of [kind], by `LibraryItem.id`.
  Set<String> idsOf(MediaKind kind) => {..._picks[kind]!.keys};

  /// Picks [item] of a list of [kind], or takes the pick back.
  void toggle(MediaKind kind, LibraryItem item) {
    final picked = _picks[kind]!;
    if (picked.remove(item.id) == null) picked[item.id] = item;
    _follow();
  }

  /// Takes every pick back.
  void clear() {
    for (final picked in _picks.values) {
      picked.clear();
    }
    _follow();
  }

  /// The list of [kind] now has [rows], in this order. The picks among them
  /// come in that order, before the others of their kind.
  void showRows(MediaKind kind, List<LibraryItem> rows) => _rows[kind] = rows;

  /// What is picked. With [downloadedOnly] an artist or album stands for its
  /// downloaded tracks only.
  PickedItems summary({required bool downloadedOnly}) =>
      _summaries[downloadedOnly] ??= _summarize(downloadedOnly: downloadedOnly);

  PickedItems _summarize({required bool downloadedOnly}) {
    final known = _known;
    final items = _picks.values.expand((picked) => picked.values);
    final tracks = <String>{};
    var isCounted = true;
    var isRead = isEmpty || known != null;
    for (final item in items) {
      final found = _tracksOf(item, known, downloadedOnly: downloadedOnly);
      if (found == null) isRead = false;
      if (found == null && item is! TrackItem) isCounted = false;
      tracks.addAll(found ?? [if (item is TrackItem) item.id]);
    }
    return PickedItems(
      counts: {
        for (final MapEntry(key: kind, value: picked) in _picks.entries)
          if (picked.isNotEmpty) kind: picked.length,
      },
      trackCount: isCounted ? tracks.length : null,
      downloadedCount: isRead
          ? tracks.where((uuid) => known!.downloaded.contains(uuid)).length
          : null,
    );
  }

  /// Gives a read of the picked tracks, each once: those of the artists, of the
  /// albums, the singles and then the tracks. Inside a kind the picks among the
  /// rows of [showRows] come first and then the others as they were picked; an
  /// artist or album has its own order, and [downloadedOnly] is as in
  /// [summary].
  ///
  /// Every read takes the picks and their order as they are at this call, and
  /// the tracks as the library has them when it runs.
  Future<List<TrackUI>> Function() trackReader({required bool downloadedOnly}) {
    final ids = _ids;
    final items = [for (final kind in MediaKind.values) ..._inOrder(kind)];
    return () async {
      final found = await _library.getPickedTracks(ids);
      final uuids = {
        for (final item in items)
          ...?_tracksOf(item, found, downloadedOnly: downloadedOnly),
      };
      return _library.getTracksByUuids([...uuids]);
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
    PickedTracks? known, {
    required bool downloadedOnly,
  }) {
    if (known == null) return null;
    final tracks = switch (item) {
      ArtistItem(:final artist) => known.byArtist[artist.id],
      AlbumItem(:final album) => known.byAlbum[album.id],
      TrackItem(:final id) => known.tracks.contains(id) ? [id] : null,
    };
    if (!downloadedOnly || item is TrackItem) return tracks;
    return tracks?.where(known.downloaded.contains).toList();
  }

  PickedIds get _ids {
    final items = [for (final picked in _picks.values) ...picked.values];
    return (
      artistIds: [
        for (final item in items)
          if (item case ArtistItem(:final artist)) artist.id,
      ],
      albumIds: [
        for (final item in items)
          if (item case AlbumItem(:final album)) album.id,
      ],
      uuids: {
        for (final item in items)
          if (item case TrackItem(:final id)) id,
      },
    );
  }

  /// The user has changed the picks: the library is followed for those of now,
  /// and an answer for the ones before no longer comes.
  void _follow() {
    if (_isDisposed) return;
    _revision++;
    if (isEmpty) _known = null;
    unawaited(_following?.cancel());
    _following = isEmpty
        ? null
        : _library
              .watchPickedTracks(_ids)
              .listen(_onTracks, onError: _onFailure);
    if (_isPaused) _following?.pause();
    _tell();
  }

  void _onTracks(PickedTracks tracks) {
    _known = tracks;
    for (final picked in _picks.values) {
      picked.removeWhere(
        (_, item) => _tracksOf(item, tracks, downloadedOnly: false) == null,
      );
    }
    _tell();
  }

  /// What was known stays. The next change of the library is read again.
  void _onFailure(Object error, StackTrace stack) {
    // Only the type: an error's text can carry paths or SQL.
    debugPrint('reading the picked tracks failed: ${error.runtimeType}');
  }

  void _tell() {
    _summaries.clear();
    _onChanged();
  }

  /// Follows the library no more until [resume].
  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _following?.pause();
  }

  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _following?.resume();
  }

  void dispose() {
    _isDisposed = true;
    unawaited(_following?.cancel());
  }
}

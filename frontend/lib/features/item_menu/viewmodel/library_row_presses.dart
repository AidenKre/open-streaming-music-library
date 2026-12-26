import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show protected;
import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/track_marks.dart';

/// Starts playing with the controls it is handed.
typedef PlaybackStart =
    Future<PlaybackOutcome> Function(LibraryActionControls actions);

/// The shown list of one kind.
typedef RowsOfKind = ({
  Iterable<LibraryItem> items,

  /// The marks of the artists or albums in [items], by their id.
  Map<String, CollectionMarks> collections,
});

/// What a press on a row does, for a view model that shows lists of the
/// library, one of each kind at most.
mixin LibraryRowPresses<S> on ViewModel<S> {
  @protected
  late final runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = currentState(),
  );

  /// The state of what the last `build` read.
  @protected
  S currentState();

  @protected
  bool get isDownloadedOnly;

  /// Null when no list of [kind] is shown.
  @protected
  RowsOfKind? rowsOf(MediaKind kind);

  /// The marks of the shown tracks and singles, by their uuid.
  @protected
  Map<String, TrackMarks> get trackMarks;

  /// A start that plays the list of [kind] from its shown [track] on. It can
  /// run again when another list is shown, so it holds the list of now.
  @protected
  PlaybackStart startFrom(MediaKind kind, TrackUI track);

  @protected
  void goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  /// The item [id] in the shown list of [kind]; null when there is none.
  LibraryItem? _find(MediaKind kind, String id) =>
      rowsOf(kind)?.items.where((item) => item.id == id).firstOrNull;

  bool _canPlay(MediaKind kind, LibraryItem item) =>
      rowsOf(kind)?.collections[item.id]?.canPlay ??
      trackMarks[item.id]?.canPlay ??
      false;

  void tapRow(MediaKind kind, String id) {
    final item = _find(kind, id);
    switch (item) {
      case null:
        return;
      case ArtistItem(:final scope):
        goTo(OpenArtist(scope));
      case AlbumItem(:final scope):
        goTo(OpenAlbum(scope));
      case TrackItem(:final track):
        if (!_canPlay(kind, item)) return;
        unawaited(runner.run(startFrom(kind, track)));
    }
  }

  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      _openRowMenu(kind, id, anchor);

  void _openRowMenu(MediaKind kind, String id, Rect anchor) {
    if (_find(kind, id)?.scope case final scope?) {
      final subject = LibraryItemSubject(
        scope,
        downloadedOnly: isDownloadedOnly,
      );
      goTo(OpenItemMenu(subject, anchor));
    }
  }

  void pressRowAction(MediaKind kind, String id, ItemActionKind action) {
    final item = _find(kind, id);
    if (item == null || !_canPlay(kind, item)) return;
    final downloadedOnly = isDownloadedOnly;
    if (action.enqueue case final enqueue?) {
      unawaited(
        runner.run(
          (actions) =>
              enqueue(actions, item.scope, downloadedOnly: downloadedOnly),
        ),
      );
    }
  }

  void pressRowDownload(MediaKind kind, String id) {
    final item = _find(kind, id);
    if (item is! TrackItem) return;
    if (trackMarks[id]?.offersDownload ?? false) {
      unawaited(runner.download(item.scope));
    }
  }
}

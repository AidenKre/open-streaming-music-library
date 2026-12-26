import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show protected;
import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/models/app/destination.dart';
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

  /// Those of the artists or albums in [items], by their id.
  Map<String, CollectionMarks> collections,
});

/// What a press on a row does, for a view model that shows lists of the
/// library, one of each kind at most.
mixin LibraryRowPresses<S> on ViewModel<S> {
  @protected
  late final LibraryActionRunner runner = throw UnimplementedError();

  /// The state of what the last `build` read.
  @protected
  S currentState();

  @protected
  bool get isDownloadedOnly;

  /// Null when no list of [kind] is shown.
  @protected
  RowsOfKind? rowsOf(MediaKind kind);

  /// Those of the shown tracks and singles, by their uuid.
  @protected
  Map<String, TrackMarks> get trackMarks;

  /// Plays the list of [kind] from its shown [track] on. The start can run
  /// again when another list is shown, so it holds the list of now.
  @protected
  PlaybackStart startFrom(MediaKind kind, TrackUI track);

  @protected
  void goTo(Destination page) => throw UnimplementedError();

  void tapRow(MediaKind kind, String id) => throw UnimplementedError();

  void longPressRow(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  void rightClickRow(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  void pressRowMore(MediaKind kind, String id, Rect anchor) =>
      throw UnimplementedError();

  void pressRowAction(MediaKind kind, String id, ItemActionKind action) =>
      throw UnimplementedError();

  void pressRowDownload(MediaKind kind, String id) =>
      throw UnimplementedError();
}

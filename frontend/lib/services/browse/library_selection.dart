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

  /// Another number after every [toggle] and [clear]. What the library changes
  /// does not count.
  int get revision => throw UnimplementedError();

  bool get isEmpty => throw UnimplementedError('$_library $_onChanged');

  /// The picked rows of [kind], by `LibraryItem.id`.
  Set<String> idsOf(MediaKind kind) => throw UnimplementedError();

  /// Picks [item] of a list of [kind], or takes the pick back.
  void toggle(MediaKind kind, LibraryItem item) => throw UnimplementedError();

  /// Takes every pick back.
  void clear() => throw UnimplementedError();

  /// The list of [kind] now has [rows], in this order. The picks among them
  /// come in that order, before the others of their kind.
  void showRows(MediaKind kind, List<LibraryItem> rows) =>
      throw UnimplementedError();

  /// What is picked. With [downloadedOnly] an artist or album stands for its
  /// downloaded tracks only.
  PickedItems summary({required bool downloadedOnly}) =>
      throw UnimplementedError();

  /// Gives a read of the picked tracks, each once: those of the artists, of the
  /// albums, the singles and then the tracks. Inside a kind the picks among the
  /// rows of [showRows] come first and then the others as they were picked; an
  /// artist or album has its own order, and [downloadedOnly] is as in
  /// [summary].
  ///
  /// Every read takes the picks and their order as they are at this call, and
  /// the tracks as the library has them when it runs.
  Future<List<TrackUI>> Function() trackReader({
    required bool downloadedOnly,
  }) => throw UnimplementedError();

  /// Follows the library no more until [resume].
  void pause() => throw UnimplementedError();

  void resume() => throw UnimplementedError();

  void dispose() => throw UnimplementedError();
}

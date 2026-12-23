import 'package:frontend/models/playable_list.dart';
import 'package:riverpod/riverpod.dart';

/// Whether a list has a track, and whether it has one with a usable file on
/// this device.
typedef TracksInList = ({bool any, bool downloaded});

/// The tracks a [PlayableList] stands for.
class PlayableListRepository {
  /// The uuids of the tracks of [list], each once, at its first place: every
  /// track, or with [downloadedOnly] those with a usable file. An artist or
  /// album gives its tracks in the order its own Play has. Null when a
  /// snapshot of [list] has expired.
  Future<List<String>?> trackUuids(
    PlayableList list, {
    required bool downloadedOnly,
  }) => throw UnimplementedError();

  /// What [list] has to play, live. A snapshot that has expired still counts.
  Stream<TracksInList> watchTracksIn(PlayableList list) =>
      throw UnimplementedError();
}

final playableListRepositoryProvider = Provider<PlayableListRepository>(
  (ref) => PlayableListRepository(),
);

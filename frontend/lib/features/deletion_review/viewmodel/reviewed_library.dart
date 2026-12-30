import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';

/// Some tracks as the library on this device had them when it was last read.
class ReviewedLibrary {
  ReviewedLibrary(this._repository);

  final BrowseRepository _repository;

  Map<String, TrackUI> _tracks = const {};
  bool _isUpToDate = false;
  int _reads = 0;
  Future<void> _reading = Future.value();

  /// Whether the last read went well. The tracks of the one before stay after
  /// one that failed.
  bool get isUpToDate => _isUpToDate;

  TrackUI? operator [](String uuid) => _tracks[uuid];

  /// Reads the tracks [uuids]. Where another read begins meanwhile, only that
  /// one counts, and this waits for it.
  Future<void> read(List<String> uuids) => _reading = _read(uuids, ++_reads);

  Future<void> _read(List<String> uuids, int number) async {
    List<TrackUI>? tracks;
    try {
      tracks = await _repository.getTracksByUuids(uuids);
    } catch (_) {
      // [isUpToDate] tells it.
    }
    if (number != _reads) return _reading;
    _isUpToDate = tracks != null;
    if (tracks != null) {
      _tracks = {for (final track in tracks) track.uuidId: track};
    }
  }

  /// Whether the library has [uuid] at a newer revision than [revision]. One
  /// that is not known is not newer.
  bool isAheadOf(String uuid, int? revision) {
    final now = _tracks[uuid]?.revision;
    return now != null && revision != null && now > revision;
  }
}

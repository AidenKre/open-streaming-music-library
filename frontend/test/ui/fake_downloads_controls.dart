import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/downloads_controller.dart';

class FakeDownloadsControls implements DownloadsControls {
  final calls = <String>[];

  /// How many tracks of each [redownloadDamaged] call could not be queued.
  int damagedFailures = 0;
  @override
  Future<({int failed, int total})> redownloadDamaged(
    List<TrackUI> tracks,
  ) async {
    calls.add('redownloadDamaged ${tracks.map((t) => t.uuidId).join(',')}');
    return (failed: damagedFailures, total: tracks.length);
  }

  @override
  Future<void> deleteDamaged(String uuidId) async =>
      calls.add('deleteDamaged $uuidId');
}

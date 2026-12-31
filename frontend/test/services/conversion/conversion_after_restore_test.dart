// What Convert answers when the fresh sync before it finds a server that was
// restored from an older backup.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

class _RestoredServerSync extends TrackSyncNotifier {
  @override
  Future<TrackSyncState> build() async => const TrackSyncState();

  @override
  Future<SyncLine?> syncFreshForUserAction() async =>
      const ServerRestoredLine();
}

void main() {
  test('Convert is refused with the sentence of the pages, which offers no '
      'other try', () async {
    final container = testContainer(
      db: testDatabase(),
      overrides: [
        currentTrackProvider.overrideWithValue(null),
        trackSyncProvider.overrideWith(_RestoredServerSync.new),
        appInfoProvider.overrideWith((ref) async => const AppInfo()),
      ],
    );

    final answer = await container.read(conversionServiceProvider).prepare('u');

    expect(
      answer,
      isA<ConversionRefused>().having(
        (refused) => refused.message,
        'message',
        "The server's library looks restored from an older backup. This device "
            "can't sync with it until it is reset.",
      ),
    );
  });
}

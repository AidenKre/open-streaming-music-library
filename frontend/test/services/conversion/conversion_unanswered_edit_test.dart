// Convert on a track with an edit that is not saved yet: a conflict waits for
// the person, and no sync can end it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/test_database.dart';

const _needsAnswer =
    'This track has an edit in conflict. Answer it before converting.';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Convert asks for an answer to an edit in conflict, of the track or of '
      'its album, and only to finish syncing one that waits', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(
      testDatabase(),
      server,
      overrides: [
        appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
      ],
    );
    Future<String> refusalOf(String uuid) async {
      final prep = await h.container
          .read(conversionServiceProvider)
          .prepare(uuid);
      return (prep as ConversionRefused).message;
    }

    await h.editTrack('c', {'title': 'Mine'});
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server
      ..change('c', {'title': 'Theirs'})
      ..change('b', {'genre': 'Theirs'});
    await h.outbox.flush();
    await h.editTrack('c', {'genre': 'Behind'});
    expect(await refusalOf('c'), _needsAnswer);
    expect(await refusalOf('a'), _needsAnswer);

    await h.editTrack('s', {'title': 'Mine'});
    server.http.onPatchTrack = (_, _) => trackPendingDeletion;
    expect(
      await refusalOf('s'),
      "Finish syncing this track's pending edit before converting.",
    );
  });
}

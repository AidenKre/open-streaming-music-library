// Picking again a file that was still being changed while it was read says
// so, instead of saying the file could not be read.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/upload_manager_harness.dart';

void main() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create();
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
  });
  tearDown(() => h.dispose());

  test('reselecting a file whose bytes differ from its length reports that '
      'it changed while being read', () async {
    final a = await h.file('a.flac', 'abc');
    final b = await h.file('b.flac', 'abcd');
    await h.manager.addFiles([a, b]);
    h.writeFile(a, 'abcdef');
    await h.verify();
    await h.api.putEntered(itemUuid: 'u-3');
    final rows = await h.intents();
    expect(
      rows.firstWhere((r) => r['item_uuid'] == 'u-2')['last_state'],
      UploadIntentState.sourceChanged,
    );

    // Selected with 3 bytes, then written to before it is read.
    final growing = await h.file('growing.flac', 'abc');
    h.writeFile(growing, 'abcdef');

    expect(
      await h.manager.reselect('u-2', growing),
      ReselectOutcome.changedWhileReading,
    );
  });

  test('the notice for a file that changed while being read', () {
    expect(
      reselectOutcomeText(ReselectOutcome.changedWhileReading),
      'The file changed while it was being read. Try again.',
    );
  });
}

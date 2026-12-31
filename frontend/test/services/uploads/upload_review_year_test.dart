import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_review.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  test('an import keeps the year that was typed while the date was emptied, '
      'and the draft keeps the emptied date', () async {
    final transport = FakeReviewTransport(
      answer: (_, item) async =>
          itemJson(item, state: 'committing', reviewVersion: 1),
    );
    final h = await UploadHarness.create(review: transport);
    addTearDown(h.dispose);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'review_ready', batchUuid: 'u-1');
    await h.pump();
    final review = UploadReview(
      api: h.api,
      intents: h.store,
      binding: h.binding,
      manager: h.manager,
      decisions: UploadDuplicateDecisions(),
    );
    final edit = const MetadataEdit.empty().set('year', 2001).set('date', null);

    await review.saveDraft('u-2', edit);
    expect((await review.draftOf('u-2')).toPayload(), {
      'year': 2001,
      'date': null,
    });
    await review.confirm(
      UploadItem.fromJson(
        itemJson(
          'u-2',
          batchUuid: 'u-1',
          state: 'review_ready',
          reviewVersion: 1,
        ),
      ),
      edit,
      writeTags: false,
    );
    await h.pump();

    final body = jsonDecode(transport.sent.single.frozenBodyJson) as Map;
    expect(body['edits'], {'year': 2001, 'date': '2001'});
  });
}

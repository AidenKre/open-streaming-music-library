import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

/// The server's answer to a value that breaks a limit of its request model.
ApiException _refused(String field) => ApiException(
  422,
  jsonEncode({
    'detail': [
      {
        'type': 'value_error',
        'loc': ['body', 'edits', field],
        'msg': 'refused',
      },
    ],
  }),
);

void _refusedTagTests() {
  test('a tag the server refuses as too long or too large names the limits, '
      'and does not ask to try the same values again', () async {
    for (final (field, value) in [
      ('track_number', 3000000000),
      ('title', 'a' * 1001),
    ]) {
      final h = await UploadHarness.create(
        review: FakeReviewTransport(
          answer: (_, _) async => throw _refused(field),
        ),
      );
      addTearDown(h.dispose);
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      (await h.api.putEntered()).complete(state: 'review_ready');
      final ready = UploadItem.fromJson(
        itemJson(
          'u-2',
          batchUuid: 'u-1',
          state: 'review_ready',
          reviewVersion: 1,
        ),
      );
      h.api.onGetItem = (_) async => ready;
      await h.store
          .watchPage(h.token, offset: 0, limit: 10)
          .firstWhere((rows) => rows.single.state == .reviewReady);

      await h.manager.submitReviewAction(
        'u-2',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: {
          'base_review_version': 1,
          'edits': {field: value},
          'write_tags': false,
          'acknowledged_duplicates': {
            'library_tracks': <String>[],
            'staged_items': <String>[],
          },
        },
      );
      await h.settlePass();

      final view = ReviewItemView.of(
        item: ready,
        intent: await h.store.find(h.token, 'u-2'),
        online: true,
      );
      expect(
        view.errorText,
        "The server didn't accept these tags. A text can have at most 1,000 "
        'characters, and a number can be at most 2,147,483,647.',
        reason: field,
      );
    }
  });
}

void main() {
  _refusedTagTests();
}

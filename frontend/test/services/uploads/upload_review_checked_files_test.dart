// What a read of the review does to this device's rows of files that the server
// checks: those of a ZIP and of another device, which no upload here follows.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  _decidedTests();
  _stillCheckedTests();
  _orderTests();
}

UploadItem _file(
  String uuid,
  String state, {
  String? parent,
  String? errorCode,
}) => UploadItem.fromJson(
  itemJson(
    uuid,
    batchUuid: 'u-1',
    state: state,
    reviewVersion: 1,
    parentItemUuid: parent,
    error: errorCode == null
        ? null
        : {'code': errorCode, 'message': 'It failed', 'retryable': true},
  ),
);

/// The review of the upload 'u-1' over a real store, a server that the test
/// sets, and no poll.
class _Checked {
  _Checked._(this.h, this.sent);

  static Future<_Checked> create({List<UploadItem> rows = const []}) async {
    final transport = FakeReviewTransport(
      answer: (kind, item) async => itemJson(item, state: 'committing'),
    );
    final h = await UploadHarness.create(review: transport);
    addTearDown(h.dispose);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.store.adoptChildren(h.token, rows);
    return _Checked._(h, transport.sent);
  }

  final UploadHarness h;
  final List<ReviewSend> sent;
  late final review = UploadReview(
    api: h.api,
    intents: h.store,
    binding: h.binding,
    manager: h.manager,
    decisions: UploadDuplicateDecisions(),
  );

  /// The server lists [pages], and [meanwhile] happens before it answers.
  void serves(
    List<List<UploadItem>> pages, {
    Future<void> Function()? meanwhile,
  }) => h.api.onListItems = (_, after) async {
    await meanwhile?.call();
    final page = int.parse(after ?? '0');
    return UploadItemPage(
      items: pages[page],
      nextAfter: page + 1 < pages.length ? '${page + 1}' : null,
    );
  };

  Future<void> setRow(String uuid, UploadItemState state) =>
      h.store.update(h.token, [uuid], lastState: Value(state.wireName));

  /// [file] as the review shows it.
  Future<ReviewItemView> shown(UploadItem file) async => ReviewItemView.of(
    item: file,
    intent: await h.store.find(h.token, file.itemUuid),
    online: true,
  );

  Future<(String, bool, bool)> statusOf(UploadItem file) async {
    final view = await shown(file);
    return (view.statusText, view.canConfirm, view.canCancel);
  }
}

const _decidable = ('Ready for review', true, true);
const _checking = ('Checking', false, false);

void _decidedTests() {
  test('files of a ZIP and of another device that the server has checked since '
      'can be imported and cancelled', () async {
    final c = await _Checked.create(
      rows: [
        _file('zip', 'expanded'),
        _file('in-zip', 'validating', parent: 'zip'),
        _file('elsewhere', 'receiving'),
      ],
    );
    c.serves([
      [
        _file('zip', 'expanded'),
        _file('in-zip', 'review_ready', parent: 'zip'),
        _file('elsewhere', 'review_ready'),
      ],
    ]);
    final files = await c.review.snapshot('u-1');
    expect([for (final file in files) file.itemUuid], ['in-zip', 'elsewhere']);
    for (final file in files) {
      expect(await c.statusOf(file), _decidable, reason: file.itemUuid);
    }

    await c.review.confirm(
      files.first,
      const MetadataEdit.empty(),
      writeTags: false,
    );
    await c.review.cancel('elsewhere');
    await c.h.pump();
    expect([for (final send in c.sent) send.itemUuid], ['in-zip']);
    expect((await c.h.states())['elsewhere'], 'cancelled');
  });

  test('so can files that this device has no row of, and one that has ended '
      'gets none', () async {
    final c = await _Checked.create();
    c.serves([
      [
        _file('ended', 'imported'),
        _file('elsewhere', 'review_ready'),
        _file('zip', 'expanded'),
      ],
      [_file('in-zip', 'review_ready', parent: 'zip')],
    ]);
    final files = await c.review.snapshot('u-1');
    expect([for (final file in files) file.itemUuid], ['elsewhere', 'in-zip']);

    await c.review.saveDraft(
      'elsewhere',
      const MetadataEdit.empty().set('title', 'Typed'),
    );
    expect((await c.review.draftOf('elsewhere')).values, {'title': 'Typed'});
    await c.review.skip(files.last);
    await c.review.cancel('elsewhere');
    await c.h.pump();
    expect([for (final send in c.sent) send.itemUuid], ['in-zip']);
    final states = await c.h.states();
    expect(states['elsewhere'], 'cancelled');
    expect(states.keys, isNot(contains('ended')));
  });

  test('a check that failed is shown with its reason', () async {
    final c = await _Checked.create(rows: [_file('a', 'validating')]);
    final failed = _file('a', 'failed', errorCode: 'probe_timeout');
    c.serves([
      [failed],
    ]);
    await c.review.snapshot('u-1');
    final row = await c.h.store.find(c.h.token, 'a');
    expect((row!.lastState, row.lastErrorCode), ('failed', 'probe_timeout'));
  });
}

void _stillCheckedTests() {
  test('a file that the server still checks says so, and can be decided once '
      'it is read as ready', () async {
    final c = await _Checked.create(
      rows: [_file('arrived', 'receiving'), _file('waits', 'validating')],
    );
    final files = [_file('arrived', 'validating'), _file('waits', 'receiving')];
    c.serves([files]);
    expect(await c.review.snapshot('u-1'), isEmpty);
    for (final file in files) {
      expect(await c.statusOf(file), _checking, reason: file.itemUuid);
    }

    c.h.api.onGetItem = (uuid) async => _file(uuid, 'review_ready');
    expect(await c.statusOf(await c.review.item('arrived')), _decidable);
  });
}

void _orderTests() {
  test('a read changes only rows that were checked when it began, and none '
      'that changed since', () async {
    final c = await _Checked.create(
      rows: [
        _file('checked', 'validating'),
        _file('sent-back', 'duplicate_conflict'),
        _file('confirmed', 'validating'),
        _file('importing', 'committing'),
      ],
    );
    c.serves(
      [
        [
          _file('checked', 'review_ready'),
          _file('sent-back', 'duplicate_conflict'),
          _file('confirmed', 'review_ready'),
          _file('importing', 'review_ready'),
        ],
      ],
      meanwhile: () async {
        await c.setRow('sent-back', UploadItemState.validating);
        await c.setRow('confirmed', UploadItemState.reviewSubmitted);
      },
    );
    await c.review.snapshot('u-1');
    expect(await c.h.states(), {
      'checked': 'review_ready',
      'sent-back': 'validating',
      'confirmed': 'review_submitted',
      'importing': 'committing',
    });
  });

  test('the read of one file does neither', () async {
    final c = await _Checked.create(
      rows: [
        _file('checked', 'validating'),
        _file('sent-back', 'duplicate_conflict'),
        _file('confirmed', 'validating'),
      ],
    );
    c.h.api.onGetItem = (uuid) async {
      if (uuid == 'sent-back') {
        await c.setRow(uuid, UploadItemState.validating);
        return _file(uuid, 'duplicate_conflict');
      }
      if (uuid == 'confirmed') {
        await c.setRow(uuid, UploadItemState.reviewSubmitted);
      }
      return _file(uuid, 'review_ready');
    };
    for (final uuid in ['checked', 'sent-back', 'confirmed']) {
      await c.review.item(uuid);
    }
    expect(await c.h.states(), {
      'checked': 'review_ready',
      'sent-back': 'validating',
      'confirmed': 'review_submitted',
    });
  });
}

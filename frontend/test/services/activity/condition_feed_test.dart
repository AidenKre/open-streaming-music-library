import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/upload_activity.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

/// The feed over the real adapters, with the conditions for a test to steer.
class _Feed {
  _Feed() {
    _container.listen(activityFeedProvider, (_, _) {});
  }

  final _fakes = ActivityFakes();
  late final ProviderContainer _container = _fakes.container();

  ConditionFakes get conditions => _fakes.conditions;

  Future<List<ActivityItem>> items() async {
    await _container.pump();
    return _container.read(activityFeedProvider);
  }

  Future<List<String>> titles() async => [
    for (final item in await items()) item.title,
  ];

  void dismiss(String id) =>
      _container.read(activityFeedCommandsProvider).dismissFromBanner(id);
}

void _blockedTests() {
  test('a server that blocks the app while it is offline leaves one item, '
      'which follows the reason', () async {
    final feed = _Feed();
    feed.conditions.offline = true;
    expect(await feed.titles(), ['Offline']);

    feed.conditions.blocked = ServerBlockedReason.signedOut;
    final signedOut = (await feed.items()).single;
    expect(signedOut.title, 'Signed out');
    expect(signedOut.cleared, isFalse);

    feed.conditions.blocked = ServerBlockedReason.differentServer;
    final otherServer = (await feed.items()).single;
    expect(otherServer.id, signedOut.id);
    expect(otherServer.title, 'Different server');
    expect(
      otherServer.detail,
      'This library belongs to another server. Network features are paused.',
    );
  });
}

void _staleDownloadTests() {
  test('switching the notice of stale downloads off takes its item away, '
      'and on brings it back', () async {
    final feed = _Feed();
    feed.conditions.staleDownloads = 1;
    const title =
        '1 downloaded track changed on the server since you downloaded it '
        '(audio, tags, or artwork).';
    expect(await feed.titles(), [title]);

    await feed.conditions.notifyOfStaleDownloads(false);
    expect(await feed.titles(), isEmpty);
    feed.conditions.staleDownloads = 2;
    expect(await feed.titles(), isEmpty);

    feed.conditions.staleDownloads = 1;
    await feed.conditions.notifyOfStaleDownloads(true);
    expect(await feed.titles(), [title]);
  });

  test('switching it off also takes away the item of downloads that were '
      'stale', () async {
    final feed = _Feed();
    feed.conditions.staleDownloads = 1;
    await feed.items();
    feed.conditions.staleDownloads = 0;
    expect(await feed.titles(), ['No changed downloads to review']);
    await feed.conditions.notifyOfStaleDownloads(false);
    expect(await feed.titles(), isEmpty);
  });
}

void _editTests() {
  test('edits to answer and edits that wait are two items, and the waiting '
      'one opens the edits only while the server has a sentence', () async {
    final feed = _Feed();
    void edits(List<String> waitingFor) => feed.conditions.edits(
      pending: 2,
      conflicted: 1,
      rejected: 1,
      waitingFor: waitingFor,
    );

    edits(const []);
    expect(await feed.titles(), ['1 conflict • 1 rejected', '2 edits pending']);
    expect((await feed.items()).last.destination, isNull);

    edits(['The disk is full.']);
    final waiting = (await feed.items()).last;
    expect(waiting.title, '2 edits pending');
    expect(waiting.detail, 'The disk is full.');
    expect(waiting.destination, const OpenEditConflict());

    edits(const []);
    expect((await feed.items()).last.detail, isNull);
    expect((await feed.items()).last.destination, isNull);
  });
}

void _stuckEditTests() {
  test('the closed banner of a waiting edit is shown again once the server '
      'says what the edit waits for, and only then', () async {
    final feed = _Feed();
    Future<bool> closed() async =>
        (await feed.items()).single.dismissedFromBanner;

    feed.conditions.edits(pending: 1);
    feed.dismiss((await feed.items()).single.id);
    feed.conditions.edits(pending: 2);
    expect(await closed(), isTrue);

    feed.conditions.edits(pending: 2, waitingFor: ['The disk is full.']);
    expect(await closed(), isFalse);

    feed.dismiss((await feed.items()).single.id);
    feed.conditions.edits(pending: 3, waitingFor: ['The disk is full.']);
    expect(await closed(), isTrue);
  });
}

void _uploadTests() {
  test('a possible duplicate is counted in its own item, not among the '
      'uploads that need attention', () {
    final fakes = ActivityFakes();
    final container = fakes.container();
    final overview = uploadsInStates({
      ServerItemState.failed: 1,
      ServerItemState.duplicateConflict: 1,
      ServerItemState.reviewReady: 3,
    });
    container.read(fakes.overview.notifier).set(overview);

    expect(
      {
        for (final item in [
          ...container.read(uploadActivityProvider),
          ...container.read(possibleDuplicatesActivityProvider),
        ])
          item.id: item.title,
      },
      {
        'upload:attention': '1 upload needs attention',
        'upload:review': '3 uploads ready for review',
        'upload:duplicates': '1 upload is a possible duplicate',
      },
    );
    expect(
      overview.counts.summaryText,
      '5 files · 3 ready for review · 2 need attention',
    );

    container
        .read(fakes.overview.notifier)
        .set(uploadsInStates({ServerItemState.duplicateConflict: 2}));
    expect(container.read(uploadActivityProvider), isEmpty);
  });
}

void _librarySyncTests() {
  const sentence = 'The library of this server is being repaired.';

  test('a refused library sync keeps its item, closed banner included, while '
      'the next sync runs and while offline', () async {
    final feed = _Feed();
    feed.conditions.sync(LibrarySyncStatus.failed, refusal: sentence);
    final refused = (await feed.items()).single;
    feed.dismiss(refused.id);
    final dismissed = await feed.items();
    expect(dismissed.single.dismissedFromBanner, isTrue);

    feed.conditions.sync(LibrarySyncStatus.syncing);
    expect(await feed.items(), dismissed);
    feed.conditions.sync(LibrarySyncStatus.failed, refusal: sentence);
    expect(await feed.items(), dismissed);

    // Offline the status says nothing of the last sync.
    feed.conditions
      ..offline = true
      ..sync(LibrarySyncStatus.idle);
    expect((await feed.items()).first, dismissed.single);
  });

  test('a library sync that then fails in another way leaves no item, as the '
      'library does not sync again', () async {
    final feed = _Feed();
    feed.conditions.sync(LibrarySyncStatus.failed, refusal: sentence);
    expect(await feed.items(), hasLength(1));
    feed.conditions.sync(LibrarySyncStatus.failed);
    expect(await feed.items(), isEmpty);
  });
}

void _restoredServerTests() {
  const refusal = 'The library of this server is being repaired.';
  const restored =
      "The server's library looks restored from an older backup. This device "
      "can't sync with it until it is reset.";

  test('a server restored after a refusal has a banner of its own, though '
      'the one of the refusal was closed', () async {
    final feed = _Feed();
    feed.conditions.sync(LibrarySyncStatus.failed, refusal: refusal);
    feed.dismiss((await feed.items()).single.id);
    feed.conditions.sync(LibrarySyncStatus.syncing);
    await feed.items();

    feed.conditions.sync(LibrarySyncStatus.serverRestored);
    final item = (await feed.items()).single;
    expect(item.detail, restored);
    expect(item.dismissedFromBanner, isFalse);
  });

  test('a refusal and a restored server never stand as over while the other '
      'one or another failure keeps the library from syncing', () async {
    final feed = _Feed();
    Future<List<(String, bool)>> entries() async => [
      for (final item in await feed.items()) (item.id, item.cleared),
    ];
    const refused = [('library:sync', false)];
    const restoredServer = [('library:restored', false)];

    feed.conditions.sync(LibrarySyncStatus.failed, refusal: refusal);
    expect(await entries(), refused);
    feed.conditions.sync(LibrarySyncStatus.serverRestored);
    expect(await entries(), restoredServer);
    feed.conditions.sync(LibrarySyncStatus.failed, refusal: refusal);
    expect(await entries(), refused);

    feed.conditions.sync(LibrarySyncStatus.idle);
    expect(await feed.titles(), ['The library syncs again']);
    feed.conditions.sync(LibrarySyncStatus.serverRestored);
    expect(await entries(), restoredServer);

    feed.conditions.sync(LibrarySyncStatus.failed);
    expect(await entries(), isEmpty);
  });
}

void main() {
  _blockedTests();
  _staleDownloadTests();
  _editTests();
  _stuckEditTests();
  _uploadTests();
  _librarySyncTests();
  _restoredServerTests();
}

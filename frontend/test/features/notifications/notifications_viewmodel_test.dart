import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/services/deletion/delete_job.dart';

import '../../helpers/activity_fakes.dart';
import 'notifications_harness.dart';

void main() {
  _rowTests();
  _bellTests();
  _bannerTests();
  _laterFailureTests();
  _leavingTests();
  _popupTests();
}

void _rowTests() {
  test('a row has the title, the detail and the progress of its notification, '
      'and no progress while it is not known', () async {
    final h = NotificationsHarness();
    await h.downloadAt(0.25);
    await h.offline(true);
    // Downloads are paused while offline.
    expect(h.state.rows, const [
      NotificationRow(
        id: 'offline',
        severity: ActivitySeverity.warning,
        title: 'Offline',
        detail: 'Only downloaded tracks can play',
        progress: null,
        isOver: false,
        leadsSomewhere: true,
      ),
      NotificationRow(
        id: 'download:active',
        severity: ActivitySeverity.info,
        title: 'Download paused: 1 track',
        detail: null,
        progress: null,
        isOver: false,
        leadsSomewhere: true,
      ),
    ]);

    await h.offline(false);
    expect(h.state.rows, const [
      NotificationRow(
        id: 'download:active',
        severity: ActivitySeverity.info,
        title: 'Downloading 1 track',
        detail: null,
        progress: 0.25,
        isOver: false,
        leadsSomewhere: true,
      ),
      NotificationRow(
        id: 'offline',
        severity: ActivitySeverity.warning,
        title: 'The server can be reached again',
        detail: null,
        progress: null,
        isOver: true,
        leadsSomewhere: false,
      ),
    ]);
  });
}

void _bellTests() {
  test('the bell has no number without a notification, and else the number of '
      'rows in the pop-up after each command', () async {
    final h = NotificationsHarness();
    void showsRows(int count) {
      expect(h.state.rows, hasLength(count));
      expect(h.state.bellCount, count == 0 ? isNull : count);
    }

    showsRows(0);
    h.commands.openPopup();
    showsRows(0);
    h.commands.closePopup();

    await h.downloads(waiting: 2, failed: 1);
    await h.offline(true);
    showsRows(3);
    h.commands.dismissBanner('download:failed');
    showsRows(3);
    h.commands.dismissMoreBanners();
    showsRows(3);
    await h.downloads();
    showsRows(2);
    h.commands.openPopup();
    showsRows(2);
    // Closes the pop-up, and with it what is over.
    h.commands.openItem('offline');
    showsRows(1);
    h.commands.closePopup();
    showsRows(1);
    await h.offline(false);
    showsRows(1);
    h.commands.openPopup();
    showsRows(1);
    h.commands.closePopup();
    showsRows(0);
  });
}

void _bannerTests() {
  test('the banner is the most severe notification, the first that came among '
      'equals; the others stand behind it and in the pop-up in that order, '
      'above what is over', () async {
    final h = NotificationsHarness();
    expect(h.state.banner, isNull);
    await h.edits(rejected: 1);
    await h.edits(pending: 1);
    await h.offline(true);
    await h.uploads(readyForReview: 2);
    await h.downloads(failed: 1);
    await h.edits(pending: 1, rejected: 2);
    await h.offline(false);

    expect(h.state.banner?.title, '2 edits rejected');
    expect(
      [for (final row in h.state.moreBanners) row.title],
      ['1 download failed', '1 edit pending', '2 uploads ready for review'],
    );
    expect(h.titles, [
      '2 edits rejected',
      '1 download failed',
      '1 edit pending',
      '2 uploads ready for review',
      'The server can be reached again',
    ]);
  });

  test('a closed banner shows again when its notification becomes more '
      'severe, and after a new start of the app', () async {
    final h = NotificationsHarness();
    await h.deletion(DeleteJobPhase.running);
    h.commands.dismissBanner('deletion:op');
    await h.deletion(DeleteJobPhase.accepted);
    expect(h.state.banner, isNull);

    await h.deletion(DeleteJobPhase.failed);
    expect(h.state.banner?.title, 'Could not delete 3 tracks');

    h.commands.dismissBanner('deletion:op');
    expect(h.state.banner, isNull);
    final restarted = NotificationsHarness();
    await restarted.deletion(DeleteJobPhase.failed);
    expect(restarted.state.banner?.title, 'Could not delete 3 tracks');
  });
}

void _laterFailureTests() {
  test('the closed banner of failed downloads is there again once another one '
      'fails, and names them all', () async {
    final h = NotificationsHarness();
    await h.downloads(failed: 2);
    h.commands.dismissBanner('download:failed');
    await h.downloads(waiting: 1, failed: 2);
    expect(h.state.banner?.title, 'Downloading 1 track');

    await h.downloads(failed: 3);
    expect(h.state.banner?.title, '3 downloads failed');
  });
}

/// Something that starts and ends, and its title once it is over.
typedef _Case = ({
  String id,
  Future<void> Function(NotificationsHarness h) start,
  Future<void> Function(NotificationsHarness h) end,
  String endedTitle,
});

final _Case _downloadsUnderWay = (
  id: 'download:active',
  start: (h) => h.downloads(waiting: 1),
  end: (h) => h.downloads(),
  endedTitle: 'Downloads ended',
);

final _Case _failedDownloads = (
  id: 'download:failed',
  start: (h) => h.downloads(failed: 2),
  end: (h) => h.downloads(),
  endedTitle: 'No failed downloads left',
);

final _Case _offline = (
  id: 'offline',
  start: (h) => h.offline(true),
  end: (h) => h.offline(false),
  endedTitle: 'The server can be reached again',
);

void _leavingTests() {
  test('what is over stays, without a banner, until a pop-up that showed it is '
      'closed; a condition or a count whose banner was closed leaves at '
      'once', () async {
    for (final (item, bannerClosed, staysOver) in [
      (_downloadsUnderWay, true, true),
      (_downloadsUnderWay, false, true),
      (_failedDownloads, true, false),
      (_failedDownloads, false, true),
      (_offline, true, false),
      (_offline, false, true),
    ]) {
      final reason = '${item.id}, banner closed: $bannerClosed';
      final h = NotificationsHarness();
      await item.start(h);
      expect(h.state.banner?.id, item.id, reason: reason);
      if (bannerClosed) h.commands.dismissBanner(item.id);
      await item.end(h);

      expect(h.titles, [if (staysOver) item.endedTitle], reason: reason);
      expect(h.state.banner, isNull, reason: reason);
      h.commands
        ..openPopup()
        ..closePopup();
      expect(h.state.rows, isEmpty, reason: reason);
    }
  });

  test('beside each other, an upload run whose banner was closed stays when it '
      'is over, and the uploads to review leave', () async {
    final h = NotificationsHarness();
    await h.uploads(
      runs: [
        uploadRun(
          'run',
          label: 'Jazz',
          filesFound: 2,
          filesPrepared: 2,
          queued: 1,
        ),
      ],
      readyForReview: 1,
    );
    expect(h.titles, ['Uploading Jazz', '1 upload ready for review']);
    h.commands
      ..dismissMoreBanners()
      ..dismissBanner('upload:run');
    await h.uploads();
    expect(h.titles, ['Upload of Jazz ended']);
  });
}

void _popupTests() {
  test('what ends while the pop-up is closed waits for the next one; what ends '
      'while it is open stays until it closes', () async {
    final h = NotificationsHarness();
    await h.offline(true);
    await h.downloads(waiting: 1);
    h.commands
      ..openPopup()
      ..closePopup();
    await h.downloads();
    // A pop-up that is not open cannot be closed.
    h.commands.closePopup();
    expect(h.titles, ['Offline', 'Downloads ended']);

    h.commands.openPopup();
    expect(h.state.isPopupOpen, isTrue);
    await h.offline(false);
    expect(h.titles, ['The server can be reached again', 'Downloads ended']);

    h.commands.closePopup();
    expect(h.state.isPopupOpen, isFalse);
    expect(h.state.rows, isEmpty);
  });

  test('closing the pop-up removes only what is over: what still holds stays '
      'with its banner', () async {
    final h = NotificationsHarness();
    await h.downloads(waiting: 1, failed: 1);
    await h.offline(true);
    h.commands.openPopup();
    await h.downloads(failed: 1);
    expect(h.titles, ['1 download failed', 'Offline', 'Downloads ended']);

    h.commands.closePopup();
    expect(h.titles, ['1 download failed', 'Offline']);
    expect(h.state.banner?.title, '1 download failed');
    expect(h.state.moreBanners.single.title, 'Offline');
  });

  test('downloads that end say so, and started again before the pop-up is '
      'closed they are one row, which stays', () async {
    final h = NotificationsHarness();
    await h.downloads(waiting: 1);
    h.commands.openPopup();
    await h.downloads();
    expect(h.titles, ['Downloads ended']);

    await h.downloads(waiting: 2);
    expect(h.titles, ['Downloading 2 tracks']);
    h.commands.closePopup();
    expect(h.titles, ['Downloading 2 tracks']);
    expect(h.state.banner?.title, 'Downloading 2 tracks');
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';

import 'notifications_harness.dart';

void main() {
  _dismissBannerTests();
  _dismissMoreTests();
  _openItemTests();
  _leavingThePopupTests();
  _attentionTests();
}

void _dismissBannerTests() {
  test('closing the banner shows the next most severe one, and the pop-up '
      'keeps its rows', () async {
    final h = NotificationsHarness();
    await h.downloads(waiting: 1, failed: 1);
    await h.offline(true);
    final rows = h.state.rows;

    for (final (id, next, more) in [
      ('download:failed', 'Offline', 1),
      ('offline', 'Download paused: 1 track', 0),
      ('download:active', null, 0),
    ]) {
      expect(h.state.banner?.id, id);
      h.commands.dismissBanner(id);
      expect(h.state.banner?.title, next);
      expect(h.state.moreBanners, hasLength(more));
      expect(h.state.rows, rows);
    }
  });

  test('closing a banner whose notification is over by then, or has gone, '
      'leaves the pop-up as it is', () async {
    final h = NotificationsHarness();
    await h.downloads(waiting: 1);
    await h.downloads();
    h.commands
      ..dismissBanner('download:active')
      ..dismissBanner('offline');
    expect(h.titles, ['Downloads ended']);
  });
}

void _dismissMoreTests() {
  test('closing the row of the other banners closes one, two or none of them, '
      'never the banner itself, and the pop-up keeps its rows', () async {
    for (final behind in [2, 1, 0]) {
      final h = NotificationsHarness();
      await h.offline(true);
      if (behind > 0) await h.downloads(waiting: 1);
      if (behind > 1) await h.edits(pending: 1);
      final rows = h.state.rows;
      expect(h.state.moreBanners, hasLength(behind));

      h.commands.dismissMoreBanners();
      expect(h.state.moreBanners, isEmpty, reason: '$behind behind it');
      expect(h.state.banner?.title, 'Offline', reason: '$behind behind it');
      expect(h.state.rows, rows, reason: '$behind behind it');
      expect(rows, hasLength(behind + 1));
    }
  });
}

void _openItemTests() {
  test('pressing a row opens where it leads once; one that leads nowhere, is '
      'over or has gone opens nothing', () async {
    final h = NotificationsHarness();
    await h.edits(pending: 1);
    await h.downloads(failed: 1);
    await h.offline(true);
    await h.offline(false);
    h.commands.openPopup();
    expect(
      {for (final row in h.state.rows) row.id: row.leadsSomewhere},
      {'download:failed': true, 'edit:waiting': false, 'offline': false},
    );

    h.commands
      ..openItem('edit:waiting')
      ..openItem('offline')
      ..openItem('deletion:gone');
    expect(h.effects, isEmpty);
    expect(h.state.isPopupOpen, isTrue);

    h.commands.openItem('download:failed');
    expect(h.effects, const [DestinationEffect(OpenDownloads())]);
  });
}

void _leavingThePopupTests() {
  test('pressing a row closes the pop-up and takes what is over with it, then '
      'opens where the row leads', () async {
    final h = NotificationsHarness();
    await h.downloads(failed: 1);
    await h.offline(true);
    await h.offline(false);
    h.commands.openPopup();
    expect(h.state.rows, hasLength(2));

    h.commands.openItem('download:failed');

    expect(h.state.isPopupOpen, isFalse);
    expect(h.titles, ['1 download failed']);
    expect(h.effects, const [DestinationEffect(OpenDownloads())]);
  });
}

void _attentionTests() {
  test('the sentence about the number counts every row, also one whose banner '
      'is closed', () async {
    final h = NotificationsHarness();
    expect(h.state.attentionText, 'Nothing needs your attention');
    await h.offline(true);
    expect(h.state.attentionText, '1 needs your attention');
    await h.downloads(waiting: 1, failed: 1);
    h.commands.dismissBanner('offline');
    expect(h.state.attentionText, '3 need your attention');
  });
}

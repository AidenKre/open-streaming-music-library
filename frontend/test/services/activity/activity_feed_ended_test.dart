import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';

import '../../helpers/activity_fakes.dart';

/// The ids that stand for work; the others are conditions.
const _work = {'c', 'd', 'w'};

ActivityItem _report(String id) => ActivityItem(
  id: id,
  kind: ActivityKind.offline,
  severity: ActivitySeverity.warning,
  title: '$id holds',
  detail: 'A sentence about $id',
  destination: const OpenDownloads(),
  endedTitle: '$id is over',
  isWork: _work.contains(id),
  progress: 0.5,
);

ActivityItem _over(String id) => ActivityItem(
  id: id,
  kind: ActivityKind.offline,
  severity: ActivitySeverity.warning,
  title: '$id is over',
  endedTitle: '$id is over',
  isWork: _work.contains(id),
  cleared: true,
);

/// The feed over one made-up adapter and the ids it withdraws.
class _Feed {
  _Feed() {
    _container.listen(activityFeedProvider, (_, _) {});
  }

  final _reports = testValue(const <ActivityItem>[]);
  final _withdrawn = testValue(const <String>{});
  late final _container = ProviderContainer.test(
    overrides: [
      activitySourcesProvider.overrideWithValue([
        Provider((ref) => ref.watch(_reports)),
      ]),
      activityWithdrawnIdsProvider.overrideWith((ref) => ref.watch(_withdrawn)),
    ],
  );

  List<ActivityItem> get items => _container.read(activityFeedProvider);

  Future<void> report(
    Iterable<String> ids, {
    Set<String> withdrawn = const {},
  }) async {
    _container.read(_reports.notifier).set([for (final id in ids) _report(id)]);
    _container.read(_withdrawn.notifier).set(withdrawn);
    await _container.pump();
  }

  /// Leaves the report as it is, the same list.
  Future<void> withdraw(Set<String> ids) async {
    _container.read(_withdrawn.notifier).set(ids);
    await _container.pump();
  }

  void dismiss(String id) =>
      _container.read(activityFeedCommandsProvider).dismissFromBanner(id);

  void removeEnded(Iterable<String> ids) =>
      _container.read(activityFeedCommandsProvider).removeEnded(ids);
}

void _endedTests() {
  test('a condition that is over stands under its ended title until it is '
      'removed, and under its first title when it is back', () async {
    final feed = _Feed();
    await feed.report(['a', 'b']);
    await feed.report(['b']);
    expect(feed.items, [_over('a'), _report('b')]);

    await feed.report(['a', 'b']);
    expect(feed.items, [_report('a'), _report('b')]);

    await feed.report(['b']);
    feed.removeEnded(['a']);
    expect(feed.items, [_report('b')]);
  });

  test('closing a banner never removes what is over, and removing what is '
      'over leaves what still holds as it was', () async {
    final feed = _Feed();
    await feed.report(['a', 'b', 'c', 'd']);
    feed.dismiss('d');
    await feed.report(['b', 'd']);
    final before = [
      _over('a'),
      _report('b'),
      _over('c'),
      _report('d').flagged(cleared: false, dismissedFromBanner: true),
    ];
    expect(feed.items, before);

    feed
      ..dismiss('a')
      ..removeEnded(const [])
      ..removeEnded(['b', 'd', 'unknown']);
    expect(feed.items, before);

    feed.removeEnded(['c', 'b', 'a']);
    expect(feed.items, [before[1], before[3]]);
  });
}

void _closedBannerTests() {
  test('a condition whose banner was closed leaves when it is over; work '
      'stays as over until it is removed', () async {
    final feed = _Feed();
    await feed.report(['w', 'a', 'b']);
    feed
      ..dismiss('w')
      ..dismiss('a');
    await feed.report([]);
    expect(feed.items, [_over('w'), _over('b')]);

    feed.removeEnded(['w']);
    expect(feed.items, [_over('b')]);
  });

  test('work whose banner was closed is one new run when it comes back, with '
      'its first title and a banner', () async {
    final feed = _Feed();
    await feed.report(['w', 'b']);
    feed.dismiss('w');
    await feed.report(['b']);
    await feed.report(['b', 'w']);
    expect(feed.items, [_report('w'), _report('b')]);
  });
}

void _withdrawnTests() {
  test('a withdrawn item is dropped at once, whether it holds or is over; '
      'the others stay', () async {
    final feed = _Feed();
    await feed.report(['a', 'b', 'c']);
    await feed.report(['a', 'c']);
    expect(feed.items, [_report('a'), _over('b'), _report('c')]);
    await feed.report([], withdrawn: {'a', 'b'});
    expect(feed.items, [_over('c')]);
  });

  test(
    'an item is withdrawn also when no adapter changes its report',
    () async {
      final feed = _Feed();
      await feed.report(['a']);
      await feed.report([]);
      expect(feed.items, [_over('a')]);
      await feed.withdraw({'a'});
      expect(feed.items, isEmpty);
    },
  );
}

void _manyStepsTests() {
  test('over many reports the feed holds each reported item once, as '
      'reported, and besides them only items that are over', () async {
    final random = Random(7);
    const ids = ['a', 'b', 'c', 'd'];
    final feed = _Feed();
    for (var step = 0; step < 300; step++) {
      final before = feed.items;
      final reported = ids.where((_) => random.nextBool()).toList()
        ..shuffle(random);
      final withdrawn = {
        for (final id in ids)
          if (!reported.contains(id) && random.nextInt(4) == 0) id,
      };
      await feed.report(reported, withdrawn: withdrawn);

      final items = {for (final item in feed.items) item.id: item};
      expect(items, hasLength(feed.items.length), reason: 'step $step');
      for (final id in ids) {
        final old = before.where((item) => item.id == id).firstOrNull;
        final item = items[id];
        if (reported.contains(id)) {
          expect(
            item,
            _report(id).flagged(
              cleared: false,
              dismissedFromBanner: old?.dismissedFromBanner ?? false,
            ),
            reason: 'step $step',
          );
        } else {
          final stays =
              old != null &&
              (_work.contains(id) || !old.dismissedFromBanner) &&
              !withdrawn.contains(id);
          expect(item, stays ? _over(id) : null, reason: 'step $step');
        }
      }
      if (random.nextInt(3) == 0) feed.dismiss(ids[random.nextInt(4)]);
      if (random.nextInt(4) == 0) feed.removeEnded([ids[random.nextInt(4)]]);
    }
  });
}

void main() {
  _endedTests();
  _closedBannerTests();
  _withdrawnTests();
  _manyStepsTests();
}

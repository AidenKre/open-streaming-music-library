import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';

import '../../helpers/activity_fakes.dart';

ActivityItem _item(
  String id, {
  String title = 'Working',
  ActivitySeverity severity = ActivitySeverity.info,
  double? progress,
  bool cleared = false,
  bool dismissed = false,
}) => ActivityItem(
  id: id,
  kind: ActivityKind.download,
  severity: severity,
  title: title,
  destination: const OpenDownloads(),
  progress: progress,
  cleared: cleared,
  dismissedFromBanner: dismissed,
);

/// The feed over two sources the test drives.
class _Feed {
  _Feed({List<ActivityItem> initial = const []})
    : _first =
          NotifierProvider<TestValue<List<ActivityItem>>, List<ActivityItem>>(
            () => TestValue(initial),
          );

  final NotifierProvider<TestValue<List<ActivityItem>>, List<ActivityItem>>
  _first;
  final _second =
      NotifierProvider<TestValue<List<ActivityItem>>, List<ActivityItem>>(
        () => TestValue(const []),
      );

  /// A new container is a new launch: the sources hold what they held at
  /// construction.
  late ProviderContainer container = launch();

  ProviderContainer launch() {
    final first = Provider((ref) => ref.watch(_first));
    final second = Provider((ref) => ref.watch(_second));
    final container = ProviderContainer.test(
      overrides: [
        activitySourcesProvider.overrideWithValue([first, second]),
      ],
    );
    container.listen(activityFeedProvider, (_, _) {});
    return container;
  }

  List<ActivityItem> get items => container.read(activityFeedProvider);

  Future<void> report(List<ActivityItem> items) async {
    container.read(_first.notifier).set(items);
    await container.pump();
  }

  Future<void> reportSecond(List<ActivityItem> items) async {
    container.read(_second.notifier).set(items);
    await container.pump();
  }

  Future<void> dismiss(String id) async {
    container.read(activityFeedCommandsProvider).dismissFromBanner(id);
    await container.pump();
  }
}

void _listTests() {
  group('the list', () {
    test('holds what its sources report at the start', () {
      final feed = _Feed(initial: [_item('a'), _item('b')]);
      expect(feed.items, [_item('a'), _item('b')]);
    });

    test('keeps the order items first appeared in, across sources', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.reportSecond([_item('b')]);
      await feed.report([_item('c'), _item('a', title: 'Still working')]);
      expect(feed.items, [
        _item('a', title: 'Still working'),
        _item('b'),
        _item('c'),
      ]);
    });

    test('takes a new report of an item, progress back to unknown', () async {
      final feed = _Feed(initial: [_item('a', progress: 0.5)]);
      feed.items;
      await feed.report([
        _item('a', title: 'Failed', severity: ActivitySeverity.error),
      ]);
      expect(feed.items, [
        _item('a', title: 'Failed', severity: ActivitySeverity.error),
      ]);
      expect(feed.items.single.progress, isNull);
    });
  });
}

void _leavingTests() {
  group('leaving', () {
    test('a cleared item that was not dismissed stays, marked cleared, with '
        'no progress', () async {
      final feed = _Feed(initial: [_item('a', progress: 0.5), _item('b')]);
      feed.items;
      await feed.report([_item('b')]);
      expect(feed.items, [_item('a', cleared: true), _item('b')]);
      expect(feed.items.first.progress, isNull);
    });

    test('a dismissed item stays while its condition holds', () async {
      final feed = _Feed(initial: [_item('a'), _item('b')]);
      feed.items;
      await feed.dismiss('a');
      expect(feed.items, [_item('a', dismissed: true), _item('b')]);
    });

    test('a dismissed item leaves once its condition clears', () async {
      final feed = _Feed(initial: [_item('a'), _item('b')]);
      feed.items;
      await feed.dismiss('a');
      await feed.report([_item('b')]);
      expect(feed.items, [_item('b')]);
    });

    test('a cleared item leaves once it is dismissed', () async {
      final feed = _Feed(initial: [_item('a'), _item('b')]);
      feed.items;
      await feed.report([_item('b')]);
      expect(feed.items, hasLength(2));
      await feed.dismiss('a');
      expect(feed.items, [_item('b')]);
    });

    test('dismissing an unknown id changes nothing', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.dismiss('nothing');
      expect(feed.items, [_item('a')]);
    });
  });
}

void _returningTests() {
  group('a condition that holds again', () {
    test('un-clears an item that stayed', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.report(const []);
      await feed.report([_item('a')]);
      expect(feed.items, [_item('a')]);
    });

    test('brings back an item that left, its banner not dismissed', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.dismiss('a');
      await feed.report(const []);
      expect(feed.items, isEmpty);
      await feed.report([_item('a')]);
      expect(feed.items, [_item('a')]);
    });

    test('keeps the dismissal across later reports', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.dismiss('a');
      await feed.report([_item('a', title: 'Still working')]);
      await feed.reportSecond([_item('b')]);
      expect(feed.items, [
        _item('a', title: 'Still working', dismissed: true),
        _item('b'),
      ]);
    });
  });
}

void _sessionTests() {
  group('the dismissal', () {
    test('lasts only for the session: after a relaunch an item whose '
        'condition still holds shows its banner again', () async {
      final feed = _Feed(initial: [_item('a')]);
      feed.items;
      await feed.dismiss('a');
      expect(feed.items.single.dismissedFromBanner, isTrue);

      feed.container.dispose();
      feed.container = feed.launch();

      expect(feed.items, [_item('a')]);
      expect(feed.items.single.dismissedFromBanner, isFalse);
    });
  });
}

void main() {
  _listTests();
  _leavingTests();
  _returningTests();
  _sessionTests();
}

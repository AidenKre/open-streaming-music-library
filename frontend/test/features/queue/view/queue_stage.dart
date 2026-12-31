import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../../ui/design/page_stage.dart' show compactWindow;
import '../../player/view/player_stage.dart' show samplePosition;
import '../fake_queue_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The entry of the row at [index] of [queueWith]. The ids sort the other way
/// round than the rows.
int entryAt(int index) => 900 - index;

/// The row at [index] of a queue whose current track is at [current].
QueueRow queueRow(
  int index, {
  required int current,
  bool isAddedByHand = false,
  bool canPlay = true,
  String? title,
  String? artist = 'Bo',
  Duration? length = const Duration(minutes: 3, seconds: 5),
}) => QueueRow(
  entryId: entryAt(index),
  stage: switch (index - current) {
    < 0 => .played,
    0 => .current,
    _ => .toCome,
  },
  number: index > current ? index - current : null,
  title: title ?? 'Song $index',
  artist: artist,
  coverArtId: null,
  length: length,
  isAddedByHand: isAddedByHand,
  canPlay: canPlay,
);

/// A queue of [played] rows, the current one, [added] rows added by hand and
/// [source] rows of its source, which stands at the current one unless [place]
/// says otherwise. 'Song 0' is the first row.
QueueState queueWith({
  int played = 0,
  int added = 2,
  int source = 3,
  QueuePlace? place,
  LoadStatus status = const ReadyStatus(),
  LoadStatus beforeStatus = const ReadyStatus(),
  LoadStatus afterStatus = const ReadyStatus(),
  Duration? queuedLength = const Duration(minutes: 28),
  bool canPlay = true,
  int? queueId,
}) => queueOf(
  [
    for (var index = 0; index <= played + added + source; index++)
      queueRow(
        index,
        current: played,
        isAddedByHand: index > played && index <= played + added,
        canPlay: canPlay,
      ),
  ],
  place: place ?? QueuePlace(played, 0),
  status: status,
  beforeStatus: beforeStatus,
  afterStatus: afterStatus,
  headings: [
    if (added > 0) QueueHeading('Added by you ($added)', index: played + 1),
    if (source > 0)
      QueueHeading('From Air · shuffled ($source)', index: played + added + 1),
  ],
  queuedCount: added + source,
  queuedLength: queuedLength,
  canClear: added > 0,
  queueId: queueId,
);

/// The queue with these [rows].
QueueState queueOf(
  List<QueueRow> rows, {
  QueuePlace? place,
  LoadStatus status = const ReadyStatus(),
  LoadStatus beforeStatus = const ReadyStatus(),
  LoadStatus afterStatus = const ReadyStatus(),
  List<QueueHeading> headings = const [],
  int? queuedCount,
  Duration? queuedLength,
  bool canClear = false,
  int? queueId,
  QueueOrigin? waitingFrom,
}) => QueueState(
  status: status,
  rows: rows,
  beforeStatus: beforeStatus,
  afterStatus: afterStatus,
  place: place,
  scrolledToCurrent: false,
  headings: headings,
  queuedCount: queuedCount,
  queuedLength: queuedLength,
  canClear: canClear,
  queueId: queueId,
  waitingFrom: waitingFrom,
);

/// A queue without a row.
QueueState noRows(LoadStatus status) => queueOf(const [], status: status);

/// The queue in one of its places over fakes: it shows the states it is handed
/// and records what the view asks for.
class QueueStage {
  QueueStage(this.tester, QueueState state, {this.placement = .tab})
    : _state = testValue(state),
      _position = testValue(samplePosition);

  final WidgetTester tester;
  final QueuePlacement placement;
  final NotifierProvider<TestValue<QueueState>, QueueState> _state;
  final NotifierProvider<TestValue<Duration>, Duration> _position;
  final commands = FakeQueueCommands();
  final _toTopCount = ValueNotifier(0);

  /// Fakes the state and the commands of the queue alone.
  List<Override> get stateOverrides => [
    queueStateProvider(
      placement,
    ).overrideWithBuild((ref, _) => ref.watch(_state)),
    queueCommandsProvider(placement).overrideWithValue(commands),
  ];

  List<Override> get overrides => [
    ...stateOverrides,
    playerPositionProvider.overrideWithBuild((ref, _) => ref.watch(_position)),
  ];

  /// Shows the queue in [window]: the page in the tab, the docked panel at its
  /// right, and for the player the section in the middle of a scroll view,
  /// below [above] pixels of something else. The frame has kept [startOffset]
  /// for the page, from the queue [startQueueId].
  Future<void> show({
    Size window = compactWindow,
    double above = 0,
    double? startOffset,
    int? startQueueId,
    ValueChanged<Object?>? onListValue,
  }) async {
    final child = switch (placement) {
      .tab => ValueListenableBuilder(
        valueListenable: _toTopCount,
        builder: (_, count, page) => PageFrameScope(
          startOffset: startOffset,
          startListValue: startQueueId,
          onListValue: onListValue,
          toTopCount: count,
          child: page!,
        ),
        child: const QueuePage(),
      ),
      .docked => OsmlLayoutBuilder(
        builder: (_, _) => const Align(
          alignment: .topRight,
          child: SizedBox(width: 414, child: QueueDockedPanel()),
        ),
      ),
      .player => OsmlLayoutBuilder(
        builder: (_, _) => CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: above)),
            const QueueSection(placement: .player),
          ],
        ),
      ),
    };
    await pumpApp(
      tester,
      child,
      surface: window,
      overrides: overrides,
      wrap: (page, overrides) => ProviderScope(
        key: UniqueKey(),
        overrides: overrides,
        child: CoverScope(
          covers: FakeCovers(),
          offline: TestOffline(false),
          child: osmlApp(.dark, page),
        ),
      ),
    );
  }

  ProviderContainer get _container =>
      ProviderScope.containerOf(tester.element(find.byType(QueueSection)));

  /// The view model hands out [state], which the next frame draws.
  void hand(QueueState state) => _container.read(_state.notifier).set(state);

  /// The tab of the queue is pressed while its page is shown.
  void pressShownTab() => _toTopCount.value++;

  /// The track has played to [position].
  void playTo(Duration position) =>
      _container.read(_position.notifier).set(position);

  ScrollPosition get scroll =>
      Scrollable.of(tester.element(find.byType(QueueSection))).position;

  /// How far the row called [title] is below the top of the window.
  double topOf(String title) => tester.getTopLeft(rowOf(title)).dy;
}

/// The row to come, or that has played, that is called [title].
Finder rowOf(String title) => find.byWidgetPredicate(
  (widget) => widget is TrackRow && widget.title == title,
  description: 'the row "$title"',
);

/// The x of the row called [title].
Finder removeOf(String title) => find.bySemanticsLabel('Remove $title');

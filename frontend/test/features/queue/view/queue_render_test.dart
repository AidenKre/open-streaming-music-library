import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_current_track.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart' show ShellTab;
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/osml_theme.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../ui/shell/sample_app_frame.dart';
import '../../library/view/library_page_stage.dart'
    show libraryFakes, libraryState;
import '../../library/view/library_render_stage.dart' show approvedAlbums;
import 'queue_stage.dart';

/// The queue in the frame of the app, with the sample content of the approved
/// pages and its parts at the places that they have there. In the tab they
/// stand 94 pixels higher: the queue is a page of its own and no sheet.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _playerTests();
  _scrolledTests();
  _changedTests();
  _statusTests();
  _largeTextTests();
}

/// The queue of the approved pages.
final _sample = _sampleOf([
  sampleLibrary.playing,
  ...sampleLibrary.queue,
], current: 0);

QueueState _sampleOf(
  List<TrackUI> tracks, {
  required int current,
  bool Function(TrackUI track)? canPlay,
  LoadStatus afterStatus = const ReadyStatus(),
  int queuedCount = 7,
  Duration queuedLength = const Duration(minutes: 28),
  QueuePlace? place,
}) {
  bool isAdded(int index) =>
      index > current && sampleLibrary.addedByListener.contains(tracks[index]);
  final added = [
    for (var index = 0; index < tracks.length; index++)
      if (isAdded(index)) index,
  ];
  final source = [
    for (var index = current + 1; index < tracks.length; index++)
      if (!isAdded(index)) index,
  ];
  return queueOf(
    [
      for (final (index, track) in tracks.indexed)
        QueueRow(
          entryId: entryAt(index),
          stage: switch (index - current) {
            < 0 => .played,
            0 => .current,
            _ => .toCome,
          },
          number: index > current ? index - current : null,
          title: track.title!,
          artist: track.artist,
          coverArtId: track.albumId! - 1,
          length: Duration(seconds: track.duration!.round()),
          isAddedByHand: isAdded(index),
          canPlay: canPlay?.call(track) ?? true,
        ),
    ],
    place: place ?? QueuePlace(current, 0),
    afterStatus: afterStatus,
    headings: [
      if (added.isNotEmpty)
        QueueHeading('Added by you (${added.length})', index: added.first),
      if (source.isNotEmpty)
        QueueHeading(
          'From Salt and Signal · shuffled (${source.length})',
          index: source.first,
        ),
    ],
    queuedCount: queuedCount,
    queuedLength: queuedLength,
    canClear: added.isNotEmpty,
  );
}

Set<int> _coversOf(QueueState state) => {
  0,
  for (final row in state.rows) ?row.coverArtId,
};

/// Draws the Queue tab of a phone as `queue_<name>_390w_<textScale>x.png`.
Future<void> _drawTab(
  WidgetTester tester,
  QueueState state, {
  required String name,
  double textScale = 1,
  String theme = 'dark',
  ToastMessage? toast,
  bool isOffline = false,
  int queueCount = 7,
  required VoidCallback expectDrawn,
}) => drawInSampleFrame(
  tester,
  const QueuePage(),
  page: 'queue',
  name: name,
  tab: ShellTab.queue,
  overrides: QueueStage(tester, state).stateOverrides,
  windows: const [compactWindow],
  theme: theme,
  textScale: textScale,
  queueCount: queueCount,
  toast: toast,
  isOffline: isOffline,
  covers: _coversOf(state),
  expectDrawn: (_) => expectDrawn(),
);

/// Draws the docked panel beside the library as `queue_<name>_1280w_1x.png`.
Future<void> _drawDocked(
  WidgetTester tester,
  QueueState state, {
  required String name,
  int queueCount = 7,
  Future<void> Function()? prepare,
  required VoidCallback expectDrawn,
}) => drawInSampleFrame(
  tester,
  const LibraryPage(),
  page: 'queue',
  name: name,
  overrides: [
    ...libraryFakes(libraryState(tab: .albums, rows: approvedAlbums)),
    ...QueueStage(tester, state, placement: .docked).stateOverrides,
  ],
  windows: const [wideWindow],
  isQueueOpen: true,
  queueCount: queueCount,
  dockedQueue: const _Panel(),
  covers: {..._coversOf(state), for (var album = 0; album < 23; album++) album},
  prepare: prepare == null ? null : (_) => prepare(),
  expectDrawn: (_) => expectDrawn(),
);

class _Panel extends StatelessWidget {
  const _Panel();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.panelAlt),
    child: const CustomScrollView(slivers: [QueueSection(placement: .docked)]),
  );
}

void _approvedTests() {
  for (final theme in ['dark', 'light']) {
    testWidgets('the $theme Queue tab', (tester) async {
      await _drawTab(
        tester,
        _sample,
        name: 'both_groups_$theme',
        theme: theme,
        expectDrawn: () {
          expectTextsAt(tester, {
            'QUEUE': const Offset(18, 15.4),
            'NOW PLAYING': const Offset(24, 102),
            'Night Drive': const Offset(76, 127),
          });
          expectButtonsAt(tester, {
            'Clear': const Rect.fromLTWH(288.8, 180, 77.2, 44),
          });
          _expectRows(
            tester,
            left: 94,
            tops: const [232, 282, 332, 382, 432, 526, 576],
            remove: 338,
          );
        },
      );
    });
  }

  testWidgets('the docked queue', (tester) async {
    await _drawDocked(
      tester,
      _sample,
      name: 'docked_dark',
      expectDrawn: () {
        expectTextsAt(tester, {
          'NOW PLAYING': const Offset(900, 174),
          'Night Drive': const Offset(952, 199),
        });
        expectButtonsAt(tester, {
          'Clear': const Rect.fromLTWH(1158.6, 254, 81.4, 44),
        });
        _expectRows(
          tester,
          left: 970,
          tops: const [306, 350, 394, 438, 482, 570, 614],
          remove: 1212,
        );
      },
    );
  });
}

/// How far a part may be from its approved place.
const _tolerance = 2.6;

/// Checks where the titles of the rows to come and their x stand.
void _expectRows(
  WidgetTester tester, {
  required double left,
  required List<double> tops,
  required double remove,
}) {
  for (final (index, top) in tops.indexed) {
    final title = sampleLibrary.queue[index].title!;
    expect(
      linesReading(tester, title).single.topLeft,
      offsetMoreOrLessEquals(Offset(left, top), epsilon: _tolerance),
      reason: title,
    );
    expect(
      tester.getTopLeft(removeOf(title)),
      offsetMoreOrLessEquals(Offset(remove, top - 4), epsilon: _tolerance),
      reason: 'the x of $title',
    );
  }
}

/// The section where the approved player has it, below the room of the rest.
void _playerTests() {
  for (final (window, left, right, above, tops) in const [
    (compactWindow, 0.0, 0.0, 275.0, [340.0, 390.0, 440.0]),
    (wideWindow, 532.0, 48.0, 503.0, [642.0, 686.0]),
  ]) {
    testWidgets('the queue in the player at ${window.width} px', (
      tester,
    ) async {
      final state = _sampleOf(
        sampleLibrary.queue,
        current: -1,
        place: const QueuePlace(0, 0),
      );
      await drawInSampleFrame(
        tester,
        CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: above)),
            SliverPadding(
              padding: EdgeInsets.only(left: left, right: right),
              sliver: const QueueSection(placement: .player),
            ),
          ],
        ),
        page: 'queue',
        name: 'player_dark',
        tab: ShellTab.home,
        overrides: QueueStage(
          tester,
          queueOf(
            state.rows,
            headings: state.headings,
            queuedCount: 7,
            queuedLength: state.queuedLength,
            canClear: true,
          ),
          placement: .player,
        ).stateOverrides,
        windows: [window],
        covers: _coversOf(state),
        expectDrawn: (_) {
          for (final (index, top) in tops.indexed) {
            final title = sampleLibrary.queue[index].title!;
            expect(
              linesReading(tester, title).first.top,
              closeTo(top, _tolerance),
              reason: title,
            );
          }
          expect(find.byType(QueueCurrentTrack), findsNothing);
        },
      );
    });
  }
}

/// The current track behind six of its album that have played.
final _played = [
  ...sampleLibrary.tracks.where(
    (track) =>
        track.albumId == sampleLibrary.playing.albumId &&
        track != sampleLibrary.playing &&
        !sampleLibrary.restOfAlbum.contains(track),
  ),
].take(6).toList();

void _scrolledTests() {
  testWidgets('the Queue tab scrolled up to what has played', (tester) async {
    await _drawTab(
      tester,
      _sampleOf(
        [..._played, sampleLibrary.playing, ...sampleLibrary.queue],
        current: 6,
        place: const QueuePlace(1, 20),
      ),
      name: 'played',
      expectDrawn: () {
        expect(rowOf(_played[2].title!), findsOneWidget);
        expect(removeOf(_played[2].title!), findsOneWidget);
        expect(removeOf('Night Drive'), findsNothing);
      },
    );
  });

  testWidgets('a mouse over a row of the docked queue', (tester) async {
    await _drawDocked(
      tester,
      _sample,
      name: 'hovered',
      prepare: () async {
        final mouse = await mouseAt(
          tester,
          tester.getCenter(rowOf('Tidewater')),
        );
        addTearDown(mouse.removePointer);
        await tester.pump();
      },
      expectDrawn: () => expect(removeOf('Tidewater'), findsOneWidget),
    );
  });
}

void _changedTests() {
  testWidgets('the Queue tab offline, with rows that cannot play', (
    tester,
  ) async {
    await _drawTab(
      tester,
      _sampleOf(
        [sampleLibrary.playing, ...sampleLibrary.queue],
        current: 0,
        canPlay: (track) => sampleLibrary.queue.indexOf(track).isEven,
      ),
      name: 'offline',
      isOffline: true,
      expectDrawn: () => expect(
        [
          for (final row in tester.widgetList<TrackRow>(find.byType(TrackRow)))
            if (!row.canPlay) row.number,
        ],
        [2, 4, 6],
      ),
    );
  });

  testWidgets('the Queue tab after Clear, with the toast', (tester) async {
    await _drawTab(
      tester,
      _sampleOf(
        [sampleLibrary.playing, ...sampleLibrary.restOfAlbum],
        current: 0,
        queuedCount: 2,
        queuedLength: const Duration(minutes: 8),
      ),
      name: 'cleared',
      queueCount: 2,
      toast: ToastMessage(
        '5 added tracks cleared.',
        action: ToastAction(.undo, onPressed: () {}),
      ),
      expectDrawn: () {
        expect(find.text('2 tracks · 8 min'), findsOneWidget);
        expect(find.textContaining('cleared'), findsWidgets);
        expect(rowOf('Second Sky'), findsOneWidget);
        expect(rowOf('Tidewater'), findsNothing);
      },
    );
  });

  testWidgets('the Queue tab when more rows could not be read', (tester) async {
    await _drawTab(
      tester,
      _sampleOf(
        [sampleLibrary.playing, ...sampleLibrary.queue.take(6)],
        current: 0,
        queuedCount: 300,
        queuedLength: const Duration(hours: 20),
        afterStatus: const ErrorStatus(
          message: queueRowsFailedMessage,
          canRetry: true,
        ),
      ),
      name: 'page_failed',
      queueCount: 300,
      expectDrawn: () => expect(find.byType(ListEnd), findsWidgets),
    );
  });
}

void _statusTests() {
  for (final (name, status) in const [
    ('empty', EmptyStatus()),
    ('loading', LoadingStatus()),
    ('error', ErrorStatus(message: queueLoadFailedMessage, canRetry: true)),
  ]) {
    testWidgets('the Queue tab, $name', (tester) async {
      await _drawTab(
        tester,
        noRows(status),
        name: name,
        queueCount: 0,
        expectDrawn: () {
          expect(find.byType(TrackRow), findsNothing);
          expect(find.text('Queue'), findsWidgets);
        },
      );
    });
  }

  testWidgets('the docked queue with nothing in it', (tester) async {
    await _drawDocked(
      tester,
      noRows(const EmptyStatus()),
      name: 'docked_empty',
      queueCount: 0,
      expectDrawn: () =>
          expect(find.textContaining('Nothing queued.'), findsOneWidget),
    );
  });
}

void _largeTextTests() {
  testWidgets('the Queue tab with large text', (tester) async {
    await _drawTab(
      tester,
      _sample,
      name: 'both_groups',
      textScale: 1.3,
      expectDrawn: () => expect(rowOf('Glass Harbour'), findsOneWidget),
    );
  });
}

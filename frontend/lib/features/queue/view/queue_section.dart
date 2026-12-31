import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/held_rows.dart';
import 'package:frontend/features/queue/view/queue_heads.dart';
import 'package:frontend/features/queue/view/queue_item.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The queue in one of its places, as a sliver of the scroll view it stands in:
/// the rows, or what the state says in their place. In the player it has its
/// head; the tab and the docked panel have one of their own.
///
/// It moves the scroll view to the place that the state names, and tells the
/// commands what is on screen. The rows before and after are asked for while
/// the first or the last ones that are there come near.
class QueueSection extends ConsumerStatefulWidget {
  const QueueSection({super.key, required this.placement, this.topInset = 0});

  final QueuePlacement placement;

  /// How much of the top of the scroll view is covered, at least. A pinned
  /// sliver before this one covers it only once the view has scrolled, so its
  /// height belongs in here for the first place to stand right below it.
  final double topInset;

  @override
  ConsumerState<QueueSection> createState() => _QueueSectionState();
}

class _QueueSectionState extends ConsumerState<QueueSection> {
  final _held = HeldRows();
  ScrollPosition? _position;

  /// The queue that the list stands in; at first that of the offset which the
  /// frame has kept.
  Object? _queueId;

  /// The rows that were built last.
  List<QueueRow> _rows = const [];

  /// Whether the state has changed since the last build.
  bool _isStale = false;
  bool _willReport = false;

  /// The rows around the one whose x was pressed with the focus on it, those
  /// after it first and each from the nearest, until it is gone.
  ({int entryId, List<int> around})? _removing;

  /// The entry whose x takes the focus.
  int? _focused;

  QueueCommands get _commands =>
      ref.read(queueCommandsProvider(widget.placement));

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      queueStateProvider(widget.placement),
      (_, _) => _isStale = true,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.of(context).position;
    if (_position == null) {
      final kept = PageFrameScope.startOffsetOf(context) ?? 0;
      _held.begin(atTop: kept <= 0);
      _queueId = PageFrameScope.startListValueOf(context);
    }
    if (position == _position) return;
    _position?.removeListener(_onScrolled);
    _held.position = _position = position..addListener(_onScrolled);
  }

  @override
  void dispose() {
    _position?.removeListener(_onScrolled);
    super.dispose();
  }

  void _onScrolled() {
    // What moves the list within a frame, as a press on the shown tab does, is
    // told after it.
    if (SchedulerBinding.instance.schedulerPhase == .persistentCallbacks) {
      _finishAfterFrame();
    } else {
      _report();
    }
  }

  void _finishAfterFrame() {
    if (_willReport) return;
    _willReport = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _willReport = false;
      // A row that is built again later must not take the focus once more.
      _focused = null;
      if (mounted) _report();
    });
  }

  void _report() {
    // Reading it tells the listener of a change that has already come. What is
    // on screen is then no longer what the view model knows.
    ref.read(queueStateProvider(widget.placement));
    if (_isStale || _rows.isEmpty) return;
    final (:first, :offset, :last) = _held.read();
    _commands.reportTop(
      _rows[first].entryId,
      offset,
      lastEntryId: _rows[last].entryId,
    );
    final state = ref.read(queueStateProvider(widget.placement));
    if (first < _near && state.beforeStatus is LoadingStatus) {
      _commands.loadBefore();
    }
    if (last >= _rows.length - _near && state.afterStatus is LoadingStatus) {
      _commands.loadAfter();
    }
  }

  /// How many rows from an end more are asked for.
  static const _near = 10;

  void _remove(QueueRow row, {required bool hasFocus}) {
    final at = _rows.indexOf(row);
    if (hasFocus) {
      _removing = (
        entryId: row.entryId,
        around: [
          for (final next in [
            ..._rows.skip(at + 1),
            ..._rows.take(at).toList().reversed,
          ])
            if (next.stage != .current) next.entryId,
        ],
      );
    }
    _commands.removeRow(row.entryId);
  }

  /// Takes the [state] over that is now built.
  void _take(QueueState state, QueueRowExtents extents) {
    _isStale = false;
    final ids = {for (final row in state.rows) row.entryId};
    if (state.queueId != _queueId) {
      if (_queueId != null) _held.begin(atTop: true);
      _queueId = state.queueId;
    }
    if (_removing case (:final entryId, :final around)?
        when !ids.contains(entryId)) {
      _focused = around.where(ids.contains).firstOrNull;
      _removing = null;
    }
    _rows = state.rows;
    _held
      ..topInset = widget.topInset
      ..bottomInset = MediaQuery.paddingOf(context).bottom
      ..put(extents, state.place);
    _finishAfterFrame();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(queueStateProvider(widget.placement));
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) {
          final measures = QueueMeasures.of(context, layout, widget.placement);
          final extents = QueueRowExtents(state, measures);
          _take(state, extents);
          return SliverMainAxisGroup(
            slivers: [
              if (widget.placement == .player)
                SliverToBoxAdapter(child: QueueHead(state, measures: measures)),
              PageState(
                status: _shownStatus(state),
                onAction: (_) {},
                onTryAgain: _commands.retry,
                slivers: [
                  HeldRowsSliver(
                    held: _held,
                    sliver: _part(state, measures, extents),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  /// A failure takes the place of the rows only where there are none.
  static LoadStatus _shownStatus(QueueState state) => switch (state.status) {
    _ when state.rows.isNotEmpty => const ReadyStatus(),
    EmptyStatus() => EmptyStatus(message: _emptyWords(state.waitingFrom)),
    final status => status,
  };

  static String _emptyWords(QueueOrigin? waitingFrom) {
    final queue = switch (waitingFrom) {
      null => null,
      LibraryOrigin() => 'Your queue',
      AlbumOrigin() || ArtistOrigin() => 'Your queue from ${waitingFrom.name}',
    };
    return queue == null
        ? 'Nothing queued.\nPlay or queue music and it shows here.'
        : '$queue is waiting.\nIt shows here when you are back online.';
  }

  Widget _part(
    QueueState state,
    QueueMeasures measures,
    QueueRowExtents extents,
  ) {
    final headings = {
      for (final heading in state.headings) heading.index: heading,
    };
    final firstAdded = state.headings
        .where((heading) => state.rows[heading.index].isAddedByHand)
        .firstOrNull;
    final places = {
      for (final (index, row) in state.rows.indexed) row.entryId: index,
    };
    return SliverMainAxisGroup(
      slivers: [
        if (state.status is ErrorStatus)
          ListEnd(status: state.status, onTryAgain: _commands.retry),
        ListEnd(status: state.beforeStatus, onTryAgain: _commands.retry),
        SliverVariedExtentList.builder(
          key: _held.rowsKey,
          itemCount: state.rows.length,
          itemExtentBuilder: (index, _) =>
              index < extents.length ? extents.extentOf(index) : null,
          findChildIndexCallback: (key) => places[(key as ValueKey<int>).value],
          itemBuilder: (_, index) {
            final row = state.rows[index];
            final heading = headings[index];
            return QueueItem(
              key: ValueKey(row.entryId),
              row,
              _commands,
              measures: measures,
              heading: heading,
              hasClear: state.canClear && heading == firstAdded,
              takesFocus: row.entryId == _focused,
              onRemove: (hasFocus) => _remove(row, hasFocus: hasFocus),
            );
          },
        ),
        ListEnd(status: state.afterStatus, onTryAgain: _commands.retry),
      ],
    );
  }
}

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/library_actions.dart'
    show nothingPlaysOfflineMessage;
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';

import '../../helpers/sample_bell.dart';
import '../design/covered_page_sample.dart';
import '../design/page_samples.dart';
import '../design/page_stage.dart' show compactWindow, wideWindow;
import '../shell/app_frame_wide_samples.dart' show SampleDockedQueue;

void _ignore() {}

final playShuffleRow = find.byType(PlayShuffleRow);

/// How a [PlayShuffleRow] stands on the pages of its pictures.
enum RowState {
  ready,
  empty(enabled: false),
  offline(disabledBecause: nothingPlaysOfflineMessage),
  busy(isBusy: true);

  const RowState({
    this.enabled = true,
    this.disabledBecause,
    this.isBusy = false,
  });

  final bool enabled;
  final String? disabledBecause;
  final bool isBusy;

  bool get isOff => !enabled || disabledBecause != null;

  PlayShuffleRow row([PlayShuffleSize size = .album]) => PlayShuffleRow(
    size: size,
    enabled: enabled,
    disabledBecause: disabledBecause,
    isBusy: isBusy,
    onPlay: _ignore,
    onShuffle: _ignore,
  );
}

/// Where a row stands on its pictures.
enum RowPlace {
  library,
  album,
  artist,

  /// The wide pages with the queue docked at their right.
  libraryBesideQueue,
  albumBesideQueue,

  /// A row in each state, one below the other, on the bare ground.
  alone;

  Widget build(Size window, RowState state, ui.Image cover) => switch (this) {
    .library || .libraryBesideQueue => SampleApp(
      spec: SamplePages(cover, isWide: window == wideWindow).library(
        searchWithoutMatch: state == .empty ? 'quasar' : null,
        listHead: state.row(),
      ),
      cover: cover,
      bell: const SampleBell(count: 3),
      queueWidth: this == .libraryBesideQueue
          ? wideWindow.width - dockedQueueLeft
          : null,
    ),
    .album => _AlbumWithRow(
      window == wideWindow ? _onWide : _onCompact,
      state: state,
      cover: cover,
    ),
    .artist => _ArtistWithRow(
      isWide: window == wideWindow,
      state: state,
      cover: cover,
    ),
    .albumBesideQueue => _AlbumWithRow(
      _besideQueue,
      state: state,
      cover: cover,
    ),
    .alone => const _EveryState(),
  };
}

/// Where the docked queue begins on a wide window.
const dockedQueueLeft = 866.0;

class _EveryState extends StatelessWidget {
  const _EveryState();

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => Padding(
      padding: EdgeInsets.fromLTRB(
        layout.responsive(compact: 18, wide: 40),
        24,
        16,
        0,
      ),
      child: Column(
        crossAxisAlignment: .start,
        spacing: 36,
        children: [for (final state in RowState.values) state.row()],
      ),
    ),
  );
}

/// The header of the approved artist page with a row in the place of its Play
/// and Shuffle.
class _ArtistWithRow extends StatelessWidget {
  const _ArtistWithRow({
    required this.isWide,
    required this.state,
    required this.cover,
  });

  final bool isWide;
  final RowState state;
  final ui.Image cover;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, _) => Stack(
      fit: .expand,
      children: [
        (isWide ? artistOnWide : artistOnCompact).build(context.osml, cover),
        Positioned(
          left: isWide ? 290 : 18,
          top: isWide ? 222 : 60,
          right: 16,
          child: state.row(.artist),
        ),
      ],
    ),
  );
}

/// The places of an approved album page. Its header and its list are in a
/// column that begins at [column].
typedef _AlbumPlaces = ({
  Size window,
  SamplePage page,
  SamplePage bar,
  double barTop,
  double column,

  /// The line with Play, Shuffle and what the page has beside them.
  Rect buttons,
  double gap,

  /// The buttons beside the two. On compact there is only that of the menu.
  List<({String label, double width})> neighbours,
  double listTop,
});

const _AlbumPlaces _onCompact = (
  window: compactWindow,
  page: albumOnCompact,
  bar: barOnCompact,
  barTop: 736,
  column: 0,
  buttons: Rect.fromLTWH(18, 506, 356, 44),
  gap: 12,
  neighbours: [],
  listTop: 662,
);

final _AlbumPlaces _onWide = (
  window: wideWindow,
  page: albumOnWide,
  bar: barOnWide,
  barTop: 738,
  column: 464,
  buttons: Rect.fromLTWH(470, 216, 746, 44),
  gap: 14,
  neighbours: [
    (label: 'Play next', width: 136),
    (label: '+ Queue', width: 120),
  ],
  listTop: 336,
);

final _AlbumPlaces _besideQueue = (
  window: wideWindow,
  page: albumBesideQueue,
  bar: barOnWide,
  barTop: 738,
  column: 328,
  buttons: Rect.fromLTWH(334, 216, 482, 44),
  gap: 10,
  neighbours: [
    (label: 'Play next', width: 120),
    (label: '+ Queue', width: 100),
  ],
  listTop: 336,
);

/// The two buttons of an approved album page, by their spoken names, and where
/// their letters begin and end.
typedef ApprovedRow = ({
  Map<String, Rect> buttons,
  ({double left, double right}) letters,
});

const ApprovedRow _approvedOnCompact = (
  buttons: {
    'button Play': Rect.fromLTWH(18, 506, 136, 44),
    'button Shuffle': Rect.fromLTWH(166, 506, 146, 44),
  },
  letters: (left: 54.3, right: 289),
);
const ApprovedRow _approvedOnWide = (
  buttons: {
    'button Play': Rect.fromLTWH(470, 216, 132, 44),
    'button Shuffle': Rect.fromLTWH(616, 216, 150, 44),
  },
  letters: (left: 504.3, right: 741),
);
const ApprovedRow approvedBesideQueue = (
  buttons: {
    'button Play': Rect.fromLTWH(334, 216, 104, 44),
    'button Shuffle': Rect.fromLTWH(448, 216, 128, 44),
  },
  letters: (left: 354.3, right: 562),
);

const ApprovedRow _approvedArtistOnCompact = (
  buttons: {
    'button Play': Rect.fromLTWH(18, 60, 112, 44),
    'button Shuffle': Rect.fromLTWH(140, 60, 124, 44),
  },
  letters: (left: 42.3, right: 252),
);
const ApprovedRow _approvedArtistOnWide = (
  buttons: {
    'button Play': Rect.fromLTWH(290, 222, 112, 44),
    'button Shuffle': Rect.fromLTWH(412, 222, 136, 44),
  },
  letters: (left: 314.3, right: 530),
);

/// The row of the artist page in [window].
ApprovedRow approvedArtistIn(Size window) =>
    window == wideWindow ? _approvedArtistOnWide : _approvedArtistOnCompact;

/// The row of the album page in [window], without a docked queue.
ApprovedRow approvedIn(Size window) =>
    window == wideWindow ? _approvedOnWide : _approvedOnCompact;

/// The approved album page with a row in the place of its own Play and Shuffle.
/// What stands below them is moved down as far as the row is higher. The empty
/// album has no tracks below the head of its list.
class _AlbumWithRow extends StatelessWidget {
  const _AlbumWithRow(this.places, {required this.state, required this.cover});

  /// The frames and the slab reach a little below the buttons. The page has
  /// nothing there.
  static const _belowButtons = 6.0;

  final _AlbumPlaces places;
  final RowState state;
  final ui.Image cover;

  @override
  Widget build(BuildContext context) {
    final _AlbumPlaces(:window, :bar, :barTop, :column, :buttons, :listTop) =
        places;
    final end = state == .empty ? listTop : barTop;
    final (left: besideList, right: list) = places.page.splitAt(column);
    return OsmlLayoutBuilder(
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(
            child: ColoredBox(color: context.osml.color(.background)),
          ),
          Positioned(
            left: column,
            top: 0,
            right: 0,
            child: Column(
              crossAxisAlignment: .start,
              children: [
                _part(
                  context,
                  list,
                  Rect.fromLTRB(column, 0, window.width, buttons.top),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    left: buttons.left - column,
                    right: window.width - buttons.right,
                    bottom: _belowButtons,
                  ),
                  child: _buttons,
                ),
                _part(
                  context,
                  list,
                  Rect.fromLTRB(
                    column,
                    buttons.bottom + _belowButtons,
                    window.width,
                    end,
                  ),
                ),
              ],
            ),
          ),
          // Over the list, so that large words which reach past the column of
          // the cover stay whole.
          Positioned.fill(
            child: besideList.build(context.osml, cover, hasGround: false),
          ),
          if (places == _besideQueue)
            Positioned(
              left: dockedQueueLeft,
              top: 64,
              right: 0,
              height: barTop - 64,
              child: const SampleDockedQueue(),
            ),
          Positioned(
            left: 0,
            top: barTop,
            right: 0,
            bottom: 0,
            child: bar.build(context.osml, cover, top: barTop),
          ),
        ],
      ),
    );
  }

  /// The row with what the page has beside it.
  Widget get _buttons => Row(
    crossAxisAlignment: .start,
    spacing: places.gap,
    children: [
      Flexible(child: state.row()),
      for (final (:label, :width) in places.neighbours)
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: width, maxHeight: 44),
          child: Button(label: label, enabled: !state.isOff, onTap: _ignore),
        ),
      if (places.neighbours.isEmpty)
        const SizedBox(
          width: 50,
          height: 44,
          child: Button.signOnly(sign: .more, label: 'More', onTap: _ignore),
        ),
    ],
  );

  /// The [part] of [page].
  Widget _part(BuildContext context, SamplePage page, Rect part) =>
      SizedBox.fromSize(
        size: part.size,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: places.window.width,
            maxWidth: places.window.width,
            minHeight: places.window.height,
            maxHeight: places.window.height,
            child: Transform.translate(
              offset: -part.topLeft,
              child: page.build(context.osml, cover, hasGround: false),
            ),
          ),
        ),
      );
}

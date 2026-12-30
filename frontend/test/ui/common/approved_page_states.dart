import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/smudge.dart';

import 'page_state_stage.dart';

/// A line of text on an approved page: its left or its right end, and the
/// middle of its height. Null for what the app has otherwise.
typedef DrawnText = ({
  String text,
  double? left,
  double? right,
  double? middle,
});

/// A button on an approved page. [middle] is that of its height, null where
/// the app has fewer lines above it than the drawing.
typedef DrawnButton = ({
  String label,
  double left,
  double width,
  double? middle,
});

typedef DrawnSmudge = ({SmudgeShape shape, Offset middle, double size});

/// What an approved page has at one size of the window.
class DrawnState {
  const DrawnState({
    this.texts = const [],
    this.buttons = const [],
    this.smudges = const [],
    this.line,
    this.covers = const [],
    this.rows = const [],
  });

  final List<DrawnText> texts;
  final List<DrawnButton> buttons;

  /// From left to right.
  final List<DrawnSmudge> smudges;

  /// The ends of the progress line, and the middle of its height.
  final ({double left, double right, double middle})? line;

  /// The left and the right side of each cover place.
  final List<(double, double)> covers;

  /// The left and the right side of each row that loads.
  final List<(double, double)> rows;
}

/// What a render shows below the header of a page.
class StateScene {
  const StateScene(
    this.name,
    this.body, {
    this.hasWide = true,
    this.moves = false,
    this.hasFocus = false,
    this.allowsMotion = true,
    this.isNarrow = false,
    this.onCompact = const DrawnState(),
    this.onWide = const DrawnState(),
  });

  final String name;
  final List<Widget> Function({required bool isWide}) body;

  /// Whether it is drawn otherwise in a wide window, and so in both.
  final bool hasWide;

  /// Whether the approved page has frames at several times.
  final bool moves;

  /// Whether the card has the focus, for so long that its title scrolls.
  final bool hasFocus;

  final bool allowsMotion;

  /// Whether the page is only as wide as the narrowest phone.
  final bool isNarrow;

  final DrawnState onCompact;
  final DrawnState onWide;
}

void _ignore() {}

StateScene _page(
  String name,
  LoadStatus status, {
  LoadStatus? statusOnWide,
  LoadingLook loading = const LoadingLook(),
  bool moves = false,
  bool hasFocus = false,
  bool allowsMotion = true,
  DrawnState onCompact = const DrawnState(),
  DrawnState onWide = const DrawnState(),
}) => StateScene(
  name,
  ({required isWide}) => [
    PageState(
      status: isWide ? statusOnWide ?? status : status,
      loading: loading,
      onAction: (_) {},
      onTryAgain: _ignore,
      slivers: const [],
    ),
  ],
  moves: moves,
  hasFocus: hasFocus,
  allowsMotion: allowsMotion,
  onCompact: onCompact,
  onWide: onWide,
);

const _loaded = LoadingStatus(done: 1204, total: 48213);
const _label = 'Loading your library…';
const _count = '1,204 of 48,213 tracks';
const _sentence =
    'Covers and titles appear as they arrive. Search works on what is loaded.';

const _textsOnCompact = <DrawnText>[
  (text: _label, left: 18, right: null, middle: 85),
  (text: _count, left: 18, right: null, middle: 106),
];
const _textsOnWide = <DrawnText>[
  (text: _label, left: 40, right: null, middle: 106),
  (text: _count, left: null, right: 1240, middle: 106),
];
const _lineOnCompact = (left: 18.0, right: 372.0, middle: 130.0);
const _lineOnWide = (left: 40.0, right: 1240.0, middle: 138.0);

const _emptySmudgesOnCompact = <DrawnSmudge>[
  (shape: .emptyPage, middle: Offset(300, 640), size: 180),
];
const _emptySmudgesOnWide = <DrawnSmudge>[
  (shape: .emptyPageWide, middle: Offset(300, 600), size: 240),
  (shape: .besideEmptyPage, middle: Offset(1000, 250), size: 220),
];
const _errorSmudgesOnWide = <DrawnSmudge>[
  (shape: .errorPageTop, middle: Offset(200, 240), size: 200),
  (shape: .errorPageFoot, middle: Offset(1040, 560), size: 240),
];

const _nothingYet = 'NO MUSIC YET';
const _toFill = 'Upload files to fill your library.';
const _notReached = 'Server not reached';
const _notReachedOnWide = 'Could not reach the server';
const _noResponse = 'music.example.net did not respond (timeout after 30 s).';
const _titleOnCompact = <DrawnText>[
  (text: _notReached, left: 90, right: null, middle: 182),
];
const _titleOnWide = <DrawnText>[
  (text: _notReachedOnWide, left: 500, right: null, middle: 291.4),
];

/// The scenes of an empty page. The drawing has two buttons in its panel; one
/// alone is as wide as `emptyState` draws it.
final _emptyScenes = [
  _page(
    'empty_upload',
    const EmptyStatus(actions: [.uploadFiles]),
    onCompact: const DrawnState(
      // One line where the drawing has two.
      texts: [
        (text: _nothingYet, left: 115, right: 274.8, middle: 307.6),
        (text: _toFill, left: 42, right: 348, middle: 352),
      ],
      buttons: [(label: 'Upload files', left: 16, width: 358, middle: 409)],
      smudges: _emptySmudgesOnCompact,
    ),
    onWide: const DrawnState(
      texts: [
        (text: _nothingYet, left: 507, right: 773.4, middle: 402),
        (text: _toFill, left: 487, right: 793, middle: 458),
      ],
      buttons: [(label: 'Upload files', left: 520, width: 240, middle: 517)],
      smudges: _emptySmudgesOnWide,
    ),
  ),
  _page(
    'empty_browse',
    const EmptyStatus(actions: [.browseServer]),
    onCompact: const DrawnState(
      buttons: [(label: 'Browse server', left: 16, width: 358, middle: 431)],
      smudges: _emptySmudgesOnCompact,
    ),
    onWide: const DrawnState(
      buttons: [(label: 'Browse server', left: 520, width: 240, middle: 517)],
      smudges: _emptySmudgesOnWide,
    ),
  ),
  _page(
    'empty_offline',
    const EmptyStatus(
      message: 'Nothing is here while you are offline.',
      actions: [.playOffline, .shuffleDownloaded],
    ),
    onWide: const DrawnState(
      buttons: [
        (label: 'Play offline', left: 414, width: 220, middle: null),
        (label: 'Shuffle downloaded', left: 646, width: 220, middle: null),
      ],
    ),
  ),
  _page(
    'empty_retry',
    const EmptyStatus(
      message: 'Your library is not on this device yet.',
      actions: [.retrySync],
    ),
  ),
  _page('empty_message', const EmptyStatus(message: 'No results for “tide”.')),
];

final _loadingScenes = [
  _page(
    'loading_covers',
    _loaded,
    loading: const LoadingLook(
      label: _label,
      shape: .covers,
      sentence: _sentence,
    ),
    moves: true,
    onCompact: const DrawnState(
      texts: _textsOnCompact,
      line: _lineOnCompact,
      covers: [(22, 124), (146, 248), (270, 372)],
    ),
    onWide: const DrawnState(
      texts: _textsOnWide,
      line: _lineOnWide,
      covers: [
        (46, 196),
        (221, 371),
        (396, 546),
        (571, 721),
        (746, 896),
        (921, 1071),
        (1096, 1246),
      ],
    ),
  ),
  _page(
    'loading_rows',
    _loaded,
    loading: const LoadingLook(label: _label, shape: .rows),
    moves: true,
    onCompact: const DrawnState(
      texts: _textsOnCompact,
      line: _lineOnCompact,
      rows: [(18, 372), (18, 372), (18, 372), (18, 372), (18, 372)],
    ),
    onWide: const DrawnState(
      texts: _textsOnWide,
      line: _lineOnWide,
      rows: [(40, 1240), (40, 1240), (40, 1240)],
    ),
  ),
  _page(
    'loading_none',
    _loaded,
    loading: const LoadingLook(label: _label, sentence: _sentence),
  ),
  _page(
    'loading_covers_unknown',
    const LoadingStatus(),
    loading: const LoadingLook(shape: .covers),
  ),
  _page(
    'loading_rows_unknown',
    const LoadingStatus(),
    loading: const LoadingLook(shape: .rows, sentence: _sentence),
  ),
  _page('loading_none_unknown', const LoadingStatus()),
];

final _errorScenes = [
  _page(
    'error_both',
    const ErrorStatus(
      message: _notReached,
      reason: _noResponse,
      canRetry: true,
      actions: [.playOffline],
    ),
    statusOnWide: const ErrorStatus(
      message: _notReachedOnWide,
      reason: _noResponse,
      canRetry: true,
      actions: [.playOffline],
    ),
    onCompact: const DrawnState(
      texts: [
        ..._titleOnCompact,
        (
          text: 'Downloaded music still plays.',
          left: 40,
          right: null,
          middle: 289,
        ),
      ],
      buttons: [
        (label: 'Try again', left: 40, width: 149, middle: 396),
        (label: 'Play offline', left: 201, width: 149, middle: 396),
      ],
    ),
    onWide: const DrawnState(
      texts: [
        ..._titleOnWide,
        (
          text: 'Your downloaded music still plays offline.',
          left: 500,
          right: null,
          middle: 377,
        ),
      ],
      buttons: [
        (label: 'Try again', left: 500, width: 170, middle: 447),
        (label: 'Play offline', left: 688, width: 190, middle: 447),
      ],
      smudges: _errorSmudgesOnWide,
    ),
  ),
  _page(
    'error_retry',
    const ErrorStatus(message: _notReached, canRetry: true),
    onCompact: const DrawnState(
      texts: _titleOnCompact,
      buttons: [(label: 'Try again', left: 40, width: 310, middle: null)],
    ),
  ),
  _page(
    'error_offline',
    const ErrorStatus(
      message: _notReached,
      canRetry: false,
      actions: [.playOffline],
    ),
    onCompact: const DrawnState(
      texts: _titleOnCompact,
      buttons: [(label: 'Play offline', left: 40, width: 310, middle: null)],
    ),
  ),
  _page(
    'error_plain',
    const ErrorStatus(message: _notReached, canRetry: false),
    onCompact: const DrawnState(texts: _titleOnCompact),
  ),
  for (final hasFocus in [false, true])
    _page(
      hasFocus ? 'error_long_focused' : 'error_long',
      const ErrorStatus(message: longErrorTitle, canRetry: true),
      hasFocus: hasFocus,
    ),
  _page(
    'error_long_without_motion',
    const ErrorStatus(message: longErrorTitle, canRetry: true),
    allowsMotion: false,
  ),
  StateScene(
    'error_long_without_motion_narrow',
    ({required isWide}) => [
      PageState(
        status: const ErrorStatus(message: longErrorTitle, canRetry: true),
        onAction: (_) {},
        onTryAgain: _ignore,
        slivers: const [],
      ),
    ],
    hasWide: false,
    allowsMotion: false,
    isNarrow: true,
  ),
];

Widget _syncLine(SyncLine line) => SliverPadding(
  padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
  sliver: SliverToBoxAdapter(
    child: SyncLineView(
      line: line,
      onTryAgain: _ignore,
      onOpenSettings: _ignore,
    ),
  ),
);

/// The small forms, which are drawn alike at every width.
final _smallScenes = [
  StateScene(
    'list_ends',
    ({required isWide}) => const [
      // Brings the line that failed to where the approved page has it.
      SliverToBoxAdapter(child: SizedBox(height: 451)),
      ListEnd(
        status: ErrorStatus(message: 'Covers could not load', canRetry: true),
        onTryAgain: _ignore,
      ),
      ListEnd(status: LoadingStatus(), onTryAgain: _ignore),
    ],
    hasWide: false,
    onCompact: const DrawnState(
      texts: [
        (text: 'Covers could not load', left: 40, right: null, middle: null),
        (text: 'Try again', left: null, right: 372, middle: null),
      ],
    ),
  ),
  StateScene(
    'sync_lines',
    ({required isWide}) => [
      _syncLine(const SyncingLine()),
      _syncLine(const SyncFailedLine()),
      _syncLine(
        const SyncRefusedLine(
          'The library on the server is damaged and cannot be read. Restore it '
          'from a backup.',
        ),
      ),
      _syncLine(const ServerRestoredLine()),
    ],
    hasWide: false,
  ),
];

final stateScenes = [
  ..._emptyScenes,
  ..._loadingScenes,
  ..._errorScenes,
  ..._smallScenes,
];

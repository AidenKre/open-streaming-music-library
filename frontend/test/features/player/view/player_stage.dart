import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/shell/frame_bottom_bar.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../fake_player_commands.dart';

// The sample content of the approved pages.
const longTitle = 'Symphony No. 5 in C Minor, Op. 67 (Live, 1977)';
const longArtist = 'The Philharmonic Orchestra of the North';
const samplePosition = Duration(minutes: 1, seconds: 48);
const sampleLength = Duration(minutes: 4, seconds: 12);
const sampleSource = AlbumOrigin(
  AlbumUI(id: 1, name: 'Salt and Signal', artistId: 1, year: 2019),
);
const NextTrack sampleNext = (title: 'Glass Harbour', artist: 'Halcyon Pier');

/// The player with a track that has no cover unless it is given.
PlayerState playerWith({
  String title = 'Night Drive',
  String? artist = 'Mira Velde',
  String? album = 'Salt and Signal',
  int? coverArtId,
  Duration? length = sampleLength,
  bool playing = true,
  bool loading = false,
  bool shuffleOn = false,
  QueueRepeatMode repeatMode = .off,
  QueueOrigin? source = sampleSource,
  bool addedByHand = false,
  NextTrack? next = sampleNext,
  bool canGoToAlbum = true,
  bool canGoToArtist = true,
  double volume = 1,
  String? unsupportedCodec,
  bool visualizerRuns = false,
}) => _player(
  track: PlayerTrack(
    title: title,
    artist: artist,
    album: album,
    coverArtId: coverArtId,
    length: length,
    unsupportedCodec: unsupportedCodec,
    canGoToAlbum: canGoToAlbum,
    canGoToArtist: canGoToArtist,
  ),
  source: source,
  addedByHand: addedByHand,
  next: next,
  playing: playing,
  loading: loading,
  shuffleOn: shuffleOn,
  repeatMode: repeatMode,
  volume: volume,
  visualizerRuns: visualizerRuns,
);

/// The player without a track, saying [hint].
PlayerState nothingPlaying([NothingPlayingHint? hint]) => _player(hint: hint);

PlayerState _player({
  PlayerTrack? track,
  QueueOrigin? source,
  bool addedByHand = false,
  NextTrack? next,
  NothingPlayingHint? hint,
  bool playing = false,
  bool loading = false,
  bool shuffleOn = false,
  QueueRepeatMode repeatMode = .off,
  double volume = 1,
  bool visualizerRuns = false,
}) => PlayerState(
  track: track,
  source: source,
  addedByHand: addedByHand,
  next: next,
  nothingPlayingHint: hint,
  playing: playing,
  loading: loading,
  shuffleOn: shuffleOn,
  repeatMode: repeatMode,
  volume: volume,
  visualizerRuns: visualizerRuns,
);

/// Gives the views of the player [state] at [position] and records their
/// commands in [commands].
List<Override> playerOverrides(
  PlayerState state, {
  Duration? position,
  PlayerCommands? commands,
}) => [
  playerStateProvider.overrideWithBuild((_, _) => state),
  playerPositionProvider.overrideWithBuild(
    (_, _) =>
        position ?? (state.track == null ? Duration.zero : samplePosition),
  ),
  playerCommandsProvider.overrideWithValue(commands ?? FakePlayerCommands()),
];

/// The section of the player for the width of the window, at the bottom, in
/// the place that the frame of the app gives it.
class PlayerPlace extends StatelessWidget {
  const PlayerPlace({
    super.key,
    this.isPlaying = true,
    this.queueCount = 7,
    this.onOpenPlayer = _ignore,
  });

  /// Whether the bar has the button 'Now playing' beside the controls.
  final bool isPlaying;

  final int queueCount;
  final VoidCallback onOpenPlayer;

  static void _ignore() {}

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, layout) => Align(
      alignment: Alignment.bottomCenter,
      child: layout.atLeast(.wide)
          ? _buildBar()
          : MiniPlayerSection(onOpenPlayer: onOpenPlayer),
    ),
  );

  /// It is as wide as the window, also where a page has less.
  Widget _buildBar() => LayoutBuilder(
    builder: (_, constraints) {
      final width = math.max(1000.0, constraints.maxWidth);
      return SizedBox(
        height: 62,
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: width,
          maxWidth: width,
          child: WideBottomBar(
            controls: PlayerBarSection(onOpenPlayer: onOpenPlayer),
            queueCount: queueCount,
            isQueueDocked: false,
            onPressNowPlaying: isPlaying ? _ignore : null,
            onPressQueue: _ignore,
          ),
        ),
      );
    },
  );
}

/// [child] in the dark theme, with covers that never arrive.
Widget playerApp(Widget child, {bool motion = false}) => CoverScope(
  covers: FakeCovers(),
  offline: TestOffline(false),
  motion: motion,
  child: osmlApp(.dark, child),
);

/// Shows the section for a window [width] wide in [state] and returns what
/// records its commands. [onOpenPlayer] is called whenever it opens the player.
Future<FakePlayerCommands> showPlayer(
  WidgetTester tester,
  PlayerState state, {
  required double width,
  Duration position = samplePosition,
  int queueCount = 7,
  VoidCallback? onOpenPlayer,
}) async {
  final commands = FakePlayerCommands();
  await pumpApp(
    tester,
    PlayerPlace(
      isPlaying: state.track != null,
      queueCount: queueCount,
      onOpenPlayer: onOpenPlayer ?? PlayerPlace._ignore,
    ),
    surface: Size(width, width < 1000 ? 844 : 800),
    overrides: playerOverrides(state, position: position, commands: commands),
    wrap: (place, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: playerApp(place),
    ),
  );
  return commands;
}

/// The section of the player on the screen.
final playerSection = find.byWidgetPredicate(
  (widget) => widget is MiniPlayerSection || widget is PlayerBarSection,
  description: 'the section of the player',
);

/// The buttons of the player on the screen, from the left.
List<RoundButton> playerButtons(WidgetTester tester) {
  double leftOf(RoundButton button) =>
      tester.getRect(find.byWidget(button)).left;
  return tester.widgetList<RoundButton>(find.byType(RoundButton)).toList()
    ..sort((a, b) => leftOf(a).compareTo(leftOf(b)));
}

/// The button of the player that a screen reader calls [label].
Finder playerButton(String label) => find.byWidgetPredicate(
  (widget) => widget is RoundButton && widget.label == label,
  description: 'the button $label',
);

import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../helpers/sample_bell.dart';
import 'app_frame_wide_samples.dart' show SampleDockedQueue;

/// The frame of the app around a page, [child], with the sample content of the
/// approved pages. Its sections read the providers of the player and the top
/// bar.
class SampleFrame extends StatelessWidget {
  const SampleFrame({
    super.key,
    this.tab = .library,
    this.isQueueOpen = false,
    required this.child,
  });

  final ShellTab tab;
  final bool isQueueOpen;
  final Widget child;

  static void _ignore() {}

  @override
  Widget build(BuildContext context) => AppFrame(
    tab: tab,
    onSelectTab: (_) {},
    queueCount: 7,
    markLettering: 'aiden music',
    markLabel: 'Aiden Music',
    bell: const SampleBell(count: 3),
    shuffleButton: const ShuffleLibraryButton(),
    connection: const ConnectionText(),
    miniPlayer: (_, openPlayer) => MiniPlayerSection(onOpenPlayer: openPlayer),
    playerControls: (_, openPlayer) =>
        PlayerBarSection(onOpenPlayer: openPlayer),
    onOpenPlayer: _ignore,
    onPressNowPlaying: _ignore,
    onPressQueue: _ignore,
    isQueueOpen: isQueueOpen,
    dockedQueue: const SampleDockedQueue(),
    onAskForQueue: _ignore,
    onQueuePlaceChanged: (_) {},
    onBottomHeightChanged: (_) {},
    child: child,
  );
}

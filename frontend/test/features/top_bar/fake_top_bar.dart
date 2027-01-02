import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/models/library_shuffle.dart';

/// Records what the views of the top bar report.
class FakeTopBarCommands implements TopBarCommands {
  final calls = <String>[];

  @override
  void pressShuffle() => calls.add('shuffle');
}

/// The top bar in [state], whatever the library is.
List<Override> topBarFakes(TopBarState state, {TopBarCommands? commands}) => [
  topBarStateProvider.overrideWithBuild((_, _) => state),
  topBarCommandsProvider.overrideWithValue(commands ?? FakeTopBarCommands()),
];

/// The states of the top bar, by name, with the numbers of the approved pages.
const topBarSamples = {
  'online': TopBarState(
    isOffline: false,
    trackCount: 219,
    shuffle: LibraryShuffle(label: 'Shuffle library'),
  ),
  'online_not_counted': TopBarState(
    isOffline: false,
    shuffle: LibraryShuffle(label: 'Shuffle library'),
  ),
  'busy': TopBarState(
    isOffline: false,
    trackCount: 219,
    shuffle: LibraryShuffle(label: 'Shuffle library', isBusy: true),
  ),
  'offline': TopBarState(
    isOffline: true,
    shuffle: LibraryShuffle(label: 'Shuffle downloaded'),
  ),
  'offline_nothing_downloaded': TopBarState(
    isOffline: true,
    shuffle: LibraryShuffle(
      label: 'Shuffle downloaded',
      offReason: 'Nothing here plays offline.',
    ),
  ),
  'empty_library': TopBarState(isOffline: false, trackCount: 0),
};

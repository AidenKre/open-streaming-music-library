import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'manage_library_page_stage.dart';

void main() {
  testWidgets(
    'the Manage library page holds in each state, at every width and size of '
    'text',
    (tester) => smokePage<ManageLibraryState>(
      tester,
      page: const ManageLibraryPage(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 1000],
      overridesFor: (state) => [
        ...manageFakes(state),
        coverArtCacheProvider.overrideWithValue(FakeCovers()),
        coverStyleProvider.overrideWithValue(CoverStyle.plain),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
      ],
    ),
  );
}

const _blockedText =
    'Server deletion is not available: a different server answers at this '
    'address.';

final _states = {
  'loading': manageState(status: const LoadingStatus()),
  'empty': manageState(status: const EmptyStatus()),
  'nothing found': manageState(
    status: const EmptyStatus(message: 'No results for “quasar”.'),
    searchText: 'quasar',
  ),
  'error': manageState(
    status: const ErrorStatus(message: 'It broke.', canRetry: true),
  ),
  'ready': manageState(),
  'more to come': manageState(moreStatus: const LoadingStatus()),
  'picked': approvedManage,
  'turned off': manageState(deletionText: turnedOffText, canCheckAgain: true),
  'blocked with picks': manageState(
    picked: approvedPicks,
    deletionText: _blockedText,
  ),
  'long names': manageState(
    sort: .dateAdded,
    rows: [
      managedRow(
        'a',
        longTitle,
        artist: longArtist,
        album: '$longTitle, Remastered',
        length: const Duration(hours: 11, minutes: 11, seconds: 11),
        bytes: 1234567890123,
        isPlaying: true,
      ),
      managedRow(
        'b',
        longTitle,
        artist: null,
        album: null,
        length: null,
        bytes: null,
      ),
    ],
    picked: const {'a', 'b'},
    pickedLength: const Duration(hours: 111, minutes: 11, seconds: 11),
    pickedBytes: 1234567890123,
  ),
};

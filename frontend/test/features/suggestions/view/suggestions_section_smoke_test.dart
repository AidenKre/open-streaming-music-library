import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/suggestions/suggestions.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'suggestions_section_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  testWidgets('the suggestions hold in each state, at every width and size of '
      'text', (tester) async {
    await smokePage<SuggestionsState>(
      tester,
      page: const SingleChildScrollView(child: SuggestionsSection()),
      states: _states,
      statusOf: (state) => state.rails.first.status,
      moreWidths: const [320, 1000],
      overridesFor: (state) => [
        ...suggestionsFakes(state),
        coverArtCacheProvider.overrideWithValue(FakeCovers()),
        coverStyleProvider.overrideWithValue(CoverStyle.plain),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
      ],
    );
  });
}

SuggestionsState _bothWithoutRows(LoadStatus status) => suggestionsState([
  for (final rail in SuggestionRail.values) railWithoutRows(rail, status),
]);

final _states = {
  'loading': _bothWithoutRows(const LoadingStatus()),
  'emptied by the filter': _bothWithoutRows(emptiedByFilter),
  'failed': _bothWithoutRows(loadFailed),
  'every kind of card, busy': suggestionsState(
    [
      readyRail(.rediscover, [
        suggestion('d', longTitle, artist: longArtist, isPlaying: true),
        suggestion('c', 'Nameless', artist: null),
        suggestion(
          'b',
          'Saved',
          artist: longArtist,
          download: const DownloadSaved(quality: 'Original'),
        ),
        suggestion(
          'a',
          'Cannot play',
          playOffReason: 'Nothing here plays offline.',
        ),
      ], updateStatus: updateFailed),
      readyRail(.moreFromArtists, manySuggestions(20)),
    ],
    alwaysShowsRowMenu: true,
    isBusy: true,
  ),
};

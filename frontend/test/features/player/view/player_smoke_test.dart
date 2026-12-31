import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import 'player_stage.dart';

void main() => _smokeTests();

void _smokeTests() {
  testWidgets('the sections of the player hold in each state, at every width '
      'and size of text', (tester) async {
    await smokePage<PlayerState>(
      tester,
      page: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: const PlayerPlace(),
      ),
      states: {
        'playing': playerWith(),
        'paused': playerWith(playing: false),
        'loading': playerWith(loading: true),
        'shuffled, one repeated': playerWith(shuffleOn: true, repeatMode: .one),
        'cover on its way': playerWith(coverArtId: 1),
        'long names': playerWith(title: longTitle, artist: longArtist),
        'over an hour': playerWith(length: const Duration(hours: 10)),
        'only a title': playerWith(artist: null, length: null),
        'nothing playing': nothingPlaying(),
        for (final hint in NothingPlayingHint.values)
          'nothing playing, ${hint.name}': nothingPlaying(hint),
      },
      statusOf: null,
      overridesFor: playerOverrides,
      moreWidths: [480, 1000],
    );
  });
}

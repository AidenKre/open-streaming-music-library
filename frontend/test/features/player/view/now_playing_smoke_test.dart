import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/ui/queue_origin.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import 'now_playing_stage.dart';
import 'player_stage.dart';

void main() => _smokeTests();

void _smokeTests() {
  testWidgets('what plays on Home holds in each state, at every width and size '
      'of text', (tester) async {
    await smokePage<PlayerState>(
      tester,
      page: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: const NowPlayingPlace(),
      ),
      states: {
        'playing': playerWith(),
        'paused': playerWith(playing: false),
        'loading': playerWith(loading: true),
        'cover on its way': playerWith(coverArtId: 1),
        'from the library': playerWith(source: const LibraryOrigin()),
        'long names': playerWith(
          title: longTitle,
          artist: longArtist,
          album: longTitle,
          next: (title: longTitle, artist: longArtist),
        ),
        'over a day': playerWith(length: const Duration(hours: 100)),
        'only a title': playerWith(
          artist: null,
          album: null,
          length: null,
          source: null,
          next: null,
          canGoToAlbum: false,
          canGoToArtist: false,
        ),
        'nothing playing': nothingPlaying(),
        for (final hint in NothingPlayingHint.values)
          'nothing playing, ${hint.name}': nothingPlaying(hint),
      },
      statusOf: null,
      overridesFor: playerOverrides,
      moreWidths: [320, 600, 1000],
    );
  });
}

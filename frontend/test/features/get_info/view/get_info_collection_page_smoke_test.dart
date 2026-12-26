import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/collection_facts.dart';

import '../../../helpers/page_smoke.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'get_info_collection_stage.dart';

void main() {
  testWidgets(
    'the Get info page of an album or an artist holds in each state, at every '
    'width and size of text',
    (tester) async {
      for (final states in [_albumStates, _artistStates]) {
        await smokePage<GetInfoCollectionState>(
          tester,
          page: collectionPage(scopeOf(states.values.last)),
          states: states,
          statusOf: (state) => state.status,
          moreWidths: const [320, 1000],
          overridesFor: collectionFakes,
        );
      }
    },
  );
}

final _albumStates = {
  'loading': albumState(status: const LoadingStatus()),
  'gone': albumState(
    status: const EmptyStatus(
      message: 'This album is no longer in your library.',
    ),
  ),
  'failed': albumState(
    status: const ErrorStatus(message: 'Not read.', canRetry: false),
  ),
  'view-only': albumState(),
  'no tags': albumState(tags: const []),
  'mixed': albumState(
    mixed: const {
      'genre': 'Tracks have multiple genres: Electronic, Ambient, Folk',
      'year': 'Tracks have multiple years: 2018, 2019',
    },
  ),
  'editing': albumState(edit: const {}, writesFile: true),
  'saving': albumState(edit: const {'genre': 'Folk'}, isSaving: true),
  'server saving': albumState(isServerSaving: true, serverProgress: 0.4),
  'long names': albumState(
    title: longTitle,
    artist: longArtist,
    stored: {...albumValues, 'album': longTitle},
    mixed: {'genre': 'Tracks have multiple genres: $longArtist, $longTitle'},
  ),
};

final _artistStates = {
  'loading': albumState(status: const LoadingStatus()),
  'gone': albumState(
    status: const EmptyStatus(
      message: 'This artist is no longer in your library.',
    ),
  ),
  'failed': albumState(
    status: const ErrorStatus(message: 'Not read.', canRetry: false),
  ),
  'thirty albums': artistState(places: _manyPlaces()),
  'singles only': artistState(places: namePlaces(albums: 0)),
  'saving': artistState(edit: const {'artist': longArtist}, isSaving: true),
  'server saving': artistState(isServerSaving: true),
};

NamePlaces _manyPlaces() => NamePlaces(
  albums: [
    for (var i = 0; i < 30; i++)
      NamedAlbum(
        albumId: i,
        title: longTitle,
        year: null,
        coverArtId: null,
        trackCount: 1200,
      ),
  ],
  singleCount: 1,
);

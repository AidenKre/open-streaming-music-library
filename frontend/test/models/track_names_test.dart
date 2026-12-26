// A track without a title on this device reads "Unknown track"; its id is
// never shown.
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/track_names.dart';

void main() {
  test('a title is shown as it is; none or an empty one is Unknown track', () {
    expect(trackTitleOrUnknown('Song'), 'Song');
    expect(trackTitleOrUnknown(null), 'Unknown track');
    expect(trackTitleOrUnknown(''), 'Unknown track');
  });

  test('a title of only spaces is Unknown track', () {
    expect(trackTitleOrUnknown('   '), 'Unknown track');
  });

  group('deletedTrackNames', () {
    test(
      'a remembered title of only spaces does not hide the server title',
      () {
        expect(
          deletedTrackNames(rememberedTitle: ' ', serverTitle: 'Song').title,
          'Song',
        );
      },
    );

    test('the order is remembered, local, server', () {
      expect(
        deletedTrackNames(
          rememberedTitle: 'R',
          rememberedArtist: 'RA',
          localTitle: 'L',
          localArtist: 'LA',
          serverTitle: 'S',
          serverArtist: 'SA',
        ),
        (title: 'R', artist: 'RA'),
      );
      expect(
        deletedTrackNames(
          localTitle: 'L',
          localArtist: 'LA',
          serverTitle: 'S',
          serverArtist: 'SA',
        ),
        (title: 'L', artist: 'LA'),
      );
      expect(deletedTrackNames(serverTitle: 'S', serverArtist: 'SA'), (
        title: 'S',
        artist: 'SA',
      ));
    });

    test('an empty string counts as unknown at each place', () {
      expect(
        deletedTrackNames(
          rememberedTitle: '',
          rememberedArtist: '',
          localTitle: '',
          localArtist: 'LA',
          serverTitle: 'S',
          serverArtist: 'SA',
        ),
        (title: 'S', artist: 'LA'),
      );
      expect(
        deletedTrackNames(
          rememberedTitle: '',
          localTitle: '',
          serverTitle: '',
          rememberedArtist: '',
          localArtist: '',
          serverArtist: '',
        ),
        (title: null, artist: null),
      );
    });

    test('nothing known gives Unknown track and no artist', () {
      final names = deletedTrackNames();
      expect(names, (title: null, artist: null));
      expect(trackTitleOrUnknown(names.title), 'Unknown track');
    });
  });
}

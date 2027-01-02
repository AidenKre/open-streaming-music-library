// The per-item duplicate banners, library part (model, pure; the view only
// renders them), driven by `duplicate_check` only, never by client guessing:
//  * Display caps: each banner shows at most five matches per kind, with
//    '+N more' opening the full list.
//  * Exact match banner: "This audio is already in your library". It shows
//    the existing track (title, artist, album, format, bitrate, duration)
//    next to the staged file's detected values. Primary action Use existing
//    track; secondary Import as separate track; until one is picked Confirm
//    and Skip are disabled (an explicit decision is required).
//  * Fingerprint match banner: "Possibly the same song as *Title — Artist*
//    (FLAC, 4:12)", or "Very likely the same recording" for the `strong`
//    band. Advisory (thresholds provisional): never a required
//    decision. `Don't import` resolves to the best match.
// Unknown is not zero: an unknown bitrate is left out, never "0 kbps". A
// match whose track is gone (`available` false, or unknown) is shown as
// unavailable: never hidden, never counted as absent, never offered to play
// or to resolve to.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';

import '../helpers/duplicate_check_fixtures.dart';

DuplicateBanner bannerOf(DuplicateBanners b, DuplicateBannerKind kind) =>
    b.banners.singleWhere((x) => x.kind == kind);

void main() {
  _equalityTests();
  _codecNameTests();
  _exactLibraryTests();
  _exactLibraryRowTests();
  _soundLibraryTests();
  _soundLibraryTrackTests();
  _soundAndExactTests();
  _noMatchTests();
  _kindTests();
}

void _exactLibraryTests() {
  group('exact library match', () {
    test('headline, the existing track in words, and a decision required '
        'until Import as separate track is chosen', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              title: 'Airbag',
              artist: 'Radiohead',
              album: 'OK Computer',
              codec: 'flac',
              bitrateKbps: 920.4,
              durationS: 287.5,
            ),
          ],
        ),
      );

      final b = DuplicateBanners.of(item);
      final exact = bannerOf(b, DuplicateBannerKind.exactLibrary);
      expect(exact.headline, 'This audio is already in your library');
      expect(exact.rows.single.title, 'Airbag — Radiohead');
      expect(exact.rows.single.details, 'OK Computer · FLAC · 920 kbps · 4:47');
      expect(exact.rows.single.trackUuid, 't-1');
      expect(exact.rows.single.available, isTrue);
      expect(exact.needsChoice, isTrue);
      expect(b.needsChoice, isTrue);
      expect(b.useExistingTrackUuid, 't-1');

      final chosen = DuplicateBanners.of(
        item,
        chosen: {DuplicateGroup.library},
      );
      expect(
        bannerOf(chosen, DuplicateBannerKind.exactLibrary).needsChoice,
        isFalse,
      );
      expect(chosen.needsChoice, isFalse);
    });

    test('at most five rows are shown; "+N more" counts the rest; the full '
        'list is kept', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [for (var i = 1; i <= 8; i++) libraryMatchJson('t-$i')],
        ),
      );

      final exact = bannerOf(
        DuplicateBanners.of(item),
        DuplicateBannerKind.exactLibrary,
      );
      expect(duplicateDisplayCap, 5);
      expect(
        [for (final r in exact.shown) r.trackUuid],
        ['t-1', 't-2', 't-3', 't-4', 't-5'],
      );
      expect(exact.moreCount, 3);
      expect(exact.rows, hasLength(8));
    });

    test('five or fewer: no "+N more"', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [for (var i = 1; i <= 5; i++) libraryMatchJson('t-$i')],
        ),
      );
      final exact = bannerOf(
        DuplicateBanners.of(item),
        DuplicateBannerKind.exactLibrary,
      );
      expect(exact.shown, hasLength(5));
      expect(exact.moreCount, 0);
    });
  });
}

void _exactLibraryRowTests() {
  group('exact library match', () {
    test('a gone (or unknown) track is shown as unavailable, is never the '
        'Use existing target and still requires the decision', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson('t-gone', available: false),
            libraryMatchJson('t-unknown', available: null),
            libraryMatchJson('t-live', title: 'Live', artist: 'Band'),
          ],
        ),
      );

      final b = DuplicateBanners.of(item);
      final rows = bannerOf(b, DuplicateBannerKind.exactLibrary).rows;
      expect(rows, hasLength(3));
      expect(rows[0].available, isFalse);
      expect(rows[0].trackUuid, isNull);
      expect(rows[0].title, 'A track that is no longer in your library');
      expect(rows[1].available, isFalse);
      expect(rows[1].trackUuid, isNull);
      expect(b.useExistingTrackUuid, 't-live');

      final allGone = DuplicateBanners.of(
        reviewItem(
          'i-2',
          check: duplicateCheckJson(
            matches: [libraryMatchJson('t-gone', available: false)],
          ),
        ),
      );
      expect(allGone.useExistingTrackUuid, isNull);
      expect(allGone.needsChoice, isTrue);
    });

    test('unknown facts are left out, never shown as zero', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              title: 'Song',
              artist: 'Someone',
              codec: null,
              bitrateKbps: null,
              durationS: null,
            ),
          ],
        ),
      );
      final row = bannerOf(
        DuplicateBanners.of(item),
        DuplicateBannerKind.exactLibrary,
      ).rows.single;
      expect(row.details, isNot(contains('0')));
      expect(row.details, isNot(contains('kbps')));
      expect(row.title, 'Song — Someone');
    });

    test("the staged file's own detected values, for the side-by-side", () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(matches: [libraryMatchJson('t-1')]),
        detected: {
          'v': 1,
          'codec': 'mp3',
          'bitrate_kbps': 320.0,
          'duration_s': 61.0,
          'tags': {'title': 'Mine', 'artist': 'Me'},
        },
      );
      expect(DuplicateBanners.of(item).thisFile, 'MP3 · 320 kbps · 1:01');

      final unknown = reviewItem(
        'i-2',
        check: duplicateCheckJson(matches: [libraryMatchJson('t-1')]),
        detected: {'v': 1, 'tags': <dynamic, dynamic>{}},
      );
      expect(DuplicateBanners.of(unknown).thisFile, isNull);
    });
  });
}

void _soundLibraryTests() {
  group('fingerprint library match', () {
    test('possible band: "Possibly the same song as …", advisory', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              kind: 'fingerprint',
              band: 'possible',
              score: 0.8,
              title: 'Title',
              artist: 'Artist',
              codec: 'flac',
              durationS: 252,
            ),
          ],
        ),
      );

      final b = DuplicateBanners.of(item);
      final fp = bannerOf(b, DuplicateBannerKind.fingerprintLibrary);
      expect(
        fp.headline,
        'Possibly the same song as Title — Artist '
        '(FLAC, 4:12)',
      );
      expect(fp.needsChoice, isFalse);
      expect(b.needsChoice, isFalse);
      expect(b.useExistingTrackUuid, isNull);
      expect(b.dontImportTrackUuid, 't-1');
    });

    test('strong band: "Very likely the same recording as …"', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              kind: 'fingerprint',
              band: 'strong',
              score: 0.97,
              title: 'Title',
              artist: 'Artist',
              codec: 'mp3',
              durationS: 3725,
            ),
          ],
        ),
      );
      expect(
        bannerOf(
          DuplicateBanners.of(item),
          DuplicateBannerKind.fingerprintLibrary,
        ).headline,
        'Very likely the same recording as Title — Artist (MP3, 1:02:05)',
      );
    });
  });
}

void _soundLibraryTrackTests() {
  group('fingerprint library match', () {
    test("the rows keep the server's order, and the first still available "
        "one names the headline and is what Don't import uses", () {
      Map<String, dynamic> sound(
        String uuid,
        String band,
        double score, {
        bool available = true,
      }) => libraryMatchJson(
        uuid,
        kind: 'fingerprint',
        band: band,
        score: score,
        available: available,
      );
      // No server sends this order: it shows that the app takes what it gets.
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            sound('z-gone', 'strong', 0.9, available: false),
            sound('y-possible', 'possible', 0.6),
            sound('x-strong', 'strong', 0.7),
            sound('w-strong', 'strong', 0.8),
          ],
        ),
      );

      final b = DuplicateBanners.of(item);
      expect(b.dontImportTrackUuid, 'y-possible');
      final fp = bannerOf(b, DuplicateBannerKind.fingerprintLibrary);
      expect(
        fp.headline,
        startsWith('Possibly the same song as Title y-possible'),
      );
      expect(
        [for (final r in fp.rows) r.trackUuid],
        [null, 'y-possible', 'x-strong', 'w-strong'],
      );
    });

    test("files that sound alike keep the server's order too", () {
      Map<String, dynamic> sound(String uuid, String band, double score) =>
          stagedMatchJson(
            uuid,
            kind: 'fingerprint',
            band: band,
            score: score,
            filename: '$uuid.flac',
          );
      // No server sends this order: it shows that the app takes what it gets.
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            sound('y-possible', 'possible', 0.6),
            sound('x-strong', 'strong', 0.9),
          ],
        ),
      );

      final staged = bannerOf(
        DuplicateBanners.of(item),
        DuplicateBannerKind.fingerprintStaged,
      );
      expect(staged.headline, 'Sounds like y-possible.flac in this upload');
      expect(
        [for (final r in staged.rows) r.title],
        ['y-possible.flac', 'x-strong.flac'],
      );
    });

    test('no fingerprint match still available: nothing to resolve to', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-gone',
              kind: 'fingerprint',
              score: 0.9,
              available: false,
            ),
          ],
        ),
      );
      final b = DuplicateBanners.of(item);
      expect(b.dontImportTrackUuid, isNull);
      expect(
        bannerOf(
          b,
          DuplicateBannerKind.fingerprintLibrary,
        ).rows.single.available,
        isFalse,
      );
    });
  });
}

void _soundAndExactTests() {
  group('fingerprint library match', () {
    test('an exact and a fingerprint match: both banners; only the exact '
        'one needs a decision', () {
      final item = reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson('t-exact'),
            libraryMatchJson('t-fp', kind: 'fingerprint', score: 0.9),
          ],
        ),
      );
      final b = DuplicateBanners.of(item, chosen: {DuplicateGroup.library});
      expect(
        [for (final x in b.banners) x.kind],
        [
          DuplicateBannerKind.exactLibrary,
          DuplicateBannerKind.fingerprintLibrary,
        ],
      );
      expect(b.needsChoice, isFalse);
    });
  });
}

void _noMatchTests() {
  test('no matches: no banners', () {
    final b = DuplicateBanners.of(
      reviewItem('i-1', check: duplicateCheckJson()),
    );
    expect(b.banners, isEmpty);
    expect(b.needsChoice, isFalse);
    expect(b.useExistingTrackUuid, isNull);
    expect(b.dontImportTrackUuid, isNull);
  });

  test('a held Import-without-review file has no sound note, '
      'and not that it could not be compared', () {
    final b = DuplicateBanners.of(
      reviewItem(
        'i-1',
        check: duplicateCheckJson(
          exact: coverageJson(pending: null, failed: null, notComparable: null),
          fingerprint: coverageJson(
            subject: 'not_run',
            pending: null,
            failed: null,
            notComparable: null,
          ),
        ),
      ),
    );
    expect(b.notes, isEmpty);
    expect(b.coverage, 'No matches among what could be compared');
  });
}

void _codecNameTests() {
  test('a WAV file is called WAV in every line, and a blank codec is left '
      'out', () {
    DuplicateBanners bannersOf(String codec) => DuplicateBanners.of(
      reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [
            libraryMatchJson(
              't-1',
              kind: 'fingerprint',
              band: 'strong',
              score: 0.97,
              title: 'Title',
              artist: 'Artist',
              album: 'Album',
              codec: codec,
              bitrateKbps: 1411,
              durationS: 252,
            ),
          ],
        ),
        detected: {'v': 1, 'codec': codec, 'duration_s': 61.0},
      ),
    );

    final wav = bannersOf('pcm_s16le');
    expect(wav.thisFile, 'WAV · 1:01');
    expect(
      wav.banners.single.headline,
      'Very likely the same recording as Title — Artist (WAV, 4:12)',
    );
    expect(
      wav.banners.single.rows.single.details,
      'Album · WAV · 1411 kbps · 4:12',
    );

    final blank = bannersOf('');
    expect(blank.thisFile, '1:01');
    expect(blank.banners.single.headline, endsWith('Artist (4:12)'));
  });
}

void _equalityTests() {
  test('banners are equal by what they say, and differ once a choice is made '
      'or a match changes', () {
    DuplicateBanners of(
      String title, {
      Set<DuplicateGroup> chosen = const {},
    }) => DuplicateBanners.of(
      reviewItem(
        'i-1',
        check: duplicateCheckJson(
          matches: [libraryMatchJson('t-1', title: title)],
        ),
      ),
      chosen: chosen,
    );
    expect(of('Airbag'), of('Airbag'));
    expect(of('Airbag'), isNot(of('Creep')));
    expect(of('Airbag'), isNot(of('Airbag', chosen: {DuplicateGroup.library})));

    DuplicateConflictView conflict(String title) => DuplicateConflictView.of(
      reviewItem(
        'i-1',
        state: 'duplicate_conflict',
        conflicts: [libraryMatchJson('t-1', title: title)],
      ),
    );
    expect(conflict('Airbag'), conflict('Airbag'));
    expect(conflict('Airbag'), isNot(conflict('Creep')));
  });
}

void _kindTests() {
  test('only a banner of the same audio names a group, and needs an answer '
      'until that group is chosen', () {
    final item = reviewItem(
      'i-1',
      check: duplicateCheckJson(
        matches: [
          libraryMatchJson('t-1'),
          stagedMatchJson('i-2'),
          libraryMatchJson('t-2', kind: 'fingerprint'),
          stagedMatchJson('i-3', kind: 'fingerprint'),
        ],
      ),
    );
    Map<DuplicateBannerKind, (DuplicateGroup?, bool)> answers(
      Set<DuplicateGroup> chosen,
    ) => {
      for (final b in DuplicateBanners.of(item, chosen: chosen).banners)
        b.kind: (b.kind.group, b.needsChoice),
    };

    expect(answers({DuplicateGroup.library}), {
      DuplicateBannerKind.exactLibrary: (DuplicateGroup.library, false),
      DuplicateBannerKind.exactStaged: (DuplicateGroup.staged, true),
      DuplicateBannerKind.fingerprintLibrary: (null, false),
      DuplicateBannerKind.fingerprintStaged: (null, false),
    });
    expect(answers({DuplicateGroup.staged}), {
      DuplicateBannerKind.exactLibrary: (DuplicateGroup.library, true),
      DuplicateBannerKind.exactStaged: (DuplicateGroup.staged, false),
      DuplicateBannerKind.fingerprintLibrary: (null, false),
      DuplicateBannerKind.fingerprintStaged: (null, false),
    });
  });
}

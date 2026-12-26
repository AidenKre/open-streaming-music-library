import 'package:flutter/widgets.dart' show Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'changed_downloads_samples.dart' show twoDamaged;
import 'downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _numberTests();
  _columnTests();
  _commandTests();
  _clearTests();
  _sentenceTests();
  _rowTests();
  _ownQualityTests();
  _focusTests();
  _emptyTests();
  _offlineTests();
}

Finder _buttonOf(String title, String label) =>
    find.descendant(of: downloadRow(title), matching: buttonNamed(label));

void _numberTests() {
  testWidgets('the numbers under the title count the tracks of the lists, also '
      'those in the row of an album, after a start, an end and each Cancel', (
    tester,
  ) async {
    final [first, ...others] = sampleLibrary
        .tracksOf(sampleLibrary.albums[1])
        .take(4)
        .toList();
    final [alone, second, ...] = sampleLibrary.singles;
    final downloads = ScenarioDownloads(
      jobs: {
        for (final track in [first, ...others, alone, second])
          track: const Queued(),
      },
    );
    await pumpDownloads(tester, width: 390, overrides: downloads.overrides);
    await tester.pump();
    expect(numbersOn(tester), '0 active · 6 queued · 192 kbps');

    downloads.start(first);
    await tester.pump();
    expect(numbersOn(tester), '1 active · 5 queued · 192 kbps');

    downloads.finish(first, bytes: 1000);
    await tester.pump();
    expect(numbersOn(tester), '0 active · 5 queued · 192 kbps');

    await tester.tap(_buttonOf('Paper Hearts', 'Cancel'));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 2 queued · 192 kbps');

    await tester.tap(_buttonOf(second.title!, 'Cancel'));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 1 queued · 192 kbps');
    expect(downloads.state.jobs.map((job) => job.uuidId), [
      first.uuidId,
      alone.uuidId,
    ]);
  });
}

void _columnTests() {
  testWidgets('Finished stands below the other lists on a medium layout, and '
      'in a column right of them on a wide one', (tester) async {
    Rect headingOf(String name) =>
        downloadsLines(tester).singleWhere((line) => line.text == name).rect;

    await showDownloads(tester, approvedDownloads, width: 800);
    expect(
      headingOf('FINISHED').top,
      greaterThanOrEqualTo(tester.getRect(downloadRow('Late Moon')).bottom),
    );
    expect(headingOf('FINISHED').left, headingOf('ACTIVE').left);

    await showDownloads(tester, approvedDownloads, width: 1280);
    expect(
      headingOf('FINISHED').left,
      greaterThanOrEqualTo(tester.getRect(downloadRow('Hollow Season')).right),
    );
    expect(headingOf('FINISHED').top, headingOf('ACTIVE').top);
  });
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px every button sends the command of its '
        'own row, once', (tester) async {
      final commands = await showDownloads(
        tester,
        approvedDownloads,
        width: width,
      );
      for (final (button, call) in [
        (buttonNamed('Download music'), 'download music'),
        (_buttonOf('Orchard Rain', 'Cancel'), 'cancel p3'),
        (_buttonOf('Paper Hearts', 'Cancel'), 'cancel album 2'),
        (_buttonOf('Open Signal', 'Cancel'), 'cancel p5'),
        (_buttonOf('Winter Road', 'Try again'), 'try again p8'),
        (buttonNamed('Clear'), 'clear'),
      ]) {
        commands.calls.clear();
        await tester.tap(button);
        await tester.pump();
        expect(commands.calls, [call]);
      }
    });
  }
}

void _clearTests() {
  for (final width in [320.0, 390.0, 1280.0]) {
    for (final textScale in [1.0, 1.3]) {
      testWidgets('Clear stands beside the heading Finished and covers neither '
          'it nor a row, ${width.round()} px wide with the text at '
          '$textScale', (tester) async {
        setTextScale(tester, textScale);
        await showDownloads(tester, approvedDownloads, width: width);

        final clear = tester.getRect(buttonNamed('Clear'));
        final heading = downloadsLines(
          tester,
        ).singleWhere((line) => line.text == 'FINISHED').rect;
        expect(clear.left, greaterThanOrEqualTo(heading.right));
        expect(clear.right, lessThanOrEqualTo(width));
        expect(
          heading.center.dy,
          inInclusiveRange(clear.top, clear.bottom),
          reason: 'on one line with it',
        );
        for (final row in find.byType(JobRow).evaluate()) {
          final place = tester.getRect(find.byWidget(row.widget));
          expect(
            clear.deflate(0.1).overlaps(place),
            isFalse,
            reason: (row.widget as JobRow).title,
          );
        }
      });
    }
  }
}

void _sentenceTests() {
  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('a long sentence of the server is there to its last word, '
        '${width.round()} px wide with large text, and offers no other try', (
      tester,
    ) async {
      setTextScale(tester, 1.3);
      await showDownloads(
        tester,
        downloadsState(
          finished: [failedRow(message: longSentence, offersTryAgain: false)],
        ),
        width: width,
      );
      final row = downloadRow('Winter Road');
      final lines = linesOf(tester, row);
      expect(lines.map((line) => line.text).join(' '), contains(longSentence));
      for (final line in lines) {
        expect(line.rect.right, lessThanOrEqualTo(tester.getSize(row).width));
      }
      expect(buttonNamed('Try again'), findsNothing);
    });
  }
}

/// Downloads of which something is not known, or whose original does not play
/// here.
final _oddDownloads = downloadsState(
  active: [
    activeRow('c', 'Hollow Season', artist: null),
    activeRow('b', 'Orchard Rain', bytes: 6288000),
    activeRow('a', 'Still Shore', progress: 0.25),
  ],
  queued: [
    const QueuedAlbumRow(
      albumId: 2,
      title: 'Paper Hearts',
      coverArtId: null,
      queuedCount: 2,
      trackCount: null,
      quality: '192 kbps',
      unplayableCodec: null,
      expectedBytes: null,
    ),
    queuedRow('e', 'Open Signal'),
    queuedRow('d', 'Late Moon', codec: 'ALAC', bytes: 4392000),
  ],
  finished: [
    savedRow('g', 'Soft Moon', artist: null, bytes: 5184000),
    savedRow('f', 'Second Sky', codec: 'ALAC', bytes: 6984000),
  ],
);

void _rowTests() {
  for (final (width, ownWords) in const [
    (
      390.0,
      [
        'Late Moon, 4.4 MB, 192 kbps (this device can’t play ALAC), '
            'Lantern Coast',
        'Second Sky, Done, 7.0 MB, 192 kbps (this device can’t play ALAC), '
            'Mira Velde',
        'Orchard Rain, In progress, 6.3 MB, Lantern Coast',
      ],
    ),
    (
      1280.0,
      [
        'Late Moon, Lantern Coast, 4.4 MB, 192 kbps (this device can’t play '
            'ALAC)',
        'Second Sky, Done, Mira Velde, 7.0 MB, 192 kbps (this device can’t '
            'play ALAC)',
        'Orchard Rain, In progress, Lantern Coast, 6.3 MB',
      ],
    ),
  ]) {
    testWidgets('at ${width.round()} px a row leaves out what is not known, '
        'and says why it has another quality than the original', (
      tester,
    ) async {
      await showDownloads(tester, _oddDownloads, width: width);
      expect(
        spokenLabels(
          tester,
        ).where((label) => _oddTitles.any((title) => label.startsWith(title))),
        unorderedEquals([
          'Hollow Season, In progress',
          'Still Shore, Lantern Coast',
          'Paper Hearts, Album, 2 tracks',
          'Open Signal, Lantern Coast',
          'Soft Moon, Done, 5.2 MB, 192 kbps',
          ...ownWords,
        ]),
      );
    });
  }
}

void _ownQualityTests() {
  testWidgets('a download that runs or waits shows its quality only when it is '
      'not the one under the title, and an album also which codec does not '
      'play here', (tester) async {
    QueuedAlbumRow album(int id, String title, String quality, String? codec) =>
        QueuedAlbumRow(
          albumId: id,
          title: title,
          coverArtId: null,
          queuedCount: 2,
          trackCount: null,
          quality: quality,
          unplayableCodec: codec,
          expectedBytes: 9000000,
        );
    await showDownloads(
      tester,
      downloadsState(
        active: [
          activeRow('d', 'Hollow Season', quality: 'Original', bytes: 6288000),
          activeRow('c', 'Orchard Rain', bytes: 6288000),
        ],
        queued: [
          queuedRow('b', 'Open Signal', quality: 'Original', bytes: 4392000),
          queuedRow('a', 'Late Moon', bytes: 4392000),
          album(9, 'Moth', 'Original', null),
          album(8, 'Air', '192 kbps', null),
          album(7, 'Trees', '192 kbps', 'ALAC'),
          album(6, 'Rivers', 'Different qualities', 'ALAC or APE'),
          album(5, 'Stones', 'Different qualities', null),
        ],
      ),
      width: 1280,
    );
    expect(
      spokenLabels(tester),
      containsAll([
        'Hollow Season, In progress, Lantern Coast, 6.3 MB, Original',
        'Orchard Rain, In progress, Lantern Coast, 6.3 MB',
        'Open Signal, Lantern Coast, 4.4 MB, Original',
        'Late Moon, Lantern Coast, 4.4 MB',
        'Moth, Album, 2 tracks, 9.0 MB, Original',
        'Air, Album, 2 tracks, 9.0 MB',
        'Trees, Album, 2 tracks, 9.0 MB, 192 kbps '
            '(this device can’t play ALAC)',
        'Rivers, Album, 2 tracks, 9.0 MB, Different qualities '
            '(this device can’t play ALAC or APE)',
        'Stones, Album, 2 tracks, 9.0 MB, Different qualities',
      ]),
    );
  });
}

void _focusTests() {
  testWidgets('a button of a download keeps the keyboard focus when a row or a '
      'list above it goes', (tester) async {
    final album = approvedQueued.whereType<QueuedAlbumRow>().first;
    final tracks = [
      queuedRow('q1', 'Open Signal'),
      queuedRow('q2', 'Late Moon'),
    ];
    for (final (before, after, title, label) in [
      (
        downloadsState(active: approvedActive),
        downloadsState(active: [approvedActive.last]),
        approvedActive.last.title,
        'Cancel',
      ),
      (
        downloadsState(queued: [...tracks, album]),
        downloadsState(queued: [tracks.last, album]),
        album.title,
        'Cancel',
      ),
      (
        downloadsState(active: approvedActive, queued: tracks),
        downloadsState(queued: tracks),
        'Late Moon',
        'Cancel',
      ),
      (
        downloadsState(finished: [...approvedSaved, failedRow()]),
        downloadsState(finished: [...approvedSaved.skip(1), failedRow()]),
        failedRow().title,
        'Try again',
      ),
    ]) {
      await showDownloads(tester, before, width: 390);
      final button = _buttonOf(title, label);
      await focusButton(tester, button);
      await changeDownloads(tester, after);
      expect(focusedIn(button), findsOneWidget, reason: title);
    }
  });
}

const _oddTitles = [
  'Hollow Season',
  'Orchard Rain',
  'Still Shore',
  'Paper Hearts',
  'Open Signal',
  'Late Moon',
  'Soft Moon',
  'Second Sky',
];

void _emptyTests() {
  testWidgets('without a download the page has its message and Download music, '
      'and neither a heading nor Clear', (tester) async {
    final commands = await showDownloads(tester, downloadsState(), width: 390);
    expect(spokenLabels(tester), contains(noDownloadsMessage));
    expect(numbersOn(tester), '0 active · 0 queued · 192 kbps');
    expect(headingsOn(tester), isEmpty);
    expect(
      tester.widgetList<Button>(find.byType(Button)).map((it) => it.label),
      ['Back', 'Download music'],
    );
    await tester.tap(buttonNamed('Download music'));
    expect(commands.calls, ['download music']);
  });

  testWidgets('a list without a row has no heading', (tester) async {
    for (final (state, heading) in [
      (downloadsState(active: approvedActive), 'ACTIVE'),
      (downloadsState(queued: approvedQueued), 'QUEUED'),
      (downloadsState(finished: approvedFinished), 'FINISHED'),
    ]) {
      await showDownloads(tester, state, width: 1280);
      expect(headingsOn(tester), [heading]);
      expect(
        buttonNamed('Clear'),
        heading == 'FINISHED' ? findsOneWidget : findsNothing,
      );
    }
  });
}

void _offlineTests() {
  testWidgets('offline the page says so above the lists, or above the message '
      'of an empty page, and a download can still be cancelled', (
    tester,
  ) async {
    final commands = await showDownloads(tester, offlineDownloads, width: 390);
    final notice = find.text(downloadsOfflineMessage);
    expect(notice, findsOneWidget);
    expect(
      tester.getRect(notice).bottom,
      lessThan(tester.getRect(downloadRow('Hollow Season')).top),
    );
    await tester.tap(_buttonOf('Paper Hearts', 'Cancel'));
    expect(commands.calls, ['cancel album 2']);

    await showDownloads(tester, downloadsState(isOffline: true), width: 390);
    expect(
      tester.getRect(notice).bottom,
      lessThan(tester.getRect(find.text(noDownloadsMessage)).top),
    );

    await showDownloads(tester, approvedDownloads, width: 390);
    expect(notice, findsNothing);
  });

  testWidgets('online, while the server could not be checked, nothing on the '
      'page says offline: it waits until the server answers', (tester) async {
    for (final (damaged, skipped) in [
      (
        twoDamaged,
        '2 downloads couldn’t be played (the files look damaged). They are '
            'skipped until the server answers. Re-download them then.',
      ),
      (
        twoDamaged.take(1).toList(),
        '1 download couldn’t be played (the file looks damaged). It is '
            'skipped until the server answers. Re-download it then.',
      ),
    ]) {
      await showDownloads(
        tester,
        downloadsState(isWaitingForServer: true, damaged: damaged),
        width: 390,
      );
      expect(find.text('Unavailable until the server answers'), findsOneWidget);
      expect(find.text(skipped), findsOneWidget);
      expect(
        find.textContaining(RegExp('offline|online', caseSensitive: false)),
        findsNothing,
      );
    }
  });
}

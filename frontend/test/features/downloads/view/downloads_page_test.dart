import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/services/damaged_downloads_provider.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import '../downloads_harness.dart' show SteeredDownloads, job, ofMoth;
import 'downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _numberTests();
  _commandTests();
  _clearTests();
  _sentenceTests();
  _rowTests();
  _emptyTests();
  _offlineTests();
}

/// The real view model over [downloads], of an album of 5 tracks.
List<Override> _over(SteeredDownloads downloads) => [
  downloadManagerProvider.overrideWithValue(downloads),
  streamsUnavailableNowProvider.overrideWithValue(false),
  downloadQualityProvider.overrideWithValue('320'),
  albumDownloadCountsProvider.overrideWith(
    (_, _) => const AsyncData((downloaded: 0, total: 5)),
  ),
  staleDownloadsProvider.overrideWith((_) => Stream.value(const [])),
  damagedDownloadsProvider.overrideWith((_) => Stream.value(const [])),
  downloadedStatsProvider.overrideWith(
    (_) => Stream.value(
      const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
    ),
  ),
];

Finder _buttonOf(String title, String label) =>
    find.descendant(of: downloadRow(title), matching: buttonNamed(label));

void _numberTests() {
  testWidgets('the numbers under the title count the tracks of the lists, also '
      'those in the row of an album, after a start, an end and each Cancel', (
    tester,
  ) async {
    final downloads = SteeredDownloads();
    void put({DownloadStatus m1 = const Queued()}) => downloads.put([
      ofMoth('m1', status: m1),
      ofMoth('m2'),
      ofMoth('m3'),
      ofMoth('m4'),
      job('s1', title: 'Alone'),
      job('s2', title: 'Second'),
    ]);
    put();
    await pumpDownloads(tester, width: 390, overrides: _over(downloads));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 6 queued · 320 kbps');

    put(m1: const Active(progress: 0.5));
    await tester.pump();
    expect(numbersOn(tester), '1 active · 5 queued · 320 kbps');

    put(m1: const Completed(sizeBytes: 1000));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 5 queued · 320 kbps');

    await tester.tap(_buttonOf('Moth', 'Cancel'));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 2 queued · 320 kbps');

    await tester.tap(_buttonOf('Second', 'Cancel'));
    await tester.pump();
    expect(numbersOn(tester), '0 active · 1 queued · 320 kbps');
    expect(downloads.ids, ['m1', 's1']);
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
        'Second Sky, Done, 7 MB, 192 kbps (this device can’t play ALAC), '
            'Mira Velde',
        'Orchard Rain, In progress, 6.3 MB, Lantern Coast',
      ],
    ),
    (
      1280.0,
      [
        'Late Moon, Lantern Coast, 4.4 MB, 192 kbps (this device can’t play '
            'ALAC)',
        'Second Sky, Done, Mira Velde, 7 MB, 192 kbps (this device can’t play '
            'ALAC)',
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
}

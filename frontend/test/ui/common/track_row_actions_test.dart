import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart' show pressKey;
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

/// A row with every button there is.
TrackRow _row(
  RowReports reports, {
  Widget? cover,
  bool isPlaying = false,
  bool canQueue = true,
  bool alwaysShowsMore = true,
  RowDownload download = const NotDownloaded(),
  TickBoxLook? tickBox,
}) => TrackRow(
  id: 't7',
  cover: cover,
  title: 'Salt Line',
  isPlaying: isPlaying,
  length: const Duration(minutes: 3, seconds: 21),
  download: download,
  tickBox: tickBox,
  actions: [
    reports.action('Play next'),
    reports.action('Queue', sign: .add, enabled: canQueue),
  ],
  alwaysShowsMore: alwaysShowsMore,
  onTap: reports.tap,
  onLongPress: reports.longPress,
  onRightClick: reports.rightClick,
  onMore: reports.more,
  onDownload: reports.download,
);

/// Brings a mouse over the row. It leaves with the end of the test.
Future<TestGesture> _hover(WidgetTester tester) async {
  final mouse = await mouseAt(tester, placeOf(tester, 'Salt Line').center);
  addTearDown(mouse.removePointer);
  await tester.pump();
  return mouse;
}

/// Which of [words] the row has typed.
List<String> _typedOf(WidgetTester tester, List<String> words) {
  final typed = typedOnRow(tester);
  return [
    for (final word in words)
      if (typed.contains(word)) word,
  ];
}

const _buttons = ['Download', 'PLAY NEXT', 'QUEUE', '...'];

void main() {
  setUpAll(loadAppFonts);

  _shownTests();
  _pressTests();
  _dimmedTests();
  _absentTests();
  _downloadTests();
  _coverDownloadTests();
  _playingDownloadTests();
}

void _shownTests() {
  for (final alwaysShowsMore in [true, false]) {
    final atRest = ['Download', if (alwaysShowsMore) '...'];

    testWidgets('a wide row shows its actions while a mouse is over it, always '
        'shows the menu button: $alwaysShowsMore', (tester) async {
      await showRow(
        tester,
        _row(RowReports(), alwaysShowsMore: alwaysShowsMore),
      );
      expect(_typedOf(tester, _buttons), atRest);

      final mouse = await _hover(tester);
      expect(_typedOf(tester, _buttons), _buttons);
      final lefts = [for (final word in _buttons) placeOf(tester, word).left];
      expect(lefts, [...lefts]..sort());
      expect(typedOnRow(tester), contains('+'));
      expect(spokenLabels(tester), containsAllInOrder(['Play next', 'Queue']));

      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(_typedOf(tester, _buttons), atRest);
    });

    testWidgets('a wide row shows its actions while the keyboard is in it, '
        'always shows the menu button: $alwaysShowsMore', (tester) async {
      await showRow(
        tester,
        _row(RowReports(), alwaysShowsMore: alwaysShowsMore),
      );

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(_typedOf(tester, _buttons), _buttons);

      await dropFocus(tester);
      expect(_typedOf(tester, _buttons), atRest);
    });
  }
}

void _pressTests() {
  testWidgets('a click on a button of a row is reported once by that button '
      'and is no tap on the row', (tester) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));
    final mouse = await _hover(tester);

    for (final word in _buttons) {
      await mouse.moveTo(placeOf(tester, word).center);
      await tester.pump();
      await mouse.down(placeOf(tester, word).center);
      await mouse.up();
      await tester.pump();
    }

    expect(reports.all, ['download t7', 'Play next', 'Queue', 'more t7']);
  });

  testWidgets('the keyboard goes from the row through its buttons from left to '
      'right, and each reports itself', (tester) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));

    for (var stop = 0; stop < 5; stop++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.enter);
    }

    expect(reports.all, [
      'tap t7',
      'download t7',
      'Play next',
      'Queue',
      'more t7',
    ]);
  });

  testWidgets('an action that is off is shown, and a click on it reports '
      'nothing', (tester) async {
    final reports = RowReports();
    await showRow(tester, _row(reports, canQueue: false));
    await _hover(tester);

    await tapWords(tester, 'QUEUE');
    expect(reports.all, isEmpty);
    await tapWords(tester, 'PLAY NEXT');
    expect(reports.all, ['Play next']);
  });
}

void _dimmedTests() {
  testWidgets(
    'a track that cannot play now shows its action and menu button under a '
    'mouse where that button is its only way to the menu',
    (tester) async {
      final reports = RowReports();
      await showRow(
        tester,
        TrackRow(
          id: 't7',
          title: 'Salt Line',
          canPlay: false,
          actions: [reports.action('Play next')],
          alwaysShowsMore: false,
          onTap: reports.tap,
          onMore: reports.more,
        ),
      );
      expect(_typedOf(tester, _buttons), isEmpty);

      final mouse = await _hover(tester);
      expect(_typedOf(tester, _buttons), ['PLAY NEXT', '...']);

      final more = placeOf(tester, '...').center;
      await mouse.moveTo(more);
      await mouse.down(more);
      await mouse.up();
      await tester.pump();
      expect(reports.all, ['more t7']);
    },
  );
}

void _absentTests() {
  testWidgets(
    'on a compact layout the menu button is the only button, also under a '
    'mouse and the keyboard',
    (tester) async {
      await showRow(tester, _row(RowReports()), screen: .compact);
      expect(_typedOf(tester, _buttons), ['...']);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(_typedOf(tester, _buttons), ['...']);

      await _hover(tester);
      expect(_typedOf(tester, _buttons), ['...']);
    },
  );

  testWidgets('a finger on a wide row does not bring its actions', (
    tester,
  ) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));

    final finger = await tester.startGesture(
      placeOf(tester, 'Salt Line').center,
    );
    await tester.pump(kPressTimeout);
    expect(_typedOf(tester, _buttons), ['Download', '...']);
    await finger.up();
    await tester.pump();
    expect(_typedOf(tester, _buttons), ['Download', '...']);
    expect(reports.all, ['tap t7']);
  });

  for (final download in const [NotDownloaded(), DownloadDamaged()]) {
    testWidgets('a row with a tick box has no button, also under a mouse and '
        'the keyboard, ${download.runtimeType}', (tester) async {
      await showRow(
        tester,
        _row(RowReports(), tickBox: .empty, download: download),
      );
      await pressKey(tester, LogicalKeyboardKey.tab);
      await _hover(tester);

      expect(_typedOf(tester, _buttons), isEmpty);
      expect(spokenLabels(tester), hasLength(1));
    });
  }
}

void _downloadTests() {
  for (final download in const [
    NotDownloaded(),
    DownloadWaiting(),
    DownloadRunning(progress: 0.45),
    DownloadSaved(quality: '192 kbps'),
    DownloadDamaged(),
  ]) {
    final offered = switch (download) {
      NotDownloaded() => 'Download',
      DownloadDamaged() => 'Download again',
      DownloadWaiting() || DownloadRunning() || DownloadSaved() => null,
    };
    testWidgets('a wide row offers ${offered ?? 'no download'} where the '
        'download is ${download.runtimeType}, and only where the page does', (
      tester,
    ) async {
      final reports = RowReports();
      await showRow(tester, _row(reports, download: download));
      final buttons = [
        for (final label in spokenLabels(tester))
          if (RegExp(r'^Download( again)?\b').hasMatch(label)) label,
      ];
      expect(buttons, [?offered]);
      if (offered != null) {
        await tapWords(tester, offered);
        expect(reports.all, ['download t7']);
      }

      await showRow(
        tester,
        TrackRow(
          id: 't7',
          title: 'Salt Line',
          download: download,
          onTap: (_) {},
        ),
      );
      expect(spokenLabels(tester), hasLength(1));
    });
  }
}

void _coverDownloadTests() {
  for (final (download, offered) in const [
    (NotDownloaded(), 'Download'),
    (DownloadDamaged(), 'Download again'),
  ]) {
    testWidgets(
      'a wide row with a cover shows "$offered" and reports it once',
      (tester) async {
        final reports = RowReports();
        await showRow(
          tester,
          _row(reports, cover: const SizedBox.expand(), download: download),
        );

        expect(typedOnRow(tester), contains('v_ $offered'));
        expect(spokenLabels(tester), contains(offered));
        expect(
          placeOf(tester, offered).right,
          lessThan(placeOf(tester, '3:21').left),
        );
        await tapWords(tester, offered);
        expect(reports.all, ['download t7']);
      },
    );
  }
}

void _playingDownloadTests() {
  for (final (cover, playing) in const [
    (null, 'PLAYING'),
    (SizedBox.expand(), 'Playing'),
  ]) {
    final kind = cover == null ? 'without a cover' : 'with a cover';
    testWidgets('a wide row $kind that is playing types "$playing" and no '
        'Download', (tester) async {
      await showRow(tester, _row(RowReports(), cover: cover, isPlaying: true));

      expect(typedOnRow(tester), contains(playing));
      expect(typedOnRow(tester), isNot(contains('Download')));
      expect(spokenLabels(tester), isNot(contains('Download')));
    });
  }
}

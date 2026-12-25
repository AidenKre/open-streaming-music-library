import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/design/toast.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/approved_places.dart' show approvedLetterTolerance;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'album_page_stage.dart';
import 'album_render_stage.dart';

/// The page in select mode, with a toast, and with a part or all of the album
/// on the device, with the sample content of the approved pages, at the places
/// that they have it.
void main() {
  setUpAll(loadAppFonts);

  _selectTests();
  _toastTests();
  _partTests();
  _allTests();
  _offlineTests();
}

void _selectTests() {
  testWidgets('in select mode the rows and the bar stand where the approved '
      'pages have them', (tester) async {
    await drawAlbum(
      tester,
      selectingAlbum({1, 4, 5}),
      name: 'select',
      prepare: (window) async {
        if (window == compactWindow) await scrollToSlimHead(tester);
      },
      expectDrawn: (window) => window == compactWindow
          ? _expectCompactSelect(tester)
          : _expectWideSelect(tester),
    );
  });
}

void _expectCompactSelect(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Play': Rect.fromLTWH(16, 730, 112.7, 44),
    'Play next': Rect.fromLTWH(138.7, 730, 112.7, 44),
    'Queue': Rect.fromLTWH(261.3, 730, 112.7, 44),
  });
  // The one of the slim head and that of the bar.
  for (final cancel in const [
    Rect.fromLTWH(274, 56, 100, 44),
    Rect.fromLTWH(258, 678, 116, 44),
  ]) {
    expectButtonsAt(tester, {'Cancel': cancel});
  }
  expectTextsAt(tester, const {
    'TRACKS  ·  11': Offset(18, 70),
    '3 selected': Offset(52, 681),
  });
  // The title of the album is in the slim head and in the bar.
  for (final title in const [Offset(185, 10), Offset(52, 699)]) {
    expectTextsAt(tester, {'Salt and Signal': title});
  }
  _expectRows(tester, box: 16, title: 88, pitch: 48);
}

void _expectWideSelect(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(40, 72, 103.6, 44),
    'Go to artist': Rect.fromLTWH(62, 572, 155.2, 44),
    'Play': Rect.fromLTWH(656, 744, 132, 44),
    'Play next': Rect.fromLTWH(802, 744, 150, 44),
    'Queue': Rect.fromLTWH(966, 744, 130, 44),
    'Cancel': Rect.fromLTWH(1110, 744, 130, 44),
  });
  expectTextsAt(tester, const {
    'SALT AND SIGNAL': Offset(470, 118.2),
    '3 selected': Offset(84, 744),
    'Tracks on Salt and Signal': Offset(84, 767),
  });
  _expectRows(tester, box: 472, title: 546, pitch: 44);
}

/// Checks where the boxes and the titles of the rows begin and how far the rows
/// are apart, and that the first, the fourth and the fifth box are ticked.
void _expectRows(
  WidgetTester tester, {
  required double box,
  required double title,
  required double pitch,
}) {
  Rect lineOf(int number) =>
      linesReading(tester, approvedRows[number - 1].title).first;
  for (final number in [1, 2, 3, 4, 5]) {
    expect(lineOf(number).left, closeTo(title, 0.1));
    expect(
      lineOf(number).top - lineOf(1).top,
      closeTo(pitch * (number - 1), 0.1),
    );
    final ticked = [
      for (final sign in linesReading(tester, '[√]'))
        if (sign.overlaps(tester.getRect(approvedRowOf(number)))) sign.left,
    ];
    expect(
      ticked,
      {1, 4, 5}.contains(number) ? [closeTo(box, 0.1)] : isEmpty,
      reason: '$number',
    );
  }
}

/// What the app says after Play next for the track 'Hollow Road'.
ToastMessage _playsNext() => playbackOutcomeToast(
  Accepted(
    1,
    addition: PlaysNext(
      PlayNextReceipt(sessionId: 1, itemIds: const [8]),
      title: 'Hollow Road',
      playingTitle: 'Night Drive',
    ),
  ),
  tryAgain: () {},
  undo: (_) {},
)!;

void _toastTests() {
  testWidgets(
    'the toast of Play next stands over the tracks, above the player, '
    'and the header offers what a part on the device needs',
    (tester) async {
      await drawAlbum(
        tester,
        albumState(),
        name: 'playnext',
        queueCount: 8,
        toast: _playsNext(),
        prepare: (window) => window == compactWindow
            ? scrollToSlimHead(tester)
            : hoverAlbumRow(tester, approvedRows[2].id),
        expectDrawn: (window) {
          final toast = find.byType(Toast);
          expect(
            [for (final line in linesOf(tester, toast)) line.text],
            containsAll(['“Hollow Road” plays next.', 'After “Night Drive”.']),
          );
          final place = tester.getRect(toast);
          final approved = window == compactWindow
              ? const Rect.fromLTWH(10, 648, 370, 58)
              : const Rect.fromLTRB(466, 650, 1220, 708);
          expect(
            place,
            rectMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
          );
          expect(
            tester.getRect(buttonNamed('Undo')).right,
            lessThan(approved.right),
          );
          // Only the wide page has its header on the screen.
          if (window == wideWindow) {
            expect(
              buttonNamed('Delete downloads').hitTestable(),
              findsOneWidget,
            );
          }
        },
      );
    },
  );
}

void _partTests() {
  testWidgets('with a part on the device the buttons for the downloads stand '
      'where the approved pages have them', (tester) async {
    await drawAlbum(
      tester,
      albumState(),
      name: 'part',
      prepare: (window) async {
        if (window == wideWindow) {
          await hoverAlbumRow(tester, approvedRows[2].id);
        }
      },
      expectDrawn: (window) {
        if (window == compactWindow) {
          expectButtonsAt(tester, const {
            'Play album': Rect.fromLTWH(18, 506, 136, 44),
            'Delete downloads': Rect.fromLTWH(18, 560, 188, 44),
            'Download album': Rect.fromLTWH(218, 560, 156, 44),
          });
          expect(linesReading(tester, '4 of 11 · 22 MB'), hasLength(1));
          return;
        }
        expectButtonsAt(tester, const {
          'Play album': Rect.fromLTWH(470, 216, 132, 44),
          'Delete downloads': Rect.fromLTWH(470, 274, 210, 44),
          'Download album': Rect.fromLTWH(692, 274, 163.4, 44),
          'Select': Rect.fromLTWH(1110, 274, 106, 44),
        });
        expectTextsAt(tester, const {
          '4 of 11 · 22 MB': Offset(869.4, 287),
          'Salt Line': Offset(546, 350),
        });
      },
    );
  });

  testWidgets('with a part on the device and the text at 130% both buttons are '
      'whole beside the margins of a compact page', (tester) async {
    await drawAlbum(
      tester,
      albumState(),
      name: 'part',
      windows: const [compactWindow],
      textScale: 1.3,
      expectDrawn: (_) {
        for (final (label, drawn) in const [
          ('Delete downloads', 'DELETE DOWNLOADS'),
          ('Download album', 'DOWNLOAD ALBUM'),
        ]) {
          final button = tester.getRect(buttonNamed(label));
          expect(button.left, greaterThanOrEqualTo(18 - 0.1), reason: label);
          expect(button.right, lessThanOrEqualTo(374 + 0.1), reason: label);
          expect(linesReading(tester, drawn), isNotEmpty, reason: label);
        }
        expect(linesReading(tester, '4 of 11 · 22 MB'), hasLength(1));
      },
    );
  });
}

void _allTests() {
  testWidgets('with all of the album on the device the header says so and has '
      'no Download', (tester) async {
    await drawAlbum(
      tester,
      albumState(
        header: withSaved(11, bytes: 60000000, quality: '192 kbps'),
        rows: [
          for (final row in approvedRows)
            albumRow(
              row.id,
              number: row.number,
              title: row.title,
              length: row.length,
              download: const DownloadSaved(quality: '192 kbps'),
              isPlaying: row.isPlaying,
            ),
        ],
        offersDownload: false,
      ),
      name: 'all',
      expectDrawn: (_) {
        expect(linesReading(tester, 'Saved · 192 kbps'), isNotEmpty);
        expect(buttonNamed('Delete downloads'), findsOneWidget);
        expect(buttonNamed('Download album'), findsNothing);
      },
    );
  });
}

void _offlineTests() {
  testWidgets('offline a part of the album can play: its other tracks are '
      'dimmed, and there is no Download', (tester) async {
    await drawAlbum(
      tester,
      albumState(
        rows: [
          for (final row in approvedRows)
            albumRow(
              row.id,
              number: row.number,
              title: row.title,
              length: row.length,
              download: row.download,
              offersDownload: false,
              canPlay: row.download is DownloadSaved,
              isPlaying: row.isPlaying,
            ),
        ],
        offersDownload: false,
        canRefresh: false,
      ),
      name: 'offline',
      connection: 'offline',
      prepare: (window) async {
        if (window == compactWindow) await scrollAlbumTo(tester, 300);
      },
      expectDrawn: (_) {
        expect(
          spokenNode('Play album'),
          isSemantics(isButton: true, isEnabled: true),
        );
        expect(buttonNamed('Delete downloads'), findsOneWidget);
        for (final label in ['Download album', 'Download']) {
          expect(find.bySemanticsLabel(label), findsNothing, reason: label);
        }
        for (final row in approvedRows.take(4)) {
          final opacities = tester.widgetList<Opacity>(
            find.descendant(
              of: albumRowOf(row.id),
              matching: find.byType(Opacity),
            ),
          );
          expect(
            opacities.any((part) => part.opacity < 1),
            row.download is! DownloadSaved,
            reason: row.title,
          );
        }
      },
    );
  });
}

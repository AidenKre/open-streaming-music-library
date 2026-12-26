import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/ui/design/button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'album_page_stage.dart';

/// What the header says of the downloads of the album, and offers for them.
void main() {
  setUpAll(loadAppFonts);

  _offerTests();
  _compactPlaceTests();
  _deleteTests();
}

const _download = 'Download album';
const _delete = 'Delete downloads';

/// The buttons for the downloads, from the left.
List<String> _buttons(WidgetTester tester) {
  final there = [
    for (final label in [_download, _delete])
      if (buttonNamed(label).evaluate().isNotEmpty) label,
  ];
  double leftOf(String label) => tester.getRect(buttonNamed(label)).left;
  return there..sort((a, b) => leftOf(a).compareTo(leftOf(b)));
}

/// The lines of the header that tell of the downloads.
List<String> _texts(WidgetTester tester) {
  final firstRow = tester.getRect(albumRowOf('b')).top;
  return [
    for (final (:text, :rect) in linesOf(tester, find.byType(AlbumPage)))
      if (rect.top < firstRow && RegExp(r' of 11|Saved|\bMB\b').hasMatch(text))
        text,
  ];
}

typedef _Case = ({
  String onDevice,
  AlbumHeader header,
  bool isOffline,
  List<String> buttons,
  String text,
});

final List<_Case> _cases = [
  (
    onDevice: 'none',
    header: withSaved(0),
    isOffline: false,
    buttons: [_download],
    text: '0 of 11 on this device',
  ),
  (
    onDevice: 'a part',
    header: withSaved(4, bytes: 22000000, quality: '192 kbps'),
    isOffline: false,
    buttons: [_delete, _download],
    text: '4 of 11 · 22 MB',
  ),
  (
    onDevice: 'a part of an unknown size',
    header: withSaved(4, quality: '192 kbps'),
    isOffline: false,
    buttons: [_delete, _download],
    text: '4 of 11',
  ),
  (
    onDevice: 'a part, offline',
    header: withSaved(4, bytes: 22000000),
    isOffline: true,
    buttons: [_delete],
    text: '4 of 11 · 22 MB',
  ),
  (
    onDevice: 'all in one quality',
    header: withSaved(11, bytes: 60000000, quality: '192 kbps'),
    isOffline: false,
    buttons: [_delete],
    text: 'Saved · 192 kbps',
  ),
  (
    onDevice: 'all in two qualities',
    header: withSaved(11, bytes: 60000000),
    isOffline: false,
    buttons: [_delete],
    text: 'Saved',
  ),
];

AlbumState _stateOf(_Case it) => albumState(
  header: it.header,
  rows: [albumRow('b', number: 1, title: 'Air')],
  offersDownload: !it.isOffline && it.header.downloadedCount < 11,
);

void _offerTests() {
  testWidgets('the header offers and says what fits how many of the tracks are '
      'on the device', (tester) async {
    for (final it in _cases) {
      for (final window in [compactWindow, wideWindow]) {
        await showAlbum(tester, _stateOf(it), window: window);

        final where = '${it.onDevice}, ${window.width} wide';
        expect(_buttons(tester), it.buttons, reason: where);
        expect(_texts(tester), [it.text], reason: where);
      }
    }
  });
}

/// Has room for the text beside the buttons, but is not wide. The whole header
/// is in sight.
const _mediumWindow = Size(800, 1400);

void _compactPlaceTests() {
  testWidgets(
    'below a wide layout the text of a part stands on a line of its own '
    'between the two buttons and Select, and on a wide one beside them',
    (tester) async {
      final state = albumState(header: withSaved(4, bytes: 22000000));
      Rect textIn() => tester.getRect(find.text('4 of 11 · 22 MB'));

      for (final window in [compactWindow, _mediumWindow]) {
        for (final scale in [1.0, 1.3]) {
          setTextScale(tester, scale);
          await showAlbum(tester, state, window: window);
          final where = '${window.width} wide at $scale';
          for (final label in [_delete, _download]) {
            expect(
              textIn().top,
              greaterThanOrEqualTo(tester.getRect(buttonNamed(label)).bottom),
              reason: '$label, $where',
            );
          }
          expect(
            textIn().bottom,
            lessThanOrEqualTo(tester.getRect(spokenPart('Select')).center.dy),
            reason: where,
          );
        }
      }

      setTextScale(tester, 1);
      await showAlbum(tester, state, window: wideWindow);
      final download = tester.getRect(buttonNamed(_download));
      expect(textIn().left, greaterThan(download.right));
      expect(textIn().center.dy, closeTo(download.center.dy, 3));
    },
  );
}

void _deleteTests() {
  testWidgets('Delete downloads sends its own command, and none while an '
      'action is under way', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      for (final isBusy in [false, true]) {
        final commands = await showAlbum(
          tester,
          albumState(isBusy: isBusy),
          window: window,
        );

        final button = buttonNamed(_delete);
        expect(tester.widget<Button>(button).kind, ButtonKind.destructive);
        await tester.tap(button, warnIfMissed: false);
        expect(commands.calls, [if (!isBusy) 'delete downloads']);
      }
    }
  });
}

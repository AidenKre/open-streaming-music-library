import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/scenarios/fakes/item_menu_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/test_container.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/design/panel_stage.dart';
import 'item_menu_stage.dart';

void main() {
  _formTests();
  _goneTests();
  _deleteTests();
  _againTests();
}

const _forms = {TargetPlatform.macOS: Menu, TargetPlatform.iOS: Sheet};

/// 'Night Drive', of the first album.
final _song = TrackScope(sampleLibrary.playing);

/// Of its 9 tracks 3 are on the device.
const _paperHearts = AlbumScope(artistId: 1, albumId: 2);

/// The menu with its view model, over the sample library.
class _LiveMenu extends ItemMenuApp {
  factory _LiveMenu(WidgetTester tester, TargetPlatform platform) {
    final library = ScenarioItems();
    return _LiveMenu._(
      tester,
      testContainer(
        offline: false,
        overrides: [
          ...library.overrides,
          capabilitiesProvider.overrideWithValue(
            Capabilities(platform: platform),
          ),
        ],
      ),
      library,
    );
  }

  _LiveMenu._(super.tester, super.container, this.library);

  final ScenarioItems library;

  Future<void> open(LibraryScope scope) async {
    await openMenuOf(LibraryItemSubject(scope));
    await tester.pumpAndSettle();
  }

  Future<void> press(String words) async {
    await tester.tap(find.text(words));
    await tester.pumpAndSettle();
  }

  List<Destination> get destinations => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case DestinationEffect(:final destination)) destination,
  ];

  /// How many tracks of [_paperHearts] are on the device.
  int? get downloads => container
      .read(albumDownloadCountsProvider(_paperHearts.albumId))
      .value
      ?.downloaded;
}

void _formTests() {
  for (final MapEntry(key: platform, value: form) in _forms.entries) {
    testWidgets('on ${platform.name} the item menu is a $form, and only that '
        'closes on a press', (tester) async {
      final live = _LiveMenu(tester, platform);
      await live.show(window: wideWindow);
      await live.open(_song);
      expect(find.byType(form), findsOneWidget);
      expect(find.text('Night Drive'), findsOneWidget);

      await live.press('Go to album');
      expect(live.showsMenu, isFalse);
      expect(live.showsPage, isTrue);
      expect(live.destinations, [
        const OpenAlbum(AlbumScope(artistId: 1, albumId: 1)),
      ]);
    });
  }
}

void _goneTests() {
  group('the item leaves the library while its menu is open', () {
    for (final platform in _forms.keys) {
      testWidgets('and the menu closes, on ${platform.name}', (tester) async {
        final live = _LiveMenu(tester, platform);
        await live.show(window: wideWindow);
        for (final (item, other) in [
          (_song, const AlbumScope(artistId: 1, albumId: 3)),
          (_paperHearts, const AlbumScope(artistId: 1, albumId: 4)),
          (
            const ArtistScope(artistId: 2),
            const AlbumScope(artistId: 3, albumId: 7),
          ),
        ]) {
          await live.open(item);
          live.library.removeFromLibrary(other);
          await tester.pumpAndSettle();
          expect(live.showsMenu, isTrue, reason: '$item is still there');

          live.library.removeFromLibrary(item);
          await tester.pumpAndSettle();
          expect(live.showsMenu, isFalse, reason: '$item');
          expect(live.showsPage, isTrue);
        }
      });
    }
  });
}

void _deleteTests() {
  group('Delete downloads', () {
    for (final (answer, left) in [('Delete', 0), ('Cancel', 3)]) {
      testWidgets('asks with the number of downloads, and $answer leaves '
          '$left', (tester) async {
        final live = _LiveMenu(tester, TargetPlatform.iOS);
        await live.show();
        await live.open(_paperHearts);
        await live.press('Delete downloads');
        expect(live.showsMenu, isFalse);
        expect(spokenOnOpening(), 'Delete 3 downloads?');
        expect(live.downloads, 3);

        await tester.tap(buttonNamed(answer));
        await tester.pumpAndSettle();
        expect(live.downloads, left);
        expect(live.showsPage, isTrue);
      });
    }
  });
}

void _againTests() {
  testWidgets('a menu that was dismissed opens again', (tester) async {
    final live = _LiveMenu(tester, TargetPlatform.iOS);
    await live.show();
    for (var time = 1; time <= 3; time++) {
      await live.open(_paperHearts);
      expect(live.showsMenu, isTrue, reason: 'time $time');
      await goBack(tester);
      expect(live.showsMenu, isFalse, reason: 'time $time');
    }
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/library_harness.dart' show conversionOf;
import '../../repositories/catalog_seed.dart';
import 'item_menu_harness.dart';

const _air = LibraryItemSubject(air);
const _ann = LibraryItemSubject(ann);

/// The kinds of the actions in [state], without those every menu begins with.
List<String> _offered(ItemMenuState state) => [
  for (final action in state.actions)
    if (!const {
      ItemActionKind.play,
      ItemActionKind.shuffle,
      ItemActionKind.playNext,
      ItemActionKind.addToQueue,
    }.contains(action.kind))
      action.kind.name,
];

bool Function(ItemMenuState) _offers(List<String> kinds) =>
    (state) => listEquals(_offered(state), kinds);

void main() {
  _countTests();
  _reasonTests();
  _trackFactTests();
  _conversionTests();
  _currentEntryTests();
  _headTests();
  _openTests();
}

void _countTests() {
  test('the actions of an album and of an artist follow their own counts and '
      'the connection', () async {
    final h = await ItemMenuHarness.create();
    const partly = ['download', 'deleteDownload'];

    await h.shows(_air, _offers([...partly, 'goToArtist']));
    await h.shows(_ann, _offers(partly));
    await h.shows(
      const LibraryItemSubject(bo),
      (state) => state.head != null && _offers(['download'])(state),
    );

    h.goOffline();
    await h.shows(_air, _offers(['deleteDownload', 'goToArtist']));
  });

  test('the last download of an album that ends takes Download off its open '
      'menu', () async {
    final h = await ItemMenuHarness.create();
    for (var n = 4; n < 12; n++) {
      await h.finishDownload('a$n');
    }
    final menu = h.container.listen(itemMenuStateProvider(_air), (_, _) {});
    await h.shows(_air, _offers(['download', 'deleteDownload', 'goToArtist']));

    await h.finishDownload('a12');
    await h.shows(_air, _offers(['deleteDownload', 'goToArtist']));
    expect(menu.read().isOpen, isTrue);
  });

  test('until the counts are read nothing is deleted, and an action that is '
      'off offline gives no reason', () async {
    final h = await ItemMenuHarness.create(offline: true);
    final menu = h.container.listen(itemMenuStateProvider(_air), (_, _) {});

    final first = menu.read();
    expect(first.head, isNull);
    expect(first.isOpen, isTrue);
    expect(_offered(first), ['goToArtist']);
    expect(
      [for (final a in first.actions.take(4)) (a.isOff, a.offReason)],
      [for (var i = 0; i < 4; i++) (true, null)],
    );

    final read = await h.shows(_air, _offers(['deleteDownload', 'goToArtist']));
    expect(read.actions.any((a) => a.isOff), isFalse);
  });
}

void _reasonTests() {
  test('an action that is off says whether the device is offline or the server '
      'does not answer', () async {
    final h = await ItemMenuHarness.create();
    const zed = LibraryItemSubject(AlbumScope(artistId: 9, albumId: 4));
    for (final subject in [zed, await h.song('a4')]) {
      Future<String?> reasonOfPlay() async {
        final state = await h.shows(
          subject,
          (state) => state.actions.first.offReason != null,
        );
        return state.actions.first.offReason;
      }

      h.isServerBlocked = true;
      expect(await reasonOfPlay(), 'Unavailable until the server answers');
      h.goOffline();
      expect(await reasonOfPlay(), 'Nothing here plays offline.');
      h.goOnline();
    }
  });
}

void _trackFactTests() {
  test('the actions of a track follow its download while the menu is open, '
      'also when it turns out damaged', () async {
    final h = await ItemMenuHarness.create();
    final song = await h.song('a4');
    h.container.listen(itemMenuStateProvider(song), (_, _) {});
    List<String> menuWith(List<String> download) => [
      'goToAlbum',
      'goToArtist',
      ...download,
      'getInfo',
      'convert',
    ];

    await h.shows(song, _offers(menuWith(['download'])));
    await h.finishDownload('a4');
    await h.shows(song, _offers(menuWith(['deleteDownload'])));
    await h.damage('a4');
    await h.shows(
      song,
      _offers(menuWith(['downloadAgain', 'deleteDamagedFile'])),
    );
  });

  test('Go to album follows the album a sync gives the track while the menu is '
      'open', () async {
    final h = await ItemMenuHarness.create();
    const rest = ['goToArtist', 'download', 'getInfo', 'convert'];
    for (final subject in [await h.song('a4'), await h.entry(71, 'a5')]) {
      final uuid = (subject.scope as TrackScope).track.uuidId;
      final all = [
        ...rest,
        if (subject is QueueEntrySubject) 'removeFromQueue',
      ];
      Future<void> syncAlbum(int? albumId) =>
          (h.db.update(h.db.trackmetadata)..where((t) => t.uuidId.equals(uuid)))
              .write(TrackmetadataCompanion(albumId: Value(albumId)));
      h.container.listen(itemMenuStateProvider(subject), (_, _) {});
      await h.shows(subject, _offers(['goToAlbum', ...all]));

      await syncAlbum(null);
      await h.shows(subject, _offers(all));

      await syncAlbum(moth.albumId);
      await h.shows(subject, _offers(['goToAlbum', ...all]));
      h.commands(subject).pressAction(ItemActionKind.goToAlbum);
      expect(h.destinations.last, const OpenAlbum(moth));
    }
    expect(h.destinations, hasLength(2));
  });

  test('Convert is asked for the codec of the track', () async {
    final h = await ItemMenuHarness.create();

    expect(_offered(await h.shows(await h.song('m1'), (_) => true)), [
      'goToAlbum',
      'goToArtist',
      'download',
      'getInfo',
    ]);
    expect(_offered(await h.shows(await h.entry(71, 'a4'), (_) => true)), [
      'goToAlbum',
      'goToArtist',
      'download',
      'getInfo',
      'convert',
      'removeFromQueue',
    ]);
  });
}

void _conversionTests() {
  test('only a conversion of this track that has not ended turns Convert into '
      'Cancel conversion', () async {
    final h = await ItemMenuHarness.create();
    final song = await h.song('a4');
    final menu = h.container.listen(itemMenuStateProvider(song), (_, _) {});
    String last() => menu.read().actions.last.kind.name;
    final others = [
      conversionOf('a5', jobId: 1),
      conversionOf('a4', jobId: 2, status: const ConversionDone()),
      conversionOf('a4', jobId: 3, status: const ConversionCancelled()),
    ];

    h.conversions.put(others);
    expect(last(), 'convert');
    for (final status in const [ConversionQueued(), ConversionRunning()]) {
      h.conversions.put([
        ...others,
        conversionOf('a4', jobId: 4, status: status),
      ]);
      expect(last(), 'cancelConversion');
    }
    h.conversions.put(others);
    expect(last(), 'convert');
  });
}

void _currentEntryTests() {
  test('Remove from queue is off for the entry the queue is at, and follows '
      'the queue while the menu is open', () async {
    final h = await ItemMenuHarness.create();
    final entry = await h.entry(71, 'a4');
    final menu = h.container.listen(itemMenuStateProvider(entry), (_, _) {});
    (bool, String?) removal() {
      final last = menu.read().actions.last;
      expect(last.kind, ItemActionKind.removeFromQueue);
      return (last.isOff, last.offReason);
    }

    h.player.moveTo(72);
    expect(removal(), (false, null));

    h.player.moveTo(71);
    expect(removal(), (true, 'This is the current track.'));
    h.commands(entry).pressAction(ItemActionKind.removeFromQueue);
    await h.container.pump();
    expect(menu.read().isOpen, isTrue);
    expect(h.calls, isEmpty);

    h.player.moveTo(72);
    expect(removal(), (false, null));
  });
}

/// Waits until the menu of [subject] has the head [expected].
Future<void> _expectHead(
  ItemMenuHarness h,
  ItemMenuSubject subject,
  ItemMenuHead expected,
) async {
  final heads = <ItemMenuHead?>{};
  await h.shows(subject, (state) {
    heads.add(state.head);
    return state.head == expected;
  });
  expect(
    heads.where((head) => head?.subtitle?.contains(' 0 ') ?? false),
    isEmpty,
    reason: 'a number that is not read yet is left out',
  );
}

void _headTests() {
  group('the head of', () {
    for (final (name, subject, title, inSheet, atRow, art) in [
      ('an album', air, 'Air', 'Ann · 1999', 'Ann · 1999 · 12 tracks', 31),
      ('an album without a year', moth, 'Moth', 'Ann', 'Ann · 1 track', null),
      (
        'singles',
        singles,
        'Ann - Singles',
        'Ann · 2021',
        'Ann · 2021 · 2 tracks',
        null,
      ),
      (
        'an artist with singles',
        ann,
        'Ann',
        'Artist · 2 albums · 2 singles',
        'Artist · 2 albums · 2 singles · 15 tracks',
        31,
      ),
      (
        'an artist without',
        bo,
        'Bo',
        'Artist · 1 album',
        'Artist · 1 album · 1 track',
        null,
      ),
    ]) {
      test(name, () async {
        for (final (platform, subtitle) in [
          (TargetPlatform.iOS, inSheet),
          (TargetPlatform.macOS, atRow),
        ]) {
          await _expectHead(
            await ItemMenuHarness.create(platform: platform),
            LibraryItemSubject(subject),
            ItemMenuHead(title: title, subtitle: subtitle, coverArtId: art),
          );
        }
      });
    }

    test('an artist, whose albums without a track are not counted, and who '
        'follows a new name', () async {
      final h = await ItemMenuHarness.create();
      const subject = LibraryItemSubject(bo);
      await CatalogSeed(h.db).album(5, artistId: 9, name: 'Empty');
      h.container.listen(itemMenuStateProvider(subject), (_, _) {});
      Future<void> showsName(String name) => h.shows(
        subject,
        (state) =>
            state.head ==
            ItemMenuHead(title: name, subtitle: 'Artist · 1 album'),
      );
      await showsName('Bo');

      await (h.db.update(h.db.artists)..where((a) => a.id.equals(9))).write(
        const ArtistsCompanion(name: Value('Bob')),
      );
      await showsName('Bob');
    });

    test('a track, which is there at once and follows an edit', () async {
      final h = await ItemMenuHarness.create();
      for (final subject in [await h.song('a1'), await h.entry(71, 'a1')]) {
        final menu = h.container.listen(
          itemMenuStateProvider(subject),
          (_, _) {},
        );
        expect(
          menu.read().head,
          const ItemMenuHead(
            title: 'Night Drive',
            subtitle: 'Ann · Air',
            coverArtId: 31,
          ),
        );
      }

      await (h.db.update(
        h.db.trackmetadata,
      )..where((t) => t.uuidId.equals('a1'))).write(
        const TrackmetadataCompanion(title: Value(null), artist: Value(null)),
      );
      const unnamed = ItemMenuHead(
        title: 'Unknown track',
        subtitle: 'Air',
        coverArtId: 31,
      );
      await h.shows(await h.song('a1'), (state) => state.head == unnamed);
    });
  });
}

void _openTests() {
  test(
    'the menu stands at its row on a desktop and is a sheet on a phone',
    () async {
      for (final (platform, isAnchored) in [
        (TargetPlatform.macOS, true),
        (TargetPlatform.android, false),
      ]) {
        final h = await ItemMenuHarness.create(platform: platform);
        final state = await h.shows(_ann, (_) => true);
        expect(state.isAnchored, isAnchored);
      }
    },
  );

  test(
    'a dismissed menu stays closed when its facts change, and runs nothing',
    () async {
      final h = await ItemMenuHarness.create();
      final menu = h.container.listen(itemMenuStateProvider(_air), (_, _) {});
      await h.shows(_air, (state) => state.head != null);

      h.commands(_air).pressDismiss();
      expect(menu.read().isOpen, isFalse);

      h.goOffline();
      final offline = await h.shows(
        _air,
        _offers(['deleteDownload', 'goToArtist']),
      );
      expect(offline.isOpen, isFalse);
      h.commands(_air)
        ..pressAction(ItemActionKind.play)
        ..pressAction(ItemActionKind.goToArtist);
      await h.container.pump();
      expect(h.calls, isEmpty);
      expect(h.destinations, isEmpty);
    },
  );

  for (final (name, uuids, subjectIn) in [
    ('a track', ['a4'], (ItemMenuHarness h) => h.song('a4')),
    ('a queue entry', ['a4'], (ItemMenuHarness h) => h.entry(71, 'a4')),
    (
      'an album',
      ['m1'],
      (ItemMenuHarness h) async => const LibraryItemSubject(moth),
    ),
    (
      'an artist',
      ['z1'],
      (ItemMenuHarness h) async => const LibraryItemSubject(bo),
    ),
  ]) {
    test('the menu of $name closes when that leaves the library', () async {
      final h = await ItemMenuHarness.create();
      final subject = await subjectIn(h);
      final menu = h.container.listen(
        itemMenuStateProvider(subject),
        (_, _) {},
      );
      await h.shows(subject, (state) => state.head != null);

      await h.removeFromLibrary(['a5']);
      await h.container.pump();
      expect(menu.read().isOpen, isTrue, reason: 'another track left');

      await h.removeFromLibrary(uuids);
      await h.shows(subject, (state) => !state.isOpen);
    });
  }
}

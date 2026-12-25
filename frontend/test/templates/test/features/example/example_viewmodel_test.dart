import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:riverpod/riverpod.dart';

import '../../../../helpers/close_top_page.dart';
import '../../../../helpers/run_async_until.dart';
import '../../../app/features/example/example_viewmodel.dart';

final _whiteRoom = sampleLibrary.albums.last;
final _paperHearts = sampleLibrary.albums[1];

AlbumScope _scopeOf(AlbumUI album) =>
    AlbumScope(artistId: album.artistId, albumId: album.id);

AlbumSummary _summaryOf(AlbumUI album, {int trackCount = 11}) => AlbumSummary(
  album: album,
  trackCount: trackCount,
  duration: null,
  codec: null,
  sampleRateHz: null,
  downloadedCount: 0,
  downloadedBytes: null,
  downloadedQuality: null,
);

/// The pages of albums whose reads a test answers itself.
class _Pages {
  /// The reads of each album that were started, oldest first.
  final reads = <AlbumScope, List<StreamController<AlbumSummary?>>>{};

  late final container = ProviderContainer.test(
    overrides: [
      albumSummaryProvider.overrideWith((ref, album) {
        final read = StreamController<AlbumSummary?>();
        ref.onDispose(read.close);
        (reads[album] ??= []).add(read);
        return read.stream;
      }),
    ],
  );

  /// Listens to the page of [album], as its view does.
  ProviderSubscription<ExampleState> open(AlbumUI album) =>
      container.listen(exampleStateProvider(_scopeOf(album)), (_, _) {});

  void answer(AlbumUI album, AlbumSummary? summary) =>
      reads[_scopeOf(album)]!.last.add(summary);

  /// An [Error], which Riverpod does not read again by itself.
  void fail(AlbumUI album) =>
      reads[_scopeOf(album)]!.last.addError(StateError('disk I/O error'));

  ExampleCommands commands(AlbumUI album) =>
      container.read(exampleCommandsProvider(_scopeOf(album)));

  /// Waits for [state] on the page of [album].
  Future<void> shows(AlbumUI album, ExampleState state) =>
      waitForEmission<ExampleState>(
        subscribe: (onValue) => container
            .listen(
              exampleStateProvider(_scopeOf(album)),
              (_, state) => onValue(state),
              fireImmediately: true,
            )
            .close,
        matches: (shown) => shown == state,
      );

  /// Waits until the last read of [album] has failed.
  Future<void> hasFailed(AlbumUI album) =>
      waitForEmission<AsyncValue<AlbumSummary?>>(
        subscribe: (onValue) => container
            .listen(
              albumSummaryProvider(_scopeOf(album)),
              (_, read) => onValue(read),
              fireImmediately: true,
            )
            .close,
        matches: (read) => read.hasError,
      );

  List<Effect> get effects => [
    for (final queued in container.read(effectsQueueProvider)) queued.effect,
  ];
}

const _loading = ExampleState(status: LoadingStatus());
const _failed = ExampleState(
  status: ErrorStatus(message: exampleLoadFailedMessage, canRetry: true),
);
const _whiteRoomShown = ExampleState(
  status: ReadyStatus(),
  title: 'White Room',
  artist: 'Mira Velde',
  trackCount: 11,
);

void main() {
  _readingTests();
  _commandTests();
  _lifetimeTests();
}

void _readingTests() {
  test('the page loads until the album is read, and follows its changes, also '
      'past a failure', () async {
    final pages = _Pages();
    final view = pages.open(_whiteRoom);
    expect(view.read(), _loading);

    pages.answer(_whiteRoom, _summaryOf(_whiteRoom));
    await pages.shows(_whiteRoom, _whiteRoomShown);

    pages.fail(_whiteRoom);
    await pages.hasFailed(_whiteRoom);
    expect(view.read(), _whiteRoomShown);

    pages.answer(_whiteRoom, _summaryOf(_whiteRoom, trackCount: 12));
    const changed = ExampleState(
      status: ReadyStatus(),
      title: 'White Room',
      artist: 'Mira Velde',
      trackCount: 12,
    );
    await pages.shows(_whiteRoom, changed);
  });

  test(
    'an album without a name has a stand-in, and an artist that is not known '
    'is null',
    () async {
      final pages = _Pages();
      pages.open(_whiteRoom);
      pages.answer(
        _whiteRoom,
        _summaryOf(
          AlbumUI(id: _whiteRoom.id, artistId: _whiteRoom.artistId),
          trackCount: 1,
        ),
      );
      await pages.shows(
        _whiteRoom,
        const ExampleState(
          status: ReadyStatus(),
          title: 'Unknown album',
          trackCount: 1,
        ),
      );
    },
  );

  test('an album that goes out of the library is gone', () async {
    final pages = _Pages();
    pages.open(_whiteRoom);
    pages.answer(_whiteRoom, _summaryOf(_whiteRoom));
    await pages.shows(_whiteRoom, _whiteRoomShown);

    pages.answer(_whiteRoom, null);
    await pages.shows(
      _whiteRoom,
      const ExampleState(status: EmptyStatus(message: exampleGoneMessage)),
    );
  });
}

void _commandTests() {
  test('Try again reads the album again only after a failure', () async {
    final pages = _Pages();
    pages.open(_whiteRoom);
    final reads = pages.reads[_scopeOf(_whiteRoom)]!;
    pages.commands(_whiteRoom).retry();
    await pages.container.pump();
    expect(reads, hasLength(1), reason: 'it was being read');

    pages.fail(_whiteRoom);
    await pages.shows(_whiteRoom, _failed);
    pages.commands(_whiteRoom).retry();
    await pages.container.pump();
    expect(reads, hasLength(2));

    pages.answer(_whiteRoom, _summaryOf(_whiteRoom));
    await pages.shows(_whiteRoom, _whiteRoomShown);
    pages.commands(_whiteRoom).retry();
    await pages.container.pump();
    expect(reads, hasLength(2), reason: 'it was there');
  });

  test('a press on the artist opens the artist of the album once the album is '
      'there', () async {
    final pages = _Pages();
    pages.open(_whiteRoom);
    pages.commands(_whiteRoom).pressArtist();
    expect(pages.effects, isEmpty);

    pages.answer(_whiteRoom, _summaryOf(_whiteRoom));
    await pages.shows(_whiteRoom, _whiteRoomShown);
    pages.commands(_whiteRoom).pressArtist();
    expect(pages.effects, [
      DestinationEffect(OpenArtist(ArtistScope(artistId: _whiteRoom.artistId))),
    ]);
  });
}

void _lifetimeTests() {
  test('each album has a view model of its own', () async {
    final pages = _Pages();
    pages
      ..open(_whiteRoom)
      ..open(_paperHearts)
      ..answer(_paperHearts, _summaryOf(_paperHearts, trackCount: 9))
      ..fail(_whiteRoom);

    await pages.shows(_whiteRoom, _failed);
    await pages.shows(
      _paperHearts,
      const ExampleState(
        status: ReadyStatus(),
        title: 'Paper Hearts',
        artist: 'Mira Velde',
        trackCount: 9,
      ),
    );
  });

  test('the view model lives while its page is open on a tab, also when it is '
      'not drawn, and ends with it', () async {
    final pages = _Pages();
    final page = exampleStateProvider(_scopeOf(_whiteRoom));
    pages.container
        .read(navigationCommandsProvider)
        .open(OpenAlbum(_scopeOf(_whiteRoom)));
    pages.open(_whiteRoom).close();
    await pages.container.pump();
    expect(pages.container.exists(page), isTrue);

    closeTopPage(pages.container);
    await pages.container.pump();
    expect(pages.container.exists(page), isFalse);
  });
}

// What the app knows of the cover disk cache while it is read and cleared.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/cover_cache_status.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';

import '../helpers/memory_cover_cache.dart';
import '../helpers/no_server_api.dart';
import '../helpers/steered_cover_cache.dart';
import '../helpers/test_container.dart';

/// The covers of downloaded tracks, which only counts how often it is emptied.
class _DownloadedCovers extends LocalCoverArtStore {
  _DownloadedCovers() : super(Directory('/nowhere'), noServerApi());

  int clearings = 0;

  @override
  Future<void> clear() async => clearings++;
}

class _Rig {
  _Rig(CoverDiskCache? cache) {
    container = testContainer(
      overrides: [
        coverArtDiskCacheProvider.overrideWithValue(cache),
        localCoverArtStoreProvider.overrideWithValue(downloaded),
      ],
    );
    _view = container.listen(coverCacheStatusProvider, (_, _) {});
  }

  final downloaded = _DownloadedCovers();
  late final ProviderContainer container;
  late final ProviderSubscription<CoverCacheStatus?> _view;

  CoverCacheStatus? get status => _view.read();

  Future<void> clear() =>
      container.read(coverCacheStatusProvider.notifier).clear();
}

void main() {
  _wholeCacheTests();
  _clearingTests();
  _failureTests();
}

void _wholeCacheTests() {
  test('the size is unknown until it is read, and Clear takes it to 0 without '
      'the covers of downloaded tracks', () async {
    final covers = MemoryCoverCache();
    await covers.fetch('http://s/cover_art/1');
    await covers.put('drawn', 25);
    final rig = _Rig(covers.cache);
    expect(rig.status, const CoverCacheStatus());

    // Reads run in turn, so the first one has ended by then.
    await covers.cache.sizeInBytes();
    expect(rig.status, const CoverCacheStatus(bytes: 65));

    await rig.clear();
    expect(rig.status, const CoverCacheStatus(bytes: 0));
    expect(covers.files.bytes, 0);
    expect(rig.downloaded.clearings, 0);
  });

  test(
    'without a disk cache there is no status and nothing to clear',
    () async {
      final rig = _Rig(null);
      await rig.clear();
      expect(rig.status, isNull);
    },
  );
}

void _clearingTests() {
  test('it is being cleared until the size after it is read, and a second '
      'Clear does nothing', () async {
    final covers = SteeredCoverCache();
    final rig = _Rig(covers);
    final cleared = rig.clear();
    await rig.clear();
    expect(covers.clearings, hasLength(1));
    expect(rig.status, const CoverCacheStatus(isClearing: true));

    // The read of before the press ends only now.
    covers.sizes.first.complete(80);
    await covers.sizes.first.future;
    expect(rig.status, const CoverCacheStatus(bytes: 80, isClearing: true));

    covers.clearings.single.complete();
    await covers.clearings.single.future;
    expect(rig.status, const CoverCacheStatus(bytes: 80, isClearing: true));

    covers.sizes.last.complete(0);
    await cleared;
    expect(rig.status, const CoverCacheStatus(bytes: 0));
  });

  test('a Clear goes on when nobody looks any more', () async {
    final covers = SteeredCoverCache();
    final rig = _Rig(covers);
    final cleared = rig.clear();
    rig.container.dispose();

    covers.clearings.single.complete();
    await expectLater(cleared, completes);
  });
}

void _failureTests() {
  test('a Clear that fails is told with the size that is left, until the next '
      'one is pressed', () async {
    final covers = SteeredCoverCache();
    final rig = _Rig(covers);
    covers.sizes.single.complete(80);
    await covers.sizes.single.future;

    final failed = rig.clear();
    covers.clearings.single.completeError(StateError('no index yet'));
    await expectLater(covers.clearings.single.future, throwsStateError);
    covers.sizes.last.complete(50);
    await failed;
    expect(rig.status, const CoverCacheStatus(bytes: 50, clearFailed: true));

    final again = rig.clear();
    expect(rig.status, const CoverCacheStatus(bytes: 50, isClearing: true));
    covers.clearings.last.complete();
    await covers.clearings.last.future;
    covers.sizes.last.complete(0);
    await again;
    expect(rig.status, const CoverCacheStatus(bytes: 0));
  });

  test('a size that cannot be read is unknown, also after one that was '
      'known', () async {
    final covers = SteeredCoverCache();
    final rig = _Rig(covers);
    covers.sizes.single.complete(80);
    await covers.sizes.single.future;

    final cleared = rig.clear();
    covers.clearings.single.complete();
    await covers.clearings.single.future;
    covers.sizes.last.completeError(StateError('no index'));
    await cleared;
    expect(rig.status, const CoverCacheStatus());
  });
}

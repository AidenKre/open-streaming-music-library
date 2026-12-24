// The clean-up of the cover disk cache: how much work a full cache and Clear
// are, and pictures that are still on their way when it is cleared. Files,
// index and server are in memory.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/memory_cover_cache.dart';

String _url(int id) => 'http://s/cover_art/$id';

const _onItsWay = 'a cover on its way when the cache is cleared';

extension on MemoryCoverCache {
  /// The bytes that a load of cover [id] ends with.
  Future<Uint8List> load(int id) async =>
      (await cache.getSingleFile(_url(id))).readAsBytes();

  Future<void> expectEmpty() async {
    expect(await cache.sizeInBytes(), 0);
    expect(files.bytes, 0);
    expect(await index.getAllObjects(), isEmpty);
  }
}

void main() {
  _fullCacheTests();
  _clearTests();
  _onTheirWayTests();
  _askedForAgainTests();
  _manyStepsTests();
}

void _fullCacheTests() {
  test('20 covers one after the other on a full cache read the whole index at '
      'most twice', () async {
    // Room for 100 pictures of 40 bytes.
    final rig = MemoryCoverCache(limit: 4000);
    for (var id = 1; id <= 100; id++) {
      await rig.fetch(_url(id));
    }
    expect(await rig.cache.sizeInBytes(), 4000);
    rig.index.fullReads = 0;

    for (var id = 101; id <= 120; id++) {
      await rig.fetch(_url(id));
      expect(rig.files.bytes, lessThanOrEqualTo(4000));
    }

    expect(rig.index.fullReads, inInclusiveRange(1, 2));
    // The oldest went, and no more than there was need for.
    expect(await rig.cache.getFileFromCache(_url(1)), isNull);
    expect(await rig.cache.getFileFromCache(_url(120)), isNotNull);
    expect(rig.files.bytes, greaterThanOrEqualTo(3600));
  });
}

void _clearTests() {
  test('Clear removes 50 covers with one delete of the rows, and every '
      'file', () async {
    final rig = MemoryCoverCache(limit: 4000);
    for (var id = 1; id <= 50; id++) {
      await rig.fetch(_url(id));
    }
    expect(rig.files.bytes, 2000);

    await rig.cache.clear();

    expect(rig.index.deletes, [50]);
    await rig.expectEmpty();
  });
}

void _onTheirWayTests() {
  group(_onItsWay, () {
    test('is shown but not kept', () async {
      final rig = MemoryCoverCache();
      rig.server.holds = true;
      final load = rig.load(1);
      await pumpEventQueue();

      await rig.cache.clear();
      rig.server.answerNext();

      expect(await load, hasLength(40));
      await pumpEventQueue();
      await rig.expectEmpty();
    });

    test('is not kept either when it was to replace an old picture', () async {
      final rig = MemoryCoverCache();
      await rig.cache.putFile(
        _url(1),
        Uint8List(25),
        maxAge: const Duration(days: -1),
      );
      rig.server.holds = true;
      final load = rig.load(1);
      await pumpEventQueue();

      await rig.cache.clear();
      rig.server.answerNext();

      expect(await load, hasLength(40));
      await pumpEventQueue();
      await rig.expectEmpty();
    });

    test('is not kept either when the app stores it itself', () async {
      final rig = MemoryCoverCache();

      final stored = rig.cache.putFile(_url(1), Uint8List(30));
      final cleared = rig.cache.clear();

      expect(await (await stored).readAsBytes(), hasLength(30));
      await cleared;
      await pumpEventQueue();
      await rig.expectEmpty();
    });
  });
}

void _askedForAgainTests() {
  group(_onItsWay, () {
    test('is not given to a load of the same cover that begins after '
        'it', () async {
      // Another library: the same address has another picture.
      var length = 40;
      final rig = MemoryCoverCache(lengthOf: (_) => length);
      rig.server.holds = true;
      final old = rig.load(1);
      await pumpEventQueue();

      await rig.cache.clear();
      length = 55;
      final next = rig.load(1);
      await pumpEventQueue();
      rig.server.answerNext();
      expect(await old, hasLength(40));
      await pumpEventQueue();
      expect(await rig.cache.getFileFromCache(_url(1)), isNull);
      rig.server.answerNext();

      expect(await next, hasLength(55));
      await pumpEventQueue();
      expect(await rig.cache.sizeInBytes(), 55);
      expect(rig.files.bytes, 55);
    });

    test('is not given to a read either while it is being removed', () async {
      final rig = MemoryCoverCache();
      rig.server.holds = true;
      var ended = false;
      final load = rig.load(1).whenComplete(() => ended = true);
      await pumpEventQueue();

      await rig.cache.clear();
      rig.server.answerNext();
      while (!ended) {
        expect(await rig.holds(_url(1)), isFalse);
        await pumpEventQueue(times: 1);
      }

      expect(await load, hasLength(40));
      await rig.expectEmpty();
    });

    test('and was asked for twice leaves the picture of the load after '
        'it', () async {
      var length = 40;
      final rig = MemoryCoverCache(lengthOf: (_) => length);
      rig.server.holds = true;
      final old = [rig.load(1), rig.load(1)];
      await pumpEventQueue();

      await rig.cache.clear();
      rig.server.holds = false;
      length = 55;
      final next = rig.load(1);
      rig.server.answerNext();

      expect(await Future.wait(old), everyElement(hasLength(40)));
      expect(await next, hasLength(55));
      await pumpEventQueue();
      expect(await rig.holds(_url(1)), isTrue);
      expect(rig.files.bytes, 55);
    });

    test('that then fails leaves its address to the load after it', () async {
      final rig = MemoryCoverCache();
      rig.server.holds = true;
      final oldFails = expectLater(rig.load(1), throwsStateError);
      await pumpEventQueue();

      await rig.cache.clear();
      final next = rig.load(1);
      await pumpEventQueue();
      rig.server.failNext();
      await oldFails;
      await pumpEventQueue();
      rig.server.answerNext();

      expect(await next, hasLength(40));
      expect(await rig.cache.sizeInBytes(), 40);
    });
  });
}

void _manyStepsTests() {
  test('over many loads, answers and Clears every picture in the cache was '
      'asked for after the last Clear, and size, files and limit '
      'agree', () async {
    const limit = 300;
    var clears = 0;
    // The length tells after how many Clears a picture was asked for.
    final rig = MemoryCoverCache(limit: limit, lengthOf: (_) => 20 + clears);
    rig.server.holds = true;
    final random = Random(7);

    for (var step = 0; step < 300; step++) {
      switch (random.nextInt(8)) {
        case 0:
          clears++;
          await rig.cache.clear();
        case < 5 when rig.server.held < 6:
          rig.load(random.nextInt(25)).ignore();
        case _ when rig.server.held > 0:
          rig.server.answerNext();
      }
      await pumpEventQueue();

      final size = await rig.cache.sizeInBytes();
      expect(size, lessThanOrEqualTo(limit), reason: 'step $step');
      expect(rig.files.bytes, size, reason: 'step $step');
      final kept = await rig.index.getAllObjects();
      expect(size, kept.length * (20 + clears), reason: 'step $step');
    }
    expect(clears, greaterThan(20));
  });
}

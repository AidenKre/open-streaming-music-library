import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'fake_uploads_api.dart';
import 'memory_upload_source.dart';

void main() {
  late FakeUploadsApi api;

  setUp(() => api = FakeUploadsApi());

  void put(String itemUuid) {
    unawaited(
      api.putContent(
        itemUuid,
        MemoryUploadSource([
          [1],
        ]),
        expectedLength: 1,
        expectedSha256: 'ab' * 32,
      ),
    );
  }

  test('a PUT already made answers at once', () async {
    put('i-1');

    expect(await api.putEntered(itemUuid: 'i-1'), same(api.puts.single));
  });

  test('a wait for one item is not answered by a PUT of another', () async {
    var done = false;
    final entered = api.putEntered(itemUuid: 'i-2');
    unawaited(entered.then((_) => done = true));
    put('i-1');
    await pumpEventQueue();
    expect(done, isFalse);

    put('i-2');
    expect(await entered, same(api.puts.last));
  });

  test('a count of two answers the second PUT of the same item', () async {
    final entered = api.putEntered(itemUuid: 'i-1', count: 2);
    put('i-1');
    put('i-1');

    expect(await entered, same(api.puts[1]));
  });
}

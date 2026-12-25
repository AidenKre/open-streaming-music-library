// Reading the files of an uploaded batch from the server page by page.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart' show UploadTransferAborted;
import 'package:frontend/api/gated_send.dart' show BindingWait;
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_item_pages.dart';

import '../../helpers/fake_uploads_api.dart';

UploadItemPage _page(List<String> items, {String? next}) =>
    UploadItemPage.fromJson({
      'items': [for (final item in items) itemJson(item)],
      'next_after': next,
    });

List<String> _names(List<UploadItem> items) => [
  for (final item in items) item.itemUuid,
];

void _orderTests() {
  test('the files of two pages come in the order of the server, and the '
      'second page is asked for once the first is dealt with', () async {
    final api = FakeUploadsApi()
      ..onListItems = (_, after) async => switch (after) {
        null => _page(['z', 'm'], next: 'mark-1'),
        'mark-1' => _page(['a']),
        _ => throw StateError('no page after $after'),
      };

    final read = <(String, int)>[];
    await for (final items in uploadItemPages(api, 'b-7')) {
      await pumpEventQueue();
      read.add((_names(items).join(' '), api.calls.length));
    }

    expect(read, [('z m', 1), ('a', 2)]);
    expect(api.calls, ['listItems b-7', 'listItems b-7']);
  });
}

// Each reading takes one page more than expected, so that one without an end
// fails instead of running for ever.
void _repeatedMarkTests() {
  test('a second page that repeats the mark of the first is the last one '
      'read', () async {
    final api = FakeUploadsApi()
      ..onListItems = (_, after) async =>
          _page([if (after == null) 'a' else 'b'], next: 'mark-1');

    final pages = await uploadItemPages(
      api,
      'b-7',
    ).take(3).map(_names).toList();

    expect(pages, [
      ['a'],
      ['b'],
    ]);
    expect(api.calls, hasLength(2));
  });

  test('a mark that comes back after another one ends the reading '
      'too', () async {
    const next = {null: 'mark-1', 'mark-1': 'mark-2', 'mark-2': 'mark-1'};
    final api = FakeUploadsApi()
      ..onListItems = (_, after) async =>
          _page(['after $after'], next: next[after]);

    final pages = await uploadItemPages(
      api,
      'b-7',
    ).take(4).map(_names).toList();

    expect(pages, [
      ['after null'],
      ['after mark-1'],
      ['after mark-2'],
    ]);
  });
}

void _callTests() {
  test('every page waits for the server check as asked, and the stop signal '
      'ends the call that is out', () async {
    final stop = Completer<void>();
    final secondAsked = Completer<void>();
    final api = FakeUploadsApi()
      ..onListItems = (_, after) {
        if (after == null) return Future.value(_page(['a'], next: 'mark-1'));
        secondAsked.complete();
        return Completer<UploadItemPage>().future;
      };

    final pages = <List<String>>[];
    final reading = () async {
      await for (final items in uploadItemPages(
        api,
        'b-7',
        abortTrigger: stop.future,
        wait: BindingWait.failFast,
      )) {
        pages.add(_names(items));
      }
    }();
    final ended = expectLater(reading, throwsA(isA<UploadTransferAborted>()));
    await Future.any([secondAsked.future, ended]);
    stop.complete();
    await ended;

    expect(pages, [
      ['a'],
    ]);
    expect(api.listItemsWaits, [BindingWait.failFast, BindingWait.failFast]);
  });
}

void main() {
  _orderTests();
  _repeatedMarkTests();
  _callTests();
}

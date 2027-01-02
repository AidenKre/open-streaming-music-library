// What the Search page says of a search without a row while the filter is on.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'search_harness.dart';

const _hidden = EmptyStatus(
  message: 'No results for “moth”.',
  actions: [PageAction.browseServer],
);

/// Searches for [text] with the Downloaded filter on, and waits until every
/// section has been answered without a row.
Future<void> _searchWithoutRows(SearchHarness h, String text) async {
  h.listen();
  if (!h.state.isDownloadedOnly) h.commands.pressDownloaded();
  h.commands.submitSearchText(text);
  await turnsUntil(
    () => MediaKind.values.every(
      (kind) => h.container
          .read(
            searchRowsOf((
              query: ListQuery(
                kind: kind,
                sort: LibrarySort.bestMatch,
                searchText: text,
                filter: LibraryFilter.downloaded,
              ),
              atMost: kind.sectionRows,
            )),
          )
          .rows
          .loadedEmpty,
    ),
    reason: 'the rows of $text',
  );
  await h.container.pump();
}

/// Has the numbers of the whole library for a search, of [kinds], wait for the
/// returned gate.
Completer<void> _holdNumbers(SearchHarness h, List<MediaKind> kinds) {
  final gate = Completer<void>();
  h.reads
    ..countsGate = gate.future
    ..isCountHeld = (query) =>
        query.searchText.isNotEmpty &&
        query.filter == LibraryFilter.all &&
        kinds.contains(query.kind);
  return gate;
}

void main() {
  _waitTest();
  _partlyReadTest();
}

void _waitTest() {
  test(
    'a search without a row is loading until it is known what the filter '
    'hides, and then says so',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(onDevice: const {});
      final numbers = _holdNumbers(h, MediaKind.values);
      await _searchWithoutRows(h, 'moth');
      expect(h.state.status, const LoadingStatus());

      numbers.complete();
      await h.shows((state) => state.status == _hidden);
      expect(
        h.states.map((state) => state.status).whereType<EmptyStatus>(),
        everyElement(_hidden),
      );
    }),
  );
}

void _partlyReadTest() {
  test(
    'one number that is not read keeps a search loading only while no other '
    'shows that the filter hides something',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(onDevice: const {});
      final numbers = _holdNumbers(h, [MediaKind.tracks]);
      await _searchWithoutRows(h, 'zzz');
      expect(h.state.status, const LoadingStatus());

      await _searchWithoutRows(h, 'moth');
      await h.shows((state) => state.status == _hidden);

      numbers.complete();
      h.reads.isCountFailing = (query) =>
          query.searchText == 'dust' && query.filter == LibraryFilter.all;
      await _searchWithoutRows(h, 'dust');
      await h.shows(
        (state) =>
            state.status ==
            const EmptyStatus(message: 'No results for “dust”.'),
      );
    }),
  );
}

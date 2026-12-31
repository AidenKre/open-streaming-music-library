// Which pair is on screen, the pages it comes from, and what is said of it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/duplicates_header.dart';

import 'duplicates_harness.dart';

void main() {
  _pairTests();
  _pageTests();
  _failedPageTests();
  _filterTests();
  _countTests();
  _unreachableTests();
  _droppedConnectionTests();
}

void _pairTests() {
  test('a pair is shown with the words for its match, and each fact of a copy '
      'with whether it differs', () async {
    // 09:30 on 1 March in UTC, and still 28 February where the listener is.
    const added = 1772328600;
    final h = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([
        dupPair(
          'z1',
          'b2',
          band: 'strong',
          trackA: dupTrack('z1', title: 'Ember', addedAt: added - 7200),
          trackB: dupTrack(
            'b2',
            title: ' ',
            artist: null,
            album: null,
            codec: 'mp3',
            bitrateKbps: 320,
            addedAt: added - 7200,
            masterPresent: null,
          ),
        ),
      ]),
    );
    final pair = h.state.pair!;
    expect(pair.id, 'z1|b2');
    expect(pair.badge, 'Very likely same recording');
    expect((pair.a.id, pair.a.title, pair.a.artist), ('z1', 'Ember', 'Band'));
    expect(
      (pair.b.title, pair.b.artist, pair.b.fileProblem),
      ('Unknown track', 'Unknown artist', 'File status unknown'),
    );
    expect(pair.a.fileProblem, isNull);
    List<(String, String, bool)> factsOf(DuplicateCopy copy) => [
      for (final fact in copy.facts) (fact.label, fact.value, fact.isDifferent),
    ];
    expect(factsOf(pair.a), [
      ('Format', 'FLAC', true),
      ('Bitrate', '900 kbps', true),
      ('Sample rate', '44.1 kHz', false),
      ('Duration', '3:05', false),
      ('Album', 'Album', false),
      ('Added', '28 Feb 2026', false),
    ]);
    expect(factsOf(pair.b), [
      ('Format', 'MP3', true),
      ('Bitrate', '320 kbps', true),
      ('Sample rate', '44.1 kHz', false),
      ('Duration', '3:05', false),
      ('Album', 'Unknown', false),
      ('Added', '28 Feb 2026', false),
    ]);
    expect(
      h.state.header,
      const DuplicatesHeader(scanLine: 'Checked 10 of 10 tracks'),
    );
    expect(h.state.summed, 'z 1 of 1, 0 dismissed');
  });
}

void _pageTests() {
  test('Next and Previous go through the pairs, and Next reads a further page '
      'when it needs one', () async {
    final h = await DuplicatesHarness.opened();
    expect(h.state.summed, 'm 1 of 5, 0 dismissed');
    expect((h.state.canGoPrevious, h.state.canGoNext), (false, true));
    h.commands
      ..pressPrevious()
      ..pressNext();
    expect(h.state.summed, 'f 2 of 5, 0 dismissed');
    expect(h.lists, ['listDuplicates open null']);

    h.commands.pressNext();
    expect(h.state.summed, 'f 2 of 5, 0 dismissed');
    expect(h.state.moreStatus, const LoadingStatus());
    await h.showsSummed('x 3 of 5, 0 dismissed');
    expect(h.lists.skip(1), ['listDuplicates open f1|f2']);

    await h.goTo('a');
    expect(h.state.summed, 'a 5 of 5, 0 dismissed');
    expect((h.state.canGoPrevious, h.state.canGoNext), (true, false));
    h.commands
      ..pressNext()
      ..pressPrevious();
    expect(h.state.summed, 'c 4 of 5, 0 dismissed');
    expect(h.lists, hasLength(3));
  });

  test('Next is ignored while a page loads, and the page stays where Previous '
      'took it meanwhile', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.held.add(DuplicatesCall.list);
    h.commands.pressNext();
    expect(h.state.canGoNext, isFalse);
    h.commands
      ..pressNext()
      ..pressNext();
    await h.release(DuplicatesCall.list);
    expect(h.state.letter, 'x');
    expect(h.lists, hasLength(2));

    h.commands
      ..pressNext()
      ..pressNext()
      ..pressPrevious();
    await h.release(DuplicatesCall.list);
    expect(h.state.letter, 'x');
    expect(h.lists, hasLength(3));
  });
}

void _failedPageTests() {
  Future<DuplicatesHarness> failed() async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.errors[DuplicatesCall.list] = apiError(500, 'boom');
    h.commands.pressNext();
    await h.shows((state) => state.moreStatus is ErrorStatus);
    return h;
  }

  test('a further page that failed keeps the pair, and Try again asks for that '
      'page', () async {
    final h = await failed();
    expect(h.state.summed, 'f 2 of 5, 0 dismissed');
    expect(h.state.status, const ReadyStatus());
    expect(
      h.state.moreStatus,
      const ErrorStatus(message: "Couldn't load more pairs.", canRetry: true),
    );

    h.server.errors.clear();
    h.commands.retry();
    expect(h.state.moreStatus, const LoadingStatus());
    await h.showsSummed('x 3 of 5, 0 dismissed');
    expect(h.state.moreStatus, const ReadyStatus());
    expect(h.lists.skip(1), [
      'listDuplicates open f1|f2',
      'listDuplicates open f1|f2',
    ]);
    h.commands.retry();
    expect(h.lists, hasLength(3));
  });

  test('it is asked for again on reconnect, and Try again shows only where it '
      'can help', () async {
    final h = await failed();
    bool canRetry() => (h.state.moreStatus as ErrorStatus).canRetry;
    h.blocked = ServerBlockedReason.differentServer;
    expect(canRetry(), isFalse);
    h.blocked = ServerBlockedReason.none;
    expect(canRetry(), isTrue);
    h.goOffline();
    expect(canRetry(), isFalse);
    h.commands.retry();
    expect(h.lists, hasLength(2));

    h.server.errors.clear();
    h.goOnline();
    await h.showsSummed('x 3 of 5, 0 dismissed');
    expect(h.lists.skip(2), ['listDuplicates open f1|f2']);
  });

  test('a page refused as not connected is read as soon as the server is '
      'verified', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.bindingVerified = false;
    h.commands.pressNext();
    await h.shows((state) => state.moreStatus is ErrorStatus);
    expect(h.state.moreError, 'Possible duplicates needs a connection');
    h.server.bindingVerified = true;
    await h.showsSummed('x 3 of 5, 0 dismissed');
  });
}

void _filterTests() {
  FakeDuplicatesServer mixed() => FakeDuplicatesServer([
    ...fivePairs(),
    dupPair('k1', 'k2', band: 'possible', score: 0.5, status: 'dismissed'),
    dupPair('d1', 'd2', band: 'possible', score: 0.4, status: 'dismissed'),
  ]);

  test('setFilter starts from the first page of the other list', () async {
    final h = await DuplicatesHarness.opened(server: mixed());
    await h.goTo('x');
    h.commands.setFilter(DuplicatePairStatus.dismissed);
    expect(h.state.summed, '- - of 2, 5 open');
    expect(h.state.status, const LoadingStatus());
    await h.showsSummed('k 1 of 2, 5 open');

    h.commands.setFilter(DuplicatePairStatus.open);
    await h.showsSummed('m 1 of 5, 2 dismissed');
    expect(h.lists.skip(2), [
      'listDuplicates dismissed null',
      'listDuplicates open null',
    ]);
    h.commands
      ..pressNext()
      ..setFilter(DuplicatePairStatus.open);
    expect(h.state.letter, 'f');
    expect(h.lists, hasLength(4));
  });

  test('a late answer for the list that was left is dropped', () async {
    final h = await DuplicatesHarness.opened(server: mixed());
    await h.goTo('f');
    h.server.held.add(DuplicatesCall.list);
    h.commands
      ..pressNext()
      ..setFilter(DuplicatePairStatus.dismissed);
    await h.release(DuplicatesCall.list);
    expect(h.state.summed, '- - of 2, 5 open');
    await h.release(DuplicatesCall.list);
    expect(h.state.summed, 'k 1 of 2, 5 open');
  });

  test('each list says when it is empty', () async {
    final h = DuplicatesHarness(server: FakeDuplicatesServer([]));
    await h.open();
    await h.shows((state) => state.status is EmptyStatus);
    expect(h.state.status, const EmptyStatus(message: 'No pairs to review'));
    h.commands.setFilter(DuplicatePairStatus.dismissed);
    await h.shows((state) => state.status is EmptyStatus);
    expect(h.state.status, const EmptyStatus(message: 'No dismissed pairs'));
    expect(h.state.canDecide, isFalse);
  });
}

void _countTests() {
  test('a count the server does not know is unknown, never 0, also after a '
      'pair was set aside', () async {
    final server = FakeDuplicatesServer(fivePairs())
      ..summary = dupSummary(open: null, dismissed: 3);
    final h = await DuplicatesHarness.opened(server: server);
    expect(h.state.summed, 'm 1 of ?, 3 dismissed');
    h.setAside();
    expect(h.state.summed, 'f 1 of ?, 4 dismissed');
  });

  test('without a summary the pairs are there and their number is not '
      'known; Try again reads it', () async {
    final h = DuplicatesHarness();
    h.server.errors[DuplicatesCall.summary] = apiError(500, 'boom');
    await h.open();
    await h.shows(
      (state) =>
          state.status is ReadyStatus && state.summaryStatus is ErrorStatus,
    );
    expect(h.state.summed, 'm 1 of ?, ? dismissed');
    expect(
      h.state.summaryStatus,
      const ErrorStatus(
        message: "Couldn't load the scan status.",
        canRetry: true,
      ),
    );
    h.server.errors.clear();
    h.commands.retry();
    await h.showsSummed('m 1 of 5, 0 dismissed');
    expect(h.lists, hasLength(1));
  });
}

void _unreachableTests() {
  test('opened offline the page needs a connection and asks for nothing, and '
      'is read once there is one', () async {
    final h = DuplicatesHarness(isOffline: true);
    await h.open();
    const needsConnection = ErrorStatus(
      message: 'Possible duplicates needs a connection',
      canRetry: false,
    );
    expect(h.state.status, needsConnection);
    expect(h.state.summaryStatus, needsConnection);
    expect(h.state.canRefresh, isFalse);
    expect((h.lists.length, h.summaries), (0, 0));
    h.goOnline();
    await h.showsSummed('m 1 of 5, 0 dismissed');
    expect(h.state.canRefresh, isTrue);
  });

  test('a first page that failed can be tried again', () async {
    final h = DuplicatesHarness();
    h.server.errors[DuplicatesCall.list] = apiError(500, 'boom');
    await h.open();
    await h.shows((state) => state.status is ErrorStatus);
    expect(
      h.state.status,
      const ErrorStatus(
        message: "Couldn't load possible duplicates.",
        canRetry: true,
      ),
    );
    h.server.errors.clear();
    h.commands.retry();
    expect(h.state.status, const LoadingStatus());
    await h.shows((state) => state.letter == 'm');
  });
}

void _droppedConnectionTests() => group('a read that the network dropped', () {
  NetworkException dropped() => NetworkException('down', attemptsMade: 1);

  test('the first read needs a connection, is not asked again meanwhile, and '
      'is read once the app is online again', () async {
    final h = DuplicatesHarness();
    h.server.errors.addAll({
      DuplicatesCall.list: dropped(),
      DuplicatesCall.summary: dropped(),
    });
    await h.open();
    await h.shows(
      (state) =>
          state.status is ErrorStatus && state.summaryStatus is ErrorStatus,
    );
    const needsConnection = ErrorStatus(
      message: 'Possible duplicates needs a connection',
      canRetry: true,
    );
    expect(h.state.status, needsConnection);
    expect(h.state.summaryStatus, needsConnection);
    await pumpEventQueue();
    expect((h.lists.length, h.summaries), (1, 1));

    h.goOffline();
    await h.shows((state) => state.isOffline);
    h.server.errors.clear();
    h.goOnline();
    await h.showsSummed('m 1 of 5, 0 dismissed');
  });

  test('a further page is read again with the next verdict on the '
      'server', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.errors[DuplicatesCall.list] = dropped();
    h.commands.pressNext();
    await h.shows((state) => state.moreStatus is ErrorStatus);
    expect(h.state.moreError, 'Possible duplicates needs a connection');

    h.server.errors.clear();
    // The summary that a sync reads is refused, and waits for the verdict.
    h.server.bindingVerified = false;
    h.runSync();
    expect(h.lists, hasLength(2));
    h.server.bindingVerified = true;
    await h.showsSummed('x 3 of 5, 0 dismissed');
  });

  test('a scan status is read again with the next verdict on the '
      'server', () async {
    final h = DuplicatesHarness();
    h.server.errors[DuplicatesCall.summary] = dropped();
    await h.open();
    await h.shows(
      (state) =>
          state.status is ReadyStatus && state.summaryStatus is ErrorStatus,
    );
    await h.goTo('f');

    h.server.errors.clear();
    // The refused page waits for the verdict.
    h.server.bindingVerified = false;
    h.commands.pressNext();
    await h.shows((state) => state.moreStatus is ErrorStatus);
    h.server.bindingVerified = true;
    await h.showsSummed('x 3 of 5, 0 dismissed');
  });
});

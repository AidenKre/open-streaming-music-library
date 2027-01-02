// What the sheet of the edits that need the person shows as they come and go.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_issues.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/test_container.dart';
import 'edit_issues_harness.dart';

void main() {
  _listTests();
  _readTests();
  _mergeTests();
}

const _question = MergeQuestion(
  entryId: 5,
  name: 'The Band',
  trackCount: 4,
  renamed: ArtistScope(artistId: 7),
  newName: 'Nonet',
  question: 'Another artist is now called Nonet. Renaming would merge the two.',
);

void _mergeTests() {
  test('what a merge does is loading, cannot be read and can be read again, '
      'or is not needed when nobody has the name', () async {
    var reads = 0;
    final first = Completer<ArtistMergePreview?>();
    final container = testContainer(
      overrides: [
        editIssuesProvider.overrideWith((ref) => Stream.value([_question])),
        queuedMergeProvider.overrideWith(
          (ref, question) => ++reads == 1 ? first.future : null,
        ),
      ],
    );
    EditIssuesState state() => container.read(editIssuesStateProvider);
    EditIssuesCommands commands() => container.read(editIssuesCommandsProvider);
    container.listen(editIssuesStateProvider, (_, _) {});
    await turnsUntil(() => state().asked != null, reason: 'the question');
    expect(state().merge, const MergeLoading());

    first.completeError(StateError('disk'));
    await turnsUntil(() => state().merge is MergeUnread, reason: 'the error');
    await pumpEventQueue();
    expect(reads, 1, reason: 'only the person asks again');

    commands().pressReadMergeAgain();
    await turnsUntil(() => state().merge is MergeNotNeeded, reason: 'no one');
    expect(reads, 2);
  });
}

void _listTests() {
  test('an edit that is answered elsewhere leaves the list, and the last one '
      'is then a question of its own', () async {
    final h = await EditIssuesHarness.create();
    await h.conflictOnTrack();
    await h.app.editTrack('c', {'title': 'Twilight'});
    h.server.change('c', {'genre': 'Theirs'});
    await h.app.outbox.flush();
    await h.open(count: 2);
    expect(h.state.asked, isNull);
    final gone = h.issueNamed('Midday');

    await h.app.outbox.resolveKeepMine(gone.entryId);
    await h.shows((state) => state.issues.length == 1, 'one edit');
    expect(h.state.asked, h.issueNamed('Twilight'));

    // Its buttons may still be on the screen.
    h.commands.pressTakeServer(gone.entryId);
    await pumpEventQueue();
    expect(h.state.asked?.name, 'Twilight');

    await h.app.outbox.resolveTakeServer(h.state.asked!.entryId);
    await h.isDone();
  });
}

const _rejected = RejectedEdit(
  entryId: 4,
  name: 'Tidewater',
  artist: 'Mira Velde',
  trackCount: null,
  reason: 'Locked.',
);

void _readTests() {
  test('edits that cannot be read are an error, and Try again reads them '
      'again', () async {
    var isFailing = true;
    final reads = StreamController<List<EditIssue>>();
    addTearDown(reads.close);
    final container = testContainer(
      overrides: [
        editIssuesProvider.overrideWith(
          (ref) => isFailing ? Stream.error(StateError('disk')) : reads.stream,
        ),
      ],
    );
    EditIssuesState state() => container.read(editIssuesStateProvider);
    container.listen(editIssuesStateProvider, (_, _) {});
    expect(state().status, const LoadingStatus());
    await turnsUntil(() => state().status is ErrorStatus, reason: 'the error');
    expect(
      state().status,
      const ErrorStatus(message: "Couldn't load your edits.", canRetry: true),
    );

    isFailing = false;
    container.read(editIssuesCommandsProvider).retry();
    reads.add(const [_rejected]);
    await turnsUntil(() => state().status is ReadyStatus, reason: 'the edits');
    expect(state().issues, const [_rejected]);
  });
}

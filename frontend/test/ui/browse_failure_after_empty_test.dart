// A page of one list that was read as empty and then cannot be read again says
// that the read failed, and never that there is nothing.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/tracks_page.dart';

import '../helpers/server_binding.dart' show seedTestBinding;
import '../helpers/test_database.dart';
import 'browse_harness.dart';
import 'fake_track_selection_controls.dart';

const _failed = "Couldn't load your library.";

/// The tracks window answers what the test puts into [answers].
class _DrivenRepo extends BrowseRepository {
  _DrivenRepo(super.db);

  final answers = StreamController<List<TrackUI>>.broadcast();

  Future<void> close() => answers.close();

  @override
  Stream<List<TrackUI>> watchTracks({
    AlbumScope? album,
    int? limit,
    bool downloadedOnly = false,
  }) => answers.stream;
}

const _first = TrackUI(
  uuidId: 't1',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  title: 'First',
  duration: 60,
  bitrateKbps: 320,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

void main() {
  late AppDatabase db;
  late BrowseHarness h;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    h = await BrowseHarness.create(db);
  });

  tearDown(() async {
    await h.dispose();
    await db.close();
  });

  final selection = FakeTrackSelectionControls();
  tearDownAll(selection.dispose);
  for (final (name, page, offline, empty) in [
    (
      'the Downloaded page',
      const DownloadedTracksPage(),
      false,
      'No downloaded tracks yet.',
    ),
    (
      'Tracks with the chip on',
      const TracksPage(),
      true,
      'No downloaded tracks yet.',
    ),
    (
      'Tracks in selection mode',
      TracksPage(selection: selection),
      false,
      'Your library is empty.',
    ),
  ]) {
    testWidgets('$name shows the failure of a read after an empty one, and is '
        'loading right after Retry', (tester) async {
      await tester.runAsync(() => seedTestBinding(db, reconciled: true));
      final repo = _DrivenRepo(db);
      addTearDown(repo.close);
      await tester.pumpWidget(
        h.wrap(
          Scaffold(body: page),
          offline: offline,
          repository: repo,
        ),
      );
      await tester.pump();
      repo.answers.add(const []);
      await tester.pumpAndSettle();
      expect(find.text(empty), findsOneWidget);

      repo.answers.addError(StateError('disk I/O error'));
      await tester.pumpAndSettle();
      expect(find.text(_failed), findsOneWidget);
      expect(find.text(empty), findsNothing);

      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pump();
      expect(find.text(empty), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      repo.answers.add(const [_first]);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      await teardownTree(tester);
    });
  }
}

// How Manage library is reached, and where server deletion can NOT be
// reached.
//  * Settings -> Library tools -> Manage library: a row contributed to the
//    Library tools section through the registry (no SettingsPage edit) that
//    opens SessionDestination.manageLibrary. Available when the
//    `library_tools` block is present.
//  * Server deletion is offered on Manage library and Possible duplicates,
//    never in a player menu: two greps over lib/ show that only the files
//    allowed below name the deletion jobs, their API or the review sheet, or
//    say that something is deleted from the server.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/ui/manage_library/manage_library_controller.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings/settings_registry.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/lib_sources.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import '../shell/destination_switch_harness.dart' show pageOf;
import 'fake_manage_library_controls.dart';

SettingsRow _manageRow(ProviderContainer c) => c
    .read(settingsSectionsProvider)
    .singleWhere((s) => s.id == 'library_tools')
    .rows
    .singleWhere((r) => r.isAvailable == libraryToolsAdvertisedProvider);

void main() {
  group('the Library tools row', () {
    test('is contributed to Library tools and is available exactly when the '
        'server advertises library_tools', () {
      for (final advertised in [true, false]) {
        final c = ProviderContainer(
          overrides: [
            libraryToolsAdvertisedProvider.overrideWithValue(advertised),
          ],
        );
        final row = _manageRow(c);
        expect(c.read(row.isAvailable!), advertised);
        c.dispose();
      }
    });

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

    testWidgets('opens SessionDestination.manageLibrary', (tester) async {
      final fake = FakeManageLibraryControls();
      final c = ProviderContainer();
      final row = _manageRow(c);
      c.dispose();
      await tester.pumpWidget(
        h.wrap(
          signedInApp(
            root: Scaffold(body: Builder(builder: row.build)),
          ),
          overrides: [
            sessionControlsProvider.overrideWithValue(FakeSessionControls()),
            manageLibraryControllerFactoryProvider.overrideWithValue(
              () => fake,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage library'));
      await tester.pumpAndSettle();
      expect(find.byType(ManageLibraryPage), findsOneWidget);
      expect(isAboveFrame(tester, find.byType(ManageLibraryPage)), isTrue);
      await teardownTree(tester);
    });
  });

  test('the destination builds the Manage library page', () {
    expect(pageOf(const OpenManageLibrary()), isA<ManageLibraryPage>());
  });

  group('no server delete anywhere else (grep)', () {
    // The only homes of server deletion: its model, its API, the deletion
    // review, the Manage library page, and Possible duplicates' "Delete this
    // copy" (which opens the same single-track review).
    bool allowed(String path) =>
        path.startsWith('lib/services/deletion/') ||
        path == 'lib/api/library_tools_api.dart' ||
        path.startsWith('lib/features/deletion_review/') ||
        path.startsWith('lib/features/manage_library/') ||
        path.startsWith('lib/ui/manage_library/') ||
        path.startsWith('lib/ui/duplicates/') ||
        path.startsWith('lib/features/duplicates/') ||
        // It asks which deletion jobs are unfinished and sends no delete.
        path == 'lib/services/uploads/upload_manager.dart' ||
        // The made-up server of the scripted runs: it reaches no real one.
        path == 'lib/scenarios/fakes/deletion_fakes.dart';

    final dartFiles = libSources();

    test('only the allowed files reach the delete-jobs model, its API or '
        'the review sheet', () {
      final symbols = RegExp(
        r'deleteJobsManagerProvider|DeleteJobsManager\b|libraryToolsApiProvider|'
        r'DeletionReviewControls|showDeletionReview|createJob\(|'
        r'deletion_review_sheet\.dart|delete_jobs_manager\.dart',
      );
      final offenders = [
        for (final f in dartFiles.entries)
          if (!allowed('lib/${f.key}') && symbols.hasMatch(f.value))
            'lib/${f.key}',
      ];
      expect(offenders, isEmpty);
    });

    test('no other file says it deletes from the server', () {
      final words = RegExp(
        r'from the server permanently|Delete from server'
        r'|delete from the server',
        caseSensitive: false,
      );
      final offenders = [
        for (final f in dartFiles.entries)
          if (!allowed('lib/${f.key}') && words.hasMatch(f.value))
            'lib/${f.key}',
      ];
      expect(offenders, isEmpty);
    });
  });
}

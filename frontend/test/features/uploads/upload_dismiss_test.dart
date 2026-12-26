import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/short_timers.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../ui/fake_uploads_controls.dart' show FakeUploadManager;

void main() {
  _dismissTests();
}

/// The page and the notifications of one start of the app on [db].
class _Start {
  _Start(AppDatabase db, {Future<SharedPreferences>? kept})
    : _container = ActivityFakes().container(
        uploads: [
          databaseProvider.overrideWithValue(db),
          if (kept != null)
            sharedPreferencesProvider.overrideWith((ref) => kept),
          uploadManagerProvider.overrideWithValue(FakeUploadManager()),
          streamsUnavailableNowProvider.overrideWithValue(false),
          uploadsFeatureProvider.overrideWith(
            (ref) async => const AdvertisedFeature(
              UploadsFeature(
                version: 1,
                limits: UploadLimits(maxFilesPerBatch: 7),
              ),
              fromCache: false,
            ),
          ),
        ],
      ) {
    _container
      ..listen(uploadRunsStateProvider, (_, _) {})
      ..listen(uploadsNoticeProvider, (_, _) {})
      ..listen(activityFeedProvider, (_, _) {});
  }

  final ProviderContainer _container;

  UploadRunsCommands get commands =>
      _container.read(uploadRunsCommandsProvider);

  List<String> get entries => [
    for (final run in _container.read(uploadRunsStateProvider).runs) run.id,
  ];

  List<String> get dismissible => [
    for (final run in _container.read(uploadRunsStateProvider).runs)
      if (run.offersDismiss) run.id,
  ];

  /// The uploads that a notification or a banner names, by their ids.
  List<String> get notices => [
    for (final item in _container.read(activityFeedProvider))
      if (item.id.startsWith('upload:')) item.id.substring('upload:'.length),
  ]..sort();

  Future<void> shows(List<String> runs) => turnsUntil(
    () => '$entries' == '$runs' && '$notices' == '$runs',
    reason: '$runs, not $entries with the notices $notices',
  );

  Future<String> notice() async {
    await turnsUntil(
      () => _container.read(uploadsNoticeProvider) != null,
      reason: 'a notice',
    );
    return _container.read(uploadsNoticeProvider)!.title;
  }
}

/// Two uploads that ended over the storage limit, and one that still sends
/// the files the server took.
Future<AppDatabase> _uploads() async {
  final db = testDatabase();
  final token = await seedTestBinding(db);
  for (final (i, (run, state)) in const [
    ('sends', 'sending'),
    ('kept', 'stopped_at_limit'),
    ('ended', 'stopped_at_limit'),
  ].indexed) {
    await seedUploadRun(
      db,
      runId: run,
      bindingToken: token,
      state: state,
      createdAt: i,
      filesFound: 5,
      filesPrepared: 5,
      notSentLimit: 4,
    );
    await db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: 'file-of-$run',
            batchUuid: 'batch-of-$run',
            selectionIndex: 0,
            displayName: 'song.flac',
            lastState: run == 'sends' ? 'transferring' : 'imported',
            runId: Value(run),
            localBindingId: token,
            createdAt: i,
            updatedAt: i,
          ),
        );
  }
  return db;
}

void _dismissTests() {
  test(
    'after Dismiss the entry and the notification of an upload that ended '
    'over the storage limit are gone, also after a restart; one that still '
    'sends cannot be dismissed',
    withoutShortWaits(() async {
      SharedPreferences.setMockInitialValues({});
      final db = await _uploads();
      final first = _Start(db);
      await first.shows(['ended', 'kept', 'sends']);
      first.commands
        ..pressDismissRun('sends')
        ..pressDismissRun('ended');
      await first.shows(['kept', 'sends']);

      final read = Completer<SharedPreferences>();
      final restarted = _Start(db, kept: read.future);
      await turnsUntil(
        () => '${restarted.entries}' == '[sends]',
        reason: 'no upload that may have been dismissed',
      );
      read.complete(SharedPreferences.getInstance());
      await restarted.shows(['kept', 'sends']);
      restarted.commands.pressDismissRun('kept');
      await restarted.shows(['sends']);
      await _Start(db).shows(['sends']);
    }),
  );

  test(
    'an upload with files to review cannot be dismissed until none is left',
    withoutShortWaits(() async {
      SharedPreferences.setMockInitialValues({});
      final db = await _uploads();
      Future<void> setState(String state) =>
          (db.update(db.uploadIntents)
                ..where((file) => file.itemUuid.equals('file-of-ended')))
              .write(UploadIntentsCompanion(lastState: Value(state)));
      await setState('review_ready');
      final start = _Start(db);
      await turnsUntil(
        () => '${start.dismissible}' == '[kept]',
        reason: 'only the other upload can be dismissed',
      );
      start.commands
        ..pressDismissRun('ended')
        ..pressDismissRun('kept');
      await turnsUntil(
        () => '${start.entries}' == '[ended, sends]',
        reason: 'only the other upload is gone',
      );

      await setState('imported');
      await turnsUntil(
        () => '${start.dismissible}' == '[ended]',
        reason: 'the upload can be dismissed',
      );
    }),
  );

  test(
    'an upload whose dismissal could not be kept stays, and the page says '
    'so',
    withoutShortWaits(() async {
      final start = _Start(
        await _uploads(),
        kept: Future.value(_FullPreferences()),
      );
      await start.shows(['ended', 'kept', 'sends']);
      start.commands.pressDismissRun('ended');
      expect(await start.notice(), 'Something went wrong. Try again.');
      expect(start.entries, ['ended', 'kept', 'sends']);
    }),
  );
}

/// A device that keeps nothing.
class _FullPreferences extends Fake implements SharedPreferences {
  @override
  List<String>? getStringList(String key) => null;

  @override
  Future<bool> setStringList(String key, List<String> value) async => false;
}

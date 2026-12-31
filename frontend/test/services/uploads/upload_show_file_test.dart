// Which rows of the Uploads list offer to show their file in its folder.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart' show itemJson;
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_state_chips.dart';

bool _offers(
  String state, {
  String? errorCode,
  String? sourcePath = '/music/song.flac',
  bool hasFileManager = true,
  bool waitsForFolder = false,
}) => offersShowFile(
  .of(state),
  errorCode,
  sourcePath: sourcePath,
  hasFileManager: hasFileManager,
  waitsForFolder: waitsForFolder,
);

Set<String> _statesOffering({
  String? errorCode,
  String? sourcePath = '/music/song.flac',
  bool hasFileManager = true,
  bool waitsForFolder = false,
}) => {
  for (final state in [...chipOfState.keys, 'teleporting'])
    if (_offers(
      state,
      errorCode: errorCode,
      sourcePath: sourcePath,
      hasFileManager: hasFileManager,
      waitsForFolder: waitsForFolder,
    ))
      state,
};

Future<(UploadIntentStore, AppDatabase, String)> _signedInStore() async {
  final db = testDatabase();
  final token = await seedTestBinding(db, reconciled: true);
  final store = UploadIntentStore(
    db: db,
    binding: ServerBindingRepository(db),
    clock: FakeClock(),
  );
  return (store, db, token);
}

void main() {
  _stateTests();
  _locationTests();
}

void _stateTests() {
  test('every state under the Failed chip offers it, and no other', () {
    expect(_statesOffering(), {
      for (final MapEntry(key: state, value: chip) in chipOfState.entries)
        if (chip == UploadFilter.failed) state,
    });
  });

  test('a review the server will refuse again offers it as well', () {
    expect(_statesOffering(errorCode: 'upload_library_changed'), {
      'failed',
      'rejected',
      'source_changed',
      'needs_reselect',
      'review_ready',
      'expired',
    });
  });

  test('a file waiting for its folder is not a failed one', () {
    expect(_statesOffering(waitsForFolder: true), {
      'failed',
      'rejected',
      'source_changed',
      'expired',
    });
  });

  test('the rows of files picked here that offer it are the rows the Failed '
      'chip lists', () async {
    final (store, db, token) = await _signedInStore();
    for (final (run, state) in [
      ('waits', 'needs_folder'),
      ('sends', 'sending'),
    ]) {
      await seedUploadRun(db, runId: run, bindingToken: token, state: state);
    }
    for (final state in [...chipOfState.keys, 'teleporting']) {
      for (final run in [null, 'waits', 'sends']) {
        for (final code in {
          null,
          uploadTooLargeCode,
          ...serverRefusedReviewCodes,
          ...storageCodes,
          'probe_timeout',
        }) {
          final item = '$state $run $code';
          await store.insertAll(token, [
            newIntent(item, batch: 'b-$run', runId: run),
          ], state: .of(state));
          await store.update(token, [item], lastErrorCode: Value(code));
        }
      }
    }

    final failed = await store.page(
      token,
      offset: 0,
      limit: 1000,
      filter: UploadFilter.failed,
    );
    expect(
      {
        for (final row in await store.forBinding(token))
          if (_offers(
            row.lastState,
            errorCode: row.lastErrorCode,
            sourcePath: row.sourcePath,
            waitsForFolder: row.runId == 'waits',
          ))
            row.itemUuid,
      },
      {for (final row in failed) row.itemUuid},
    );
  });
}

void _locationTests() {
  test('a failed row offers it only with a location and a file manager', () {
    expect(_offers('failed'), isTrue);
    expect(_statesOffering(hasFileManager: false), isEmpty);
    expect(_statesOffering(sourcePath: null), isEmpty);
    expect(_statesOffering(sourcePath: ''), isEmpty);
  });

  test('a failed file of another device does not offer it, one picked here '
      'does', () async {
    final (store, _, token) = await _signedInStore();
    await store.insertAll(token, [newIntent('picked-here')], state: .failed);
    await store.adoptListedItems(token, [
      UploadItem.fromJson(itemJson('elsewhere', state: 'failed')),
    ]);

    expect(
      {
        for (final row in await store.forBinding(token))
          row.itemUuid: _offers(
            row.lastState,
            errorCode: row.lastErrorCode,
            sourcePath: row.sourcePath,
          ),
      },
      {'picked-here': true, 'elsewhere': false},
    );
  });
}

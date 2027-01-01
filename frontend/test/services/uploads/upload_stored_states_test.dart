// The rows an earlier version of the app stored are read as before, a state
// that this version does not know included: the row keeps its name.
import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart' show itemJson;
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart' show ListedNow, seedUploadRun;
import '../../helpers/upload_state_chips.dart';

late AppDatabase _db;
late UploadIntentStore _store;
late String _token;

/// One stored row, item `i-<state>`.
Future<void> _row(
  String state, {
  String? item,
  String batch = 'b-1',
  String? code,
  String? run,
}) => _db
    .into(_db.uploadIntents)
    .insert(
      UploadIntentsCompanion.insert(
        itemUuid: item ?? 'i-$state',
        batchUuid: batch,
        selectionIndex: 0,
        displayName: 'song.flac',
        lastState: state,
        localBindingId: _token,
        createdAt: 1,
        updatedAt: 1,
        lastErrorCode: Value(code),
        runId: Value(run),
      ),
    );

Future<String> _storedState(String item) async =>
    (await _db
            .customSelect(
              'SELECT last_state FROM upload_intents WHERE item_uuid = ?',
              variables: [Variable<String>(item)],
            )
            .getSingle())
        .read<String>('last_state');

UploadItem _item(String uuid, String state) =>
    UploadItem.fromJson(itemJson(uuid, state: state));

void main() {
  setUp(() async {
    _db = testDatabase();
    _token = await seedTestBinding(_db, reconciled: true);
    _store = UploadIntentStore(
      db: _db,
      binding: ServerBindingRepository(_db),
      clock: FakeClock(),
    );
  });
  _rowTests();
  _countTests();
  _serverStateTests();
}

void _rowTests() {
  test('a stored row of each state has that state, and one of a state that is '
      'not known still says its name', () async {
    for (final state in [...chipOfState.keys, 'teleporting']) {
      await _row(state);
    }
    for (final name in chipOfState.keys) {
      final row = (await _store.find(_token, 'i-$name'))!;
      expect((row.state.wireName, row.lastState), (name, name));
    }
    final other = (await _store.find(_token, 'i-teleporting'))!;
    expect(other.state, UploadItemState.unknown);
    expect(other.lastState, 'teleporting');
  });
}

void _countTests() {
  test('stored rows are counted by what they wait for, and those of two '
      'states that are not known together', () async {
    await seedUploadRun(
      _db,
      runId: 'r-1',
      bindingToken: _token,
      state: 'needs_folder',
      kind: 'folder',
    );
    await _row('imported', item: 'a');
    await _row('teleporting', item: 'b');
    await _row('dreaming', item: 'c');
    await _row('review_ready', item: 'd');
    await _row('review_ready', item: 'e', code: 'upload_library_changed');
    await _row('allocated', item: 'f', batch: 'b-2', run: 'r-1');
    await _row('needs_reselect', item: 'g', batch: 'b-2', run: 'r-1');
    await _row('on_other_device', item: 'h', batch: 'b-3');
    await _row('on_other_device', item: 'i', batch: 'b-4');
    await _row('on_other_device', item: 'j', batch: 'b-4');

    final counts = await _store.watchTopLevelCounts(_token).first;
    expect(counts, {
      const SameStateUploads(UploadItemState.imported): 1,
      const SameStateUploads(UploadItemState.unknown): 2,
      const SameStateUploads(UploadItemState.reviewReady): 1,
      const RefusedReviewUploads(): 1,
      const WaitingForFolderUploads(): 2,
      const OtherDeviceUploads('b-3'): 1,
      const OtherDeviceUploads('b-4'): 2,
    });
    final everyState = await _store.watchStateCounts(_token).first;
    expect(everyState, containsPair(UploadItemState.unknown, 2));
    expect(everyState, containsPair(UploadItemState.onOtherDevice, 3));

    // Each chip lists as many rows as it counts.
    for (final (chip, items) in [
      (UploadFilter.all, 'a b c d e f g h i j'),
      (UploadFilter.done, 'a'),
      (UploadFilter.toReview, 'd'),
      (UploadFilter.failed, 'e'),
      (UploadFilter.waiting, 'f g h i j'),
      (UploadFilter.uploading, ''),
    ]) {
      final page = await _store.page(
        _token,
        offset: 0,
        limit: 100,
        filter: chip,
      );
      final listed = [for (final row in page) row.itemUuid]..sort();
      expect(listed.join(' '), items, reason: chip.name);
      expect(
        UploadIntentStore.countUnder(counts, chip),
        listed.length,
        reason: chip.name,
      );
    }
  });
}

void _serverStateTests() {
  test('a state of the server that is not known is stored under its own '
      'name', () async {
    await _row('failed', item: 'a');
    await _store.takeListedNow(_token, [_item('a', 'teleporting')]);
    await _store.adoptListedItems(_token, [_item('b', 'dreaming')]);
    expect(await _storedState('a'), 'teleporting');
    expect(await _storedState('b'), 'dreaming');
    expect((await _store.find(_token, 'a'))!.state, UploadItemState.unknown);
    expect((await _store.find(_token, 'b'))!.state, UploadItemState.unknown);
  });
}

// The body that announces a batch: stored when its files were prepared, and
// built again from their rows after a kill.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/upload_manager_harness.dart';

const _shaOfC =
    '2e7d2c03a9507ae265ecf5b5356885a53393a2029d241394997265a1a25aefc6';
const _shaOfAaa =
    '9834876dcfb05cb167a5c24953eba58c4ac89b1adf57f28f2f9d09af107ee8f0';
const _shaOfBb =
    '3b64db95cb55c763391c707108489ae18b4112d783300de38e033b4c98c3deaf';

const _announcement =
    '{"batch_uuid":"u-1","auto_import":true,"items":['
    '{"item_uuid":"u-2","filename":"c.flac","byte_length":1,'
    '"sha256":"$_shaOfC"},'
    '{"item_uuid":"u-3","filename":"a.flac","byte_length":3,'
    '"sha256":"$_shaOfAaa"},'
    '{"item_uuid":"u-4","filename":"b.flac","byte_length":2,'
    '"sha256":"$_shaOfBb"}]}';

NewUploadIntent _picked(int index, String name, int length, String sha256) =>
    NewUploadIntent(
      itemUuid: 'u-${index + 2}',
      batchUuid: 'u-1',
      selectionIndex: index,
      displayName: name,
      descriptor: UploadSourceDescriptor(
        path: '/elsewhere/$name',
        length: length,
        sha256: sha256,
        mtimeMs: null,
      ),
    );

void main() {
  test('the announcement of three picked files is the same as stored, as '
      'built from the files before they have rows, and as built again from '
      'the rows, in any order', () async {
    final h = await UploadHarness.create();
    addTearDown(h.dispose);
    h.importWithoutReview = true;

    final added = await h.manager.addFiles([
      await h.file('c.flac', 'c'),
      await h.file('a.flac', 'aaa'),
      await h.file('b.flac', 'bb'),
    ]);

    final stored = await h.manager.submissions.find(added.batchUuids.single);
    expect(stored!.frozenBodyJson, _announcement);

    final run = (await h.runs.forBinding(h.token)).single;
    expect(
      allocationRequestOf(run, [
        _picked(2, 'b.flac', 2, _shaOfBb),
        _picked(0, 'c.flac', 1, _shaOfC),
        _picked(1, 'a.flac', 3, _shaOfAaa),
      ]).toFrozenJson(),
      _announcement,
    );
    final rows = await h.store.forBinding(h.token);
    expect(rows, hasLength(3));
    expect(
      allocationRequestOf(run, [rows[1], rows[2], rows[0]]).toFrozenJson(),
      _announcement,
    );
  });
}

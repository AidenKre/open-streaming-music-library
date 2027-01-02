// A file of an unpacked ZIP offers Review tags as any other item does, by
// its state.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/zip_children_load_all.dart';

void main() {
  test('a ready file of an archive, or one that needs a duplicate decision, '
      'offers Review tags; others do not', () async {
    final api = FakeUploadsApi();
    Map<String, dynamic> child(String uuid, String state) => {
      ...itemJson(uuid, state: state, filename: '$uuid.flac'),
      'parent_item_uuid': 'zip',
      'member_order_key': '$uuid.flac',
    };
    api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [
        child('c1', 'review_ready'),
        child('c2', 'validating'),
        child('c3', 'imported'),
        child('c4', 'duplicate_conflict'),
      ],
      'next_after': null,
    });

    final zip = await UploadZipChildren(api).loadAll('b-1', 'zip');

    expect(
      [for (final c in zip.children) c.offersReviewTags],
      [true, false, false, true],
    );
  });
}

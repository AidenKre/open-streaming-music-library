import 'package:frontend/services/uploads/upload_zip_children.dart';

extension ZipChildrenLoadAll on UploadZipChildren {
  /// Opens the list and reads every server page, as the tests of the whole
  /// list need it.
  Future<ZipChildren> loadAll(String batchUuid, String parentItemUuid) async {
    await open(batchUuid, parentItemUuid);
    while (hasMore) {
      await loadMore();
    }
    return snapshot;
  }
}

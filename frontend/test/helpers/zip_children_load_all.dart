import 'dart:async';

import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';

/// The reader of the files of the archive [item] in [batch].
UploadZipChildren zipReader(
  UploadsApi api, {
  String batch = 'b-1',
  String item = 'zip',
  Timer Function(Duration, void Function()) timer = Timer.new,
  void Function(ZipChildren snapshot)? onRefreshed,
}) => UploadZipChildren(
  api,
  batchUuid: batch,
  parentItemUuid: item,
  timer: timer,
  onRefreshed: onRefreshed,
);

extension ZipChildrenLoadAll on UploadZipChildren {
  /// Reads every server page, as the tests of the whole list need it.
  Future<ZipChildren> loadAll() async {
    await read();
    while (hasMore) {
      await loadMore();
    }
    return snapshot;
  }
}

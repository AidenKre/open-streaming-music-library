import 'package:frontend/api/gated_send.dart' show BindingWait;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';

/// How many files one page asks for: the server's maximum.
const uploadItemPageSize = 100;

/// The files of [batchUuid] on the server, page by page in its order. A page
/// is asked for once the one before it is dealt with. A cursor the server
/// gave before ends the reading as if there were no more pages.
Stream<List<UploadItem>> uploadItemPages(
  UploadsApi api,
  String batchUuid, {
  Future<void>? abortTrigger,
  BindingWait wait = BindingWait.untilVerified,
}) async* {
  final seenCursors = <String>{};
  String? after;
  do {
    final page = await api.listItems(
      batchUuid,
      after: after,
      limit: uploadItemPageSize,
      wait: wait,
      abortTrigger: abortTrigger,
    );
    yield page.items;
    after = page.nextAfter;
  } while (after != null && seenCursors.add(after));
}

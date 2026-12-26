part of 'database.dart';

/// What the person is still to be told of files that stayed unchanged.
mixin _UnchangedFileNoticeQueries on _$AppDatabase {
  /// The batches whose unchanged files the person has not been told of.
  Future<List<({String batchId, Set<String> unwritten, int stillToWrite})>>
  noticesToTell() async => [
    for (final notice in await select(unchangedFileNotices).get())
      (
        batchId: notice.batchId,
        unwritten: {
          for (final uuid in jsonDecode(notice.unwrittenJson) as List)
            uuid as String,
        },
        stillToWrite: notice.stillToWrite,
      ),
  ];

  Future<void> dropNotice(String batchId) => (delete(
    unchangedFileNotices,
  )..where((t) => t.batchId.equals(batchId))).go();
}

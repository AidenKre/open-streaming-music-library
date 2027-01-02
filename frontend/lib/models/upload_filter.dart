/// The state chips of the Uploads list. Every upload is under [all] and under
/// at most one of the others.
enum UploadFilter {
  all,

  /// Being sent, received, checked or imported.
  uploading,

  /// Not started: its turn has not come, it waits for its folder, or its
  /// bytes are on another device.
  waiting,

  /// Ready for review, or in need of a decision about a duplicate.
  toReview,

  /// Failed, refused, changed since it was picked, to be picked again, or
  /// expired, so to be added again.
  failed,

  /// Imported, already on the server, or an unpacked ZIP.
  done,
}

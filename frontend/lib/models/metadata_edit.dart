import 'package:frontend/models/app/value_equal.dart';

/// Where an edit is persisted. Mirrors the backend `write_mode`. `dbOnly`
/// updates the library DB; `dbAndMaster` also rewrites the file's tags on disk
/// (confirmation-gated) and may relocate it.
enum EditWriteMode {
  dbOnly,
  dbAndMaster;

  String get wire =>
      this == EditWriteMode.dbAndMaster ? 'db_and_master' : 'db_only';

  static EditWriteMode fromWire(String wire) =>
      values.firstWhere((mode) => mode.wire == wire, orElse: () => dbOnly);
}

/// [fields] of an edit as the server saves them: the date sets the year too, to
/// the four digits it starts with, and a year alone becomes the date.
Map<String, Object?> withYearAndDate(Map<String, Object?> fields) =>
    throw UnimplementedError();

/// A persistence-neutral, in-memory description of edits to a track's editable
/// fields. The cross-phase reuse unit: the Get Info form and the upload
/// review drive it, and the edit outbox (`EditOutbox`) queues and sends it —
/// none of which it knows about.
///
/// Crucially it distinguishes **"cleared"** (key present with a `null`/empty
/// value) from **"untouched"** (key absent) via a presence set, so a flush can
/// send only what the user actually changed and an explicit clear is not lost.
class MetadataEdit extends ValueEqual {
  /// Keys the user has touched, in stable insertion order.
  final Set<String> touched;

  /// The new value for each touched key (`null` means "clear this field").
  final Map<String, Object?> values;

  const MetadataEdit._(this.touched, this.values);

  const MetadataEdit.empty() : touched = const {}, values = const {};

  bool get isEmpty => touched.isEmpty;
  bool get isNotEmpty => touched.isNotEmpty;

  bool isTouched(String key) => touched.contains(key);

  /// The edited value for [key] if touched, else [current] (the stored value).
  Object? effective(String key, Object? current) =>
      touched.contains(key) ? values[key] : current;

  /// Returns a copy with [key] set to [value] (marks it touched). A `null`
  /// [value] records an explicit clear — still "touched".
  MetadataEdit set(String key, Object? value) {
    return MetadataEdit._({...touched, key}, {...values, key: value});
  }

  /// Returns a copy with [key] reverted to untouched (e.g. the user undoing
  /// a change).
  MetadataEdit clearTouched(String key) {
    if (!touched.contains(key)) return this;
    return MetadataEdit._({...touched}..remove(key), {...values}..remove(key));
  }

  /// The touched subset as a plain map — the payload a flush sends (`null`
  /// values included so a clear is transmitted).
  Map<String, Object?> toPayload() => {
    for (final key in touched) key: values[key],
  };

  @override
  List<Object?> get fields => [touched, values];
}

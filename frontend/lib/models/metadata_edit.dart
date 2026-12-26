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
/// the four digits it starts with, and a year alone becomes the date, in four
/// digits. Year 0 is no year.
Map<String, Object?> withYearAndDate(Map<String, Object?> fields) {
  if (fields.containsKey('date')) {
    return {...fields, 'year': _yearOf(fields['date'])};
  }
  if (!fields.containsKey('year')) return {...fields};
  final year = fields['year'] == 0 ? null : fields['year'];
  return {...fields, 'year': year, 'date': year == null ? null : _dateOf(year)};
}

/// The date that stands for [year] alone.
String _dateOf(Object year) => '$year'.padLeft(4, '0');

/// The year a date starts with; null when it has none, as with year 0000.
int? _yearOf(Object? date) {
  final digits = _leadingYear.firstMatch(date is String ? date : '')?.group(1);
  final year = digits == null ? null : int.parse(digits);
  return year == 0 ? null : year;
}

final _leadingYear = RegExp(r'^\s*(\d{4})');

/// The [earlier] fields of an edit with the [later] ones over them. A later
/// year or date takes the place of both.
Map<String, Object?> joinedFields(
  Map<String, Object?> earlier,
  Map<String, Object?> later,
) {
  final replaced = withYearAndDate(later).keys.toSet();
  return {
    for (final MapEntry(:key, :value) in earlier.entries)
      if (!replaced.contains(key) || later.containsKey(key)) key: value,
    ...later,
  };
}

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

  /// This edit without the values that are [stored] already.
  MetadataEdit changesFrom(Map<String, Object?> stored) => touched.fold(
    this,
    (changes, key) => (values[key] ?? '') == (stored[key] ?? '')
        ? changes.clearTouched(key)
        : changes,
  );

  /// What this edit submits where these values are [stored]. A blank text
  /// where none is stored is no change.
  MetadataEdit submittedOver(Map<String, Object?> stored) =>
      _withBlanksCleared.changesFrom(stored).submitted;

  /// A text of only white space is a clear, as the server stores it.
  MetadataEdit get _withBlanksCleared => touched.fold(this, (edit, key) {
    final value = values[key];
    return value is String && value.trim().isEmpty ? edit.set(key, null) : edit;
  });

  /// This edit as it is submitted, its blank texts as clears. An emptied date
  /// beside a typed year becomes that year: left empty, it would empty the year
  /// too.
  MetadataEdit get submitted {
    final known = _withBlanksCleared;
    final year = values['year'];
    return year != null &&
            year != 0 &&
            isTouched('date') &&
            known.values['date'] == null
        ? known.set('date', _dateOf(year))
        : known;
  }

  /// The touched subset as a plain map — the payload a flush sends (`null`
  /// values included so a clear is transmitted).
  Map<String, Object?> toPayload() => {
    for (final key in touched) key: values[key],
  };

  @override
  List<Object?> get fields => [touched, values];
}

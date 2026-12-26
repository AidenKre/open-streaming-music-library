part of 'database.dart';

mixin _AutocompleteQueries on _$AppDatabase {
  // ── Metadata autocomplete ─────────────────────────────────────────────
  //
  // Prefix suggestions drawn from the synced library, for the Get Info form.
  // Artists and albums are compared and listed by [orderText], over the whole
  // of their small tables; genre has no table of its own, so it is
  // case-insensitive only and rides the NOCASE `idx_genre_nocase`.

  /// Suggestions for the `artist` and `album_artist` fields.
  Future<List<String>> artistSuggestions(String prefix, {int limit = 8}) =>
      _nameSuggestions(artists, prefix, limit: limit);

  /// Suggestions for the `album` field.
  Future<List<String>> albumSuggestions(String prefix, {int limit = 8}) =>
      _nameSuggestions(albums, prefix, limit: limit);

  /// The names in [table] that begin with [prefix], a leading "The" as typed.
  Future<List<String>> _nameSuggestions(
    TableInfo<Table, Object?> table,
    String prefix, {
    required int limit,
  }) async {
    final typed = orderText(prefix);
    if (typed.isEmpty) return const [];
    final compared = _orderText('name');
    final rows = await customSelect(
      'SELECT DISTINCT name FROM ${table.actualTableName} '
      'WHERE substr($compared, 1, length(?1)) = ?1 '
      'ORDER BY $compared, name LIMIT ?2',
      variables: [Variable.withString(typed), Variable.withInt(limit)],
      readsFrom: {table},
    ).get();
    return [for (final row in rows) row.read<String>('name')];
  }

  /// Suggestions for the `genre` field.
  Future<List<String>> genreSuggestions(String prefix, {int limit = 8}) async {
    final typed = prefix.trim();
    if (typed.isEmpty) return const [];
    final rows = await customSelect(
      'SELECT DISTINCT genre FROM trackmetadata '
      "WHERE genre IS NOT NULL AND genre LIKE ? ESCAPE '\\' "
      'ORDER BY genre LIMIT ?',
      variables: [
        Variable.withString('${_escapeLike(typed)}%'),
        Variable.withInt(limit),
      ],
      readsFrom: {trackmetadata},
    ).get();
    return [for (final row in rows) row.read<String>('genre')];
  }

  /// Escapes the LIKE metacharacters in user input so a typed `%` or `_` is a
  /// literal, not a wildcard (paired with `ESCAPE '\'` in the query).
  static String _escapeLike(String s) =>
      s.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_');
}

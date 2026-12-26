part of 'database.dart';

// ── Column allowlists (mirrors backend app/database/browse.py) ──────────

const allowedMetadataColumns = {
  'title',
  'artist',
  'album',
  'album_artist',
  'year',
  'date',
  'genre',
  'track_number',
  'disc_number',
  'codec',
  'duration',
  'bitrate_kbps',
  'sample_rate_hz',
  'channels',
  'has_album_art',
  'cover_art_id',
};

/// Metadata columns a track list may be ordered by but not searched by; the
/// backend has no such order.
const _orderOnlyMetadataColumns = {'artist_id', 'album_id'};

/// The subqueries a list may join for its order, under their own names, each
/// with the [columns] it gives.
enum _OrderJoin {
  /// See [_playedJoin].
  played({'last_played_at'}),

  /// See [_newestJoin]; only for albums and artists.
  newest({'added_at'}),

  /// See [_foundJoin]. The search text joins it, not the order.
  found({'match_rank', 'match_id'});

  const _OrderJoin(this.columns);

  final Set<String> columns;

  /// The one that gives [column]; null for a column of the list itself.
  static _OrderJoin? of(String column) =>
      values.where((join) => join.columns.contains(column)).firstOrNull;

  /// The joins that an order by [columns] needs.
  static Set<_OrderJoin> ofAll(Iterable<String> columns) => {
    for (final column in columns) ?of(column),
  };

  /// Joins it for the tracks whose `trackmetadata.[column]` is [id].
  String sql(String column, String id) => switch (this) {
    played => _playedJoin(column, id),
    newest => _newestJoin(column, id),
    found => '',
  };
}

/// The track columns that hold an artist's or album's name.
const _trackNameColumns = {'artist', 'album', 'album_artist'};

const allowedTrackColumns = {'uuid_id', 'created_at', 'last_updated'};

// The editable-column set lives in models/editable_fields.dart, derived from
// the same descriptor list that drives the offline default form schema.

final allowedAlbumColumns = {
  'id',
  'name',
  'artist',
  'artist_id',
  'year',
  'is_single_grouping',
  for (final join in _OrderJoin.values) ...join.columns,
};
const _albumNameColumns = {'name', 'artist'};

final allowedArtistColumns = {
  'id',
  'name',
  for (final join in _OrderJoin.values) ...join.columns,
};
const _artistNameColumns = {'name'};

const allowedOperators = {'=', '>=', '<=', '<', '>'};

// ── Parameter classes ───────────────────────────────────────────────────

class SearchParameter {
  final String column;
  final String operator;
  final Object? value;

  SearchParameter({required this.column, required this.operator, this.value}) {
    if (!allowedOperators.contains(operator)) {
      throw ArgumentError('operator must be in allowedOperators');
    }
    if (!allowedMetadataColumns.contains(column) &&
        !allowedTrackColumns.contains(column)) {
      throw ArgumentError(
        'column must be in allowedMetadataColumns or allowedTrackColumns',
      );
    }
  }
}

class OrderParameter {
  final String column;
  final bool isAscending;
  final int? nullsAs;

  /// Compares a text by [_orderText], as a name always is.
  final bool byOrderText;

  /// Whether a leading "The " of an artist's or album's name counts.
  final bool countsThe;
  final bool nullsLast;

  /// The metadata column a row must have a value in to be ordered by [column];
  /// rows without one are equal here. Null: every row is ordered.
  final String? whereKnown;

  OrderParameter({
    required this.column,
    this.isAscending = true,
    this.nullsAs,
    this.byOrderText = false,
    this.countsThe = false,
    this.nullsLast = false,
    this.whereKnown,
  }) {
    if (whereKnown != null && !allowedMetadataColumns.contains(whereKnown)) {
      throw ArgumentError('whereKnown must be in allowedMetadataColumns');
    }
    if (!allowedMetadataColumns.contains(column) &&
        !_orderOnlyMetadataColumns.contains(column) &&
        !const {
          _OrderJoin.played,
          _OrderJoin.found,
        }.contains(_OrderJoin.of(column)) &&
        !allowedTrackColumns.contains(column)) {
      throw ArgumentError(
        'column must be in allowedMetadataColumns, _orderOnlyMetadataColumns, '
        'allowedTrackColumns or a column of _OrderJoin.played or .found',
      );
    }
  }
}

class AlbumOrderParameter {
  final String column;
  final bool isAscending;
  final bool nullsLast;

  AlbumOrderParameter({
    required this.column,
    this.isAscending = true,
    this.nullsLast = false,
  }) {
    if (!allowedAlbumColumns.contains(column)) {
      throw ArgumentError('column must be in allowedAlbumColumns');
    }
  }
}

class ArtistOrderParameter {
  final String column;
  final bool isAscending;
  final bool nullsLast;

  ArtistOrderParameter({
    required this.column,
    this.isAscending = true,
    this.nullsLast = false,
  }) {
    if (!allowedArtistColumns.contains(column)) {
      throw ArgumentError('column must be in allowedArtistColumns');
    }
  }
}

/// Which tracks a track query keeps: those that pass every part given.
class _TrackFilter {
  const _TrackFilter({
    this.searchParams = const [],
    this.artistId,
    this.albumId,
    this.filters = const {},
    this.singlesOnly = false,
    this.text = '',
  });

  /// The tracks a list of tracks or singles holds.
  _TrackFilter.of(ListQuery query)
    : this(
        artistId: query.artistId,
        albumId: query.albumId,
        filters: query.filters,
        singlesOnly: query.kind == MediaKind.singles,
        text: query.searchText,
      );

  final List<SearchParameter> searchParams;
  final int? artistId;

  /// Needs an [artistId], which does not count: the album may have got another
  /// artist since that was read.
  final int? albumId;
  final Set<LibraryFilter> filters;

  /// Only the tracks whose album is a single grouping.
  final bool singlesOnly;

  /// What the search index must find the track for; blank asks nothing.
  final String text;
}

// ── Helper functions ────────────────────────────────────────────────────

String aliasMap(String column) {
  final isMetadata =
      allowedMetadataColumns.contains(column) ||
      _orderOnlyMetadataColumns.contains(column);
  return isMetadata ? 'tm' : _OrderJoin.of(column)?.name ?? 't';
}

/// The SQL value the text in [ref] is ordered by, by the function of
/// [registerSqlFunctions]. A leading "The " does not count with [isName], for
/// the name of an artist or album. NULL stays NULL.
String _orderText(String ref, {bool isName = false}) =>
    'order_text($ref, ${isName ? 1 : 0})';

/// The one ORDER BY body for track queries, so every list orders a given
/// [OrderParameter] list the same way. An artist or album is compared by its
/// [_orderText], and so is any text with [OrderParameter.byOrderText].
/// [OrderParameter.countsThe] keeps the "The " of a name;
/// [OrderParameter.nullsAs] sorts NULL as that value (COALESCE);
/// [OrderParameter.nullsLast] puts NULL after every value in either direction;
/// [OrderParameter.whereKnown] makes the rows without that value equal.
String _trackOrderClause(List<OrderParameter> orderBy) {
  return orderBy
      .map((o) {
        final column = '${aliasMap(o.column)}."${o.column}"';
        final isName = _trackNameColumns.contains(o.column);
        final ordered = isName || o.byOrderText
            ? _orderText(column, isName: isName && !o.countsThe)
            : column;
        final value = switch (o.whereKnown) {
          final known? =>
            'CASE WHEN ${aliasMap(known)}."$known" IS NOT NULL '
                'THEN $ordered END',
          null => ordered,
        };
        final key = o.nullsAs == null
            ? value
            : 'COALESCE($value, ${o.nullsAs})';
        final nulls = o.nullsLast ? '$column IS NULL, ' : '';
        return '$nulls$key ${o.isAscending ? 'ASC' : 'DESC'}';
      })
      .join(', ');
}

/// One ORDER BY term of an album or artist list, over the SQL reference [ref];
/// [isName] compares by [_orderText].
String _orderTerm(
  String ref, {
  required bool isAscending,
  required bool isName,
  bool nullsLast = false,
}) {
  final nulls = nullsLast ? '$ref IS NULL, ' : '';
  final key = isName ? _orderText(ref, isName: true) : ref;
  return '$nulls$key ${isAscending ? 'ASC' : 'DESC'}';
}

String _albumOrderTerm(AlbumOrderParameter o, String ref) => _orderTerm(
  ref,
  isAscending: o.isAscending,
  isName: _albumNameColumns.contains(o.column),
  nullsLast: o.nullsLast,
);

String _artistOrderTerm(ArtistOrderParameter o) => _orderTerm(
  '"${o.column}"',
  isAscending: o.isAscending,
  isName: _artistNameColumns.contains(o.column),
  nullsLast: o.nullsLast,
);

/// The ORDER BY terms of a track query, over a track `tm` and `t` and its album
/// `a`: with [albumOrder] album by album in that order, a track on another
/// artist's album after those, then one on no album.
List<String> _trackOrderTerms(
  List<AlbumOrderParameter> albumOrder,
  List<OrderParameter> orderBy,
) => [
  if (albumOrder.isNotEmpty) ...[
    'a.id IS NULL',
    'a.artist_id IS NOT tm.artist_id',
    for (final o in albumOrder) _albumOrderTerm(o, _albumColRef(o.column)),
  ],
  if (orderBy.isNotEmpty) _trackOrderClause(orderBy),
];

/// The values of `LIMIT ? OFFSET ?`. SQLite reads a negative LIMIT as
/// "no limit".
List<Variable> _pageVariables(int? limit, int offset) => [
  Variable.withInt(limit ?? -1),
  Variable.withInt(offset),
];

Variable _variableFrom(Object value) {
  if (value is String) return Variable.withString(value);
  if (value is int) return Variable.withInt(value);
  if (value is double) return Variable.withReal(value);
  throw ArgumentError('Unsupported variable type: ${value.runtimeType}');
}

/// Maps album column names to table-qualified SQL references.
/// The get_albums query joins `albums a` with `artists ar`, so "artist"
/// maps to `ar."name"` (the actual column, not the SELECT alias).
String _albumColRef(String col) {
  if (col == 'artist') return 'ar."name"';
  return 'a."$col"';
}

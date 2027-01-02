// The per-item duplicate banners: built from the item's `duplicate_check`
// only.
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/playback/codec_support.dart';

/// The exact-match groups of a report that need an explicit decision.
enum DuplicateGroup { library, staged }

/// At most this many matches are shown per banner ("+N more" for the rest).
const duplicateDisplayCap = 5;

enum DuplicateBannerKind {
  exactLibrary,
  exactStaged,
  fingerprintLibrary,
  fingerprintStaged;

  /// Null for a match by sound, which needs no answer.
  DuplicateGroup? get group => throw UnimplementedError();
}

/// One match as the banner shows it.
class DuplicateRow extends ValueEqual {
  const DuplicateRow({
    required this.title,
    required this.details,
    required this.available,
    this.trackUuid,
  });
  final String title;
  final String? details;
  final bool available;

  /// The library track to play or resolve to; null unless available.
  final String? trackUuid;

  @override
  List<Object?> get fields => [title, details, available, trackUuid];
}

class DuplicateBanner extends ValueEqual {
  const DuplicateBanner({
    required this.kind,
    required this.headline,
    required this.rows,
    required this.needsChoice,
  });
  final DuplicateBannerKind kind;
  final String headline;

  /// Every match of this banner, best first.
  final List<DuplicateRow> rows;
  final bool needsChoice;

  @override
  List<Object?> get fields => [kind, headline, rows, needsChoice];

  List<DuplicateRow> get shown => rows.take(duplicateDisplayCap).toList();
  int get moreCount =>
      rows.length > duplicateDisplayCap ? rows.length - duplicateDisplayCap : 0;
}

class DuplicateBanners extends ValueEqual {
  const DuplicateBanners._({
    required this.banners,
    required this.useExistingTrackUuid,
    required this.dontImportTrackUuid,
    required this.thisFile,
    required this.coverage,
    required this.notes,
  });

  factory DuplicateBanners.of(
    UploadItem item, {
    Set<DuplicateGroup> chosen = const {},

    /// The batches shown as this same upload (a review across an upload's
    /// batches); a staged match in one of them counts as within this upload.
    Set<String> sameUpload = const {},

    /// Now: another upload of today is named by its time alone. Without it, as
    /// one of any other day, by its day too.
    int? nowUtcMs,
    DeviceTimeFormatter times = const DeviceTimeFormatter(),
  }) {
    final check = item.duplicateCheck;
    final isReadable = check != null && check.isReadable;
    final matches = isReadable ? check.matches : const <DuplicateMatch>[];
    List<DuplicateMatch> of<S>({required bool isExact}) => [
      for (final m in matches)
        if (m.subject is S && m.isExact == isExact) m,
    ];
    DuplicateRow stagedRow(DuplicateMatch m) =>
        _stagedRow(m, item.batchUuid, sameUpload, times, nowUtcMs);
    final exactLibrary = of<LibraryTrackSubject>(isExact: true);
    final similarLibrary = _bestFirst(of<LibraryTrackSubject>(isExact: false));
    return DuplicateBanners._(
      banners: [
        ?_banner(
          DuplicateBannerKind.exactLibrary,
          exactLibrary.map(_libraryRow),
          headline: (_) => _exactLibraryHeadline(exactLibrary),
          needsChoice: !chosen.contains(DuplicateGroup.library),
        ),
        ?_banner(
          DuplicateBannerKind.exactStaged,
          of<StagedItemSubject>(isExact: true).map(stagedRow),
          headline: (rows) => _stagedHeadline('Same audio as ', rows),
          needsChoice: !chosen.contains(DuplicateGroup.staged),
        ),
        ?_banner(
          DuplicateBannerKind.fingerprintLibrary,
          similarLibrary.map(_libraryRow),
          headline: (_) => _fingerprintHeadline(similarLibrary),
        ),
        ?_banner(
          DuplicateBannerKind.fingerprintStaged,
          _bestFirst(of<StagedItemSubject>(isExact: false)).map(stagedRow),
          headline: (rows) => _stagedHeadline('Sounds like ', rows),
        ),
      ],
      useExistingTrackUuid: _firstAvailableUuid(exactLibrary),
      dontImportTrackUuid: _firstAvailableUuid(similarLibrary),
      thisFile: joinKnownFacts([
        AudioCodecFamily.labelOf(item.detectedMetadata?.codec),
        _bitrate(item.detectedMetadata?.bitrateKbps),
        _duration(item.detectedMetadata?.durationS),
      ]),
      coverage: _coverage(check),
      notes: isReadable ? _notes(check) : const [],
    );
  }

  final List<DuplicateBanner> banners;
  final String? useExistingTrackUuid;
  final String? dontImportTrackUuid;

  /// The staged file's detected format, bitrate and duration, or null.
  final String? thisFile;

  /// What the check says when it found nothing (or could not run); null
  /// when there are matches.
  final String? coverage;

  /// The item's own coverage limits, in words.
  final List<String> notes;

  bool get needsChoice => banners.any((b) => b.needsChoice);

  @override
  List<Object?> get fields => [
    banners,
    useExistingTrackUuid,
    dontImportTrackUuid,
    thisFile,
    coverage,
    notes,
  ];
}

/// Null without a match.
DuplicateBanner? _banner(
  DuplicateBannerKind kind,
  Iterable<DuplicateRow> matches, {
  required String Function(List<DuplicateRow> rows) headline,
  bool needsChoice = false,
}) {
  if (matches.isEmpty) return null;
  final rows = matches.toList();
  return DuplicateBanner(
    kind: kind,
    headline: headline(rows),
    rows: rows,
    needsChoice: needsChoice,
  );
}

/// [matches], strong before possible, then by score descending with an unknown
/// one last; equal ones stay in their order.
List<DuplicateMatch> _bestFirst(List<DuplicateMatch> matches) {
  int rank(DuplicateMatch m) => m.band == 'strong' ? 0 : 1;
  int byBest(DuplicateMatch a, DuplicateMatch b) {
    final r = rank(a).compareTo(rank(b));
    if (r != 0) return r;
    final sa = a.score, sb = b.score;
    if (sa == null && sb == null) return 0;
    if (sa == null) return 1;
    if (sb == null) return -1;
    return sb.compareTo(sa);
  }

  // List.sort is not stable; sort by (comparison, original index).
  final idx = <DuplicateMatch, int>{
    for (var i = 0; i < matches.length; i++) matches[i]: i,
  };
  return [...matches]..sort((a, b) {
    final c = byBest(a, b);
    return c != 0 ? c : idx[a]!.compareTo(idx[b]!);
  });
}

const _goneTitle = 'A track that is no longer in your library';

String? _firstAvailableUuid(List<DuplicateMatch> matches) {
  for (final m in matches) {
    final s = m.subject;
    if (s is LibraryTrackSubject && s.available == true) return s.trackUuid;
  }
  return null;
}

String? _bitrate(double? kbps) => kbps == null ? null : '${kbps.round()} kbps';

String? _duration(double? seconds) =>
    seconds == null ? null : formatTrackDuration(seconds);

String _trackName(LibraryTrackSubject t) {
  final title = trackTitleOrUnknown(t.title);
  return t.artist == null ? title : '$title — ${t.artist}';
}

DuplicateRow _libraryRow(DuplicateMatch m) {
  final t = m.subject as LibraryTrackSubject;
  if (t.available != true) {
    return const DuplicateRow(
      title: _goneTitle,
      details: null,
      available: false,
    );
  }
  return DuplicateRow(
    title: _trackName(t),
    details: joinKnownFacts([
      t.album,
      AudioCodecFamily.labelOf(t.codec),
      _bitrate(t.bitrateKbps),
      _duration(t.durationS),
    ]),
    available: true,
    trackUuid: t.trackUuid,
  );
}

const _goneStagedTitle = 'A file that is no longer in your uploads';

DuplicateRow _stagedRow(
  DuplicateMatch m,
  String ownBatchUuid,
  Set<String> sameUpload,
  DeviceTimeFormatter times,
  int? nowUtcMs,
) {
  final s = m.subject as StagedItemSubject;
  final name = s.filename;
  if (s.available != true || name == null) {
    return const DuplicateRow(
      title: _goneStagedTitle,
      details: null,
      available: false,
    );
  }
  final String where;
  if (s.batchUuid != null &&
      (s.batchUuid == ownBatchUuid || sameUpload.contains(s.batchUuid))) {
    where = 'in this upload';
  } else if (s.batchCreatedAt case final createdAt?) {
    final ms = createdAt * 1000;
    DateTime dayOf(int utcMs) => localDateOf(utcMs, offsetAt: times.offsetAt);
    final isToday = nowUtcMs != null && dayOf(ms) == dayOf(nowUtcMs);
    final sent = isToday ? times.time(ms) : times.dateTime(ms);
    where = 'in your upload from $sent';
  } else {
    where = 'in another upload';
  }
  return DuplicateRow(title: name, details: where, available: true);
}

String _stagedHeadline(String opening, List<DuplicateRow> rows) {
  final first = rows.first;
  if (!first.available) {
    return '${opening}a file that is no longer in your uploads';
  }
  return '$opening${first.title} ${first.details}';
}

String? _coverage(DuplicateCheck? check) {
  if (check == null) return 'Not checked for duplicates yet';
  if (!check.ranToCompletion) {
    return "The duplicate check couldn't run for this file";
  }
  if (check.matches.isNotEmpty) return null;
  return check.noDuplicatesFound(
        layers: {DuplicateLayer.exact, DuplicateLayer.fingerprint},
      )
      ? 'No duplicates found'
      : 'No matches among what could be compared';
}

List<String> _notes(DuplicateCheck check) {
  if (!check.ranToCompletion) return const [];
  final fp = check.fingerprint.subjectState;
  return [
    if (fp == 'too_short' || fp == 'low_information')
      'Too short or quiet to compare by sound'
    else if (fp == 'unavailable')
      'Only exact copies are detected on this server'
    // A skipped sound comparison (`not_run`) gets no note.
    else if (fp != 'current' && fp != 'not_run')
      "This file couldn't be compared by sound",
    if (check.exact.subjectState != 'current')
      "This file couldn't be checked for exact copies",
  ];
}

String _exactLibraryHeadline(List<DuplicateMatch> matches) =>
    _firstAvailableUuid(matches) == null
    ? 'Same audio as a track that is no longer in your library'
    : 'This audio is already in your library';

String _fingerprintHeadline(List<DuplicateMatch> sortedLibrary) {
  for (final m in sortedLibrary) {
    final t = m.subject as LibraryTrackSubject;
    if (t.available != true) continue;
    final opening = m.band == 'strong'
        ? 'Very likely the same recording as '
        : 'Possibly the same song as ';
    final facts = [
      AudioCodecFamily.labelOf(t.codec),
      _duration(t.durationS),
    ].whereType<String>();
    final suffix = facts.isEmpty ? '' : ' (${facts.join(', ')})';
    return '$opening${_trackName(t)}$suffix';
  }
  return 'Possibly the same song as a track that is no longer in your library';
}

/// A `duplicate_conflict` item: the library tracks that now match.
class DuplicateConflictView extends ValueEqual {
  const DuplicateConflictView._({
    required this.headline,
    required this.rows,
    required this.useExistingTrackUuid,
  });

  factory DuplicateConflictView.of(UploadItem item) {
    final matches = item.conflictMatches ?? const <DuplicateMatch>[];
    final library = [
      for (final m in matches)
        if (m.subject is LibraryTrackSubject) m,
    ];
    return DuplicateConflictView._(
      headline: 'This audio was added to your library after your review',
      rows: library.map(_libraryRow).toList(),
      useExistingTrackUuid: _firstAvailableUuid(library),
    );
  }

  final String headline;
  final List<DuplicateRow> rows;
  final String? useExistingTrackUuid;

  @override
  List<Object?> get fields => [headline, rows, useExistingTrackUuid];
}

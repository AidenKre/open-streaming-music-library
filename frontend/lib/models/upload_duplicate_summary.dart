// The batch duplicate summary over the review snapshot.
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/duplicates_header.dart';

class DuplicateSummary extends ValueEqual {
  const DuplicateSummary._({required this.line, required this.footnotes});

  /// [sameUpload]: the batches shown as this same upload (a review across an
  /// upload's batches); a staged match in one of them counts as within this
  /// upload.
  factory DuplicateSummary.of(
    List<UploadItem> items, {
    Set<String> sameUpload = const {},
  }) {
    if (items.isEmpty) {
      return const DuplicateSummary._(line: null, footnotes: []);
    }
    var library = 0, within = 0, other = 0, notChecked = 0, failed = 0;
    for (final item in items) {
      final check = item.duplicateCheck;
      if (check == null) {
        notChecked++;
        continue;
      }
      if (!check.ranToCompletion) {
        failed++;
        continue;
      }
      final subjects = [for (final m in check.matches) m.subject];
      if (subjects.any((s) => s is LibraryTrackSubject)) library++;
      final staged = subjects.whereType<StagedItemSubject>();
      bool same(StagedItemSubject s) =>
          s.batchUuid == item.batchUuid || sameUpload.contains(s.batchUuid);
      if (staged.any(same)) within++;
      if (staged.any((s) => !same(s))) other++;
    }

    final parts = [
      ..._matchParts(
        library: library,
        within: within,
        other: other,
        files: items.length,
      ),
      ..._uncheckedParts(notChecked: notChecked, failed: failed),
    ];
    return DuplicateSummary._(
      line: parts.isEmpty ? _noMatchesLine(items) : _sentence(parts),
      footnotes: _footnotes(items),
    );
  }

  static List<String> _matchParts({
    required int library,
    required int within,
    required int other,
    required int files,
  }) => [
    if (library > 0)
      files == 1
          ? 'This file may already be in your library'
          : '${formatCount(library)} of ${formatCount(files)} files may '
                'already be in your library',
    if (within > 0)
      countText(
        within,
        '1 file may be a duplicate within this upload',
        'files may be duplicates within this upload',
      ),
    if (other > 0)
      countText(
        other,
        '1 file may match a file in another upload',
        'files may match files in other uploads',
      ),
  ];

  static List<String> _uncheckedParts({
    required int notChecked,
    required int failed,
  }) => [
    if (notChecked > 0)
      countText(
        notChecked,
        '1 file not checked for duplicates yet',
        'files not checked for duplicates yet',
      ),
    if (failed > 0)
      "the duplicate check couldn't run for "
          '${countText(failed, '1 file', 'files')}',
  ];

  static String _sentence(List<String> parts) {
    final joined = parts.join(' · ');
    return '${joined[0].toUpperCase()}${joined.substring(1)}';
  }

  static String _noMatchesLine(List<UploadItem> items) =>
      items.every(
        (i) =>
            i.duplicateCheck?.noDuplicatesFound(
              layers: {DuplicateLayer.exact, DuplicateLayer.fingerprint},
            ) ??
            false,
      )
      ? 'No duplicates found'
      : 'No matches among what could be compared';

  static List<String> _footnotes(List<UploadItem> items) {
    var exactOnly = false;
    var pending = 0, failed = 0, notComparable = 0;
    var unknown = false;
    void count(int? n, void Function(int) take) {
      if (n == null) {
        unknown = true;
      } else {
        take(n);
      }
    }

    for (final item in items) {
      final check = item.duplicateCheck;
      if (check == null || !check.ranToCompletion) continue;
      // A comparison that was left out has no counts to miss.
      if (check.fingerprint.subjectState == 'not_run') continue;
      count(check.exact.libraryPending, (n) => pending = _max(pending, n));
      count(check.exact.libraryFailed, (n) => failed = _max(failed, n));
      final fp = check.fingerprint;
      if (fp.subjectState == 'unavailable') {
        exactOnly = true;
        continue;
      }
      count(fp.libraryPending, (n) => pending = _max(pending, n));
      count(fp.libraryFailed, (n) => failed = _max(failed, n));
      count(
        fp.libraryNotComparable,
        (n) => notComparable = _max(notComparable, n),
      );
    }
    return [
      if (exactOnly) exactCopiesOnlyText,
      if (pending > 0)
        countText(
          pending,
          '1 library track not yet scanned',
          'library tracks not yet scanned',
        ),
      if (failed > 0)
        countText(
          failed,
          '1 library track could not be checked',
          'library tracks could not be checked',
        ),
      if (notComparable > 0)
        countText(
          notComparable,
          '1 library track is too short or quiet to compare by sound',
          'library tracks are too short or quiet to compare by sound',
        ),
      if (unknown) 'Part of your library could not be compared',
    ];
  }

  static int _max(int a, int b) => a > b ? a : b;

  /// The summary line, or null for an empty snapshot.
  final String? line;

  /// What could not be compared, each once.
  final List<String> footnotes;

  @override
  List<Object?> get fields => [line, footnotes];
}

// A value used in several places is a data type, not manually copied across
// every place that uses it. Every upload item state name is written once, in
// upload_item_state.dart, and the server's names there are exactly the
// server's own list. The expected names are written here by hand, never
// taken from production code.
import 'dart:convert' show LineSplitter;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';

import '../../helpers/lib_sources.dart';
import '../../helpers/upload_state_chips.dart';

/// The server's item states, by hand.
const _serverStates = {
  'allocated',
  'receiving',
  'validating',
  'review_ready',
  'committing',
  'imported',
  'duplicate',
  'expanded',
  'failed',
  'duplicate_conflict',
  'expired',
  'cancelled',
};

/// The local states an upload intent holds besides the server's, by hand.
const _localStates = {
  'allocating',
  'transferring',
  'source_changed',
  'needs_reselect',
  'rejected',
  'cancelling',
  'review_submitted',
  'on_other_device',
};

/// Those that conversions, deletions or the counts of the server spell the
/// same: outside the code of the uploads they name no state.
const _sharedWords = {'imported', 'failed', 'cancelled', 'expired', 'rejected'};

/// The one place that writes them.
const _statesPath = 'lib/models/upload_item_state.dart';

/// The file of the upload runs' states, one of which, `cancelled`, is spelled
/// as an item's, and the line that defines one: `static const name = 'value';`.
const _runStatesPath = 'lib/services/uploads/upload_item_rules.dart';
final _definition = RegExp(r"^static const \w+ = '[a-z_]+';$");

/// Lines that spell an error code, not a state, the same as a state: the
/// local source check's `source_changed` code (stored in `last_error_code`,
/// beside `source_unavailable`). Matched as the whole trimmed line.
const _errorCodeLines = {
  'lib/services/uploads/transfer_executor.dart': {
    "UploadSourceChanged() => const SubmissionTerminal('source_changed'),",
    "case SubmissionRejected(code: 'source_changed' || 'source_unavailable'):",
    "final changed = outcome.code == 'source_changed';",
  },
};

/// The names the app knows, but for the one that stands for any other.
Set<String> _knownNames() => {
  for (final state in UploadItemState.values)
    if (state != UploadItemState.unknown) state.wireName,
};

void _chipTests() {
  test('every state, and every group of the list, is under '
      'one chip or under All only', () {
    expect(chipOfState.keys.toSet(), {
      ..._serverStates,
      ..._localStates,
    }, reason: 'a new state needs its chip');
    final chipOfGroup = <UploadGroup, UploadFilter>{
      for (final MapEntry(key: name, value: chip) in chipOfState.entries)
        SameStateUploads(.of(name)): chip,
      const RefusedReviewUploads(): UploadFilter.failed,
      const WaitingForFolderUploads(): UploadFilter.waiting,
      const OtherDeviceUploads('b-1'): UploadFilter.waiting,
      const SameStateUploads(UploadItemState.unknown): UploadFilter.all,
    };
    for (final MapEntry(key: group, value: chip) in chipOfGroup.entries) {
      expect(
        {
          for (final filter in UploadFilter.values)
            if (UploadIntentStore.countUnder({group: 1}, filter) == 1) filter,
        },
        {UploadFilter.all, chip},
        reason: '$group',
      );
    }
  });
}

void main() {
  _chipTests();

  test("the known states are exactly the server's and the local ones", () {
    expect(_knownNames(), {..._serverStates, ..._localStates});
  });

  test("the server item states are the server's CHECK list, both ways", () {
    final sql = File('../backend/app/database/init.sql').readAsStringSync();
    final table = RegExp(
      r'CREATE TABLE IF NOT EXISTS upload_items \(([\s\S]*?)\n\);',
    ).firstMatch(sql);
    expect(table, isNotNull);
    final check = RegExp(
      r'\n\s*state\s+TEXT NOT NULL CHECK \(state IN \(([^)]*)\)\)',
    ).firstMatch(table!.group(1)!);
    expect(check, isNotNull);
    final listed = {
      for (final m in RegExp(r"'([a-z_]+)'").allMatches(check!.group(1)!))
        m.group(1)!,
    };
    expect(listed, _serverStates);
    expect(_knownNames(), containsAll(listed));
  });

  test('no upload state name is written as a string literal in the uploads '
      'code', () {
    final names = {..._serverStates, ..._localStates};
    // A whole single- or double-quoted literal that is exactly a state name.
    final literal = RegExp('([\'"])(${names.join('|')})\\1');
    final found = <String>[];
    var uploadFiles = 0;
    for (final MapEntry(key: name, value: source) in libSources().entries) {
      final path = 'lib/$name';
      if (path == _statesPath || path.endsWith('.g.dart')) continue;
      final isUploads = path.contains('/uploads/');
      if (isUploads) uploadFiles++;
      final allowed = _errorCodeLines[path] ?? const <String>{};
      for (final (n, text) in const LineSplitter().convert(source).indexed) {
        final line = text.trim();
        if (line.startsWith('//')) continue; // comments, docs
        if (allowed.contains(line)) continue;
        if (path == _runStatesPath && _definition.hasMatch(line)) continue;
        for (final m in literal.allMatches(line)) {
          if (!isUploads && _sharedWords.contains(m.group(2))) continue;
          found.add('$path:${n + 1}: ${m.group(0)}');
        }
      }
    }
    expect(uploadFiles, greaterThan(20), reason: 'the files were read');
    expect(found, isEmpty);
  });

  test('every allowed error-code line still exists, so the list cannot '
      'go stale', () {
    for (final MapEntry(key: path, value: lines) in _errorCodeLines.entries) {
      final present = {for (final l in File(path).readAsLinesSync()) l.trim()};
      for (final l in lines) {
        expect(present, contains(l), reason: '$path: $l');
      }
    }
  });

  test('the transfer code spells the two refusal codes only as their shared '
      'constants', () {
    final literal = RegExp(
      '([\'"])(storage_limit_exceeded|upload_too_large)\\1',
    );
    final found = <String>[];
    final lines = File(
      'lib/services/uploads/transfer_executor.dart',
    ).readAsLinesSync();
    for (var n = 0; n < lines.length; n++) {
      final line = lines[n].trim();
      if (line.startsWith('//')) continue;
      for (final m in literal.allMatches(line)) {
        found.add('${n + 1}: ${m.group(0)}');
      }
    }
    expect(lines, isNotEmpty);
    expect(found, isEmpty);
  });
}

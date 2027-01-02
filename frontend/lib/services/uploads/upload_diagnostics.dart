// What the uploads diagnostics row shows. Model state: counts of this
// binding's upload intents and of its runs that are preparing or waiting for
// their folder. A file that needs its bytes while its run waits for its folder
// is counted by the run alone.
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:frontend/database/database.dart' show AppDatabase;
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/throttled_rows.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentStore;
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:riverpod/riverpod.dart';

@immutable
class UploadDiagnostics {
  const UploadDiagnostics({
    required this.pending,
    required this.quarantined,
    required this.waitingForFolder,
    required this.preparing,
  });

  /// Files still to send: allocating, allocated, transferring, cancelling.
  final int pending;

  /// Files held back until the user acts: needs_reselect, source_changed,
  /// rejected.
  final int quarantined;

  /// This sign-in's upload runs waiting for their folder (`needs_folder`).
  final int waitingForFolder;

  /// This sign-in's upload runs still preparing their files (`preparing`):
  /// files not announced yet have no intent row.
  final int preparing;

  /// The counts in one line: the one that a person most needs to see.
  String get summary =>
      quarantined > 0 ? uploadsNeedYouText(quarantined) : toSendText;

  /// What there is to send, in one line, without the files held back.
  String get toSendText {
    if (pending > 0) {
      return countText(
        pending,
        '1 file waiting to send',
        'files waiting to send',
      );
    }
    if (waitingForFolder > 0) {
      return countText(
        waitingForFolder,
        '1 upload waiting for its folder',
        'uploads waiting for their folders',
      );
    }
    if (preparing > 0) {
      return countText(
        preparing,
        '1 upload being prepared',
        'uploads being prepared',
      );
    }
    return 'Nothing waiting to send';
  }
}

String uploadsNeedYouText(int count) => countText(
  count,
  '1 file needs your attention',
  'files need your attention',
);

/// Read again after writes to the upload intents and runs, at most once per
/// [UploadIntentStore.countGap]; zeros without a binding.
final uploadDiagnosticsProvider = StreamProvider.autoDispose<UploadDiagnostics>(
  (ref) {
    final db = ref.read(databaseProvider);
    return ref
        .read(serverBindingRepositoryProvider)
        .watchForSignedIn(
          empty: const UploadDiagnostics(
            pending: 0,
            quarantined: 0,
            waitingForFolder: 0,
            preparing: 0,
          ),
          watch: (token) => _watchDiagnostics(db, token),
        );
  },
);

Stream<UploadDiagnostics> _watchDiagnostics(AppDatabase db, String token) {
  final counts = db.customSelect(
    "SELECT 'intent' AS kind, last_state AS state, COUNT(*) AS n "
    'FROM upload_intents WHERE local_binding_id = ?1 GROUP BY last_state '
    'UNION ALL '
    // Read on its own, so that both counts stay in their indexes.
    "SELECT 'for_folder' AS kind, i.last_state, COUNT(*) "
    'FROM upload_runs r CROSS JOIN upload_intents i '
    'ON i.local_binding_id = r.local_binding_id AND i.run_id = r.run_id '
    'WHERE r.local_binding_id = ?1 '
    "AND r.state = '${UploadRunState.needsFolder}' "
    'GROUP BY i.last_state '
    'UNION ALL '
    "SELECT 'run' AS kind, state, COUNT(*) AS n "
    'FROM upload_runs WHERE local_binding_id = ?1 AND state IN '
    "('${UploadRunState.preparing}', '${UploadRunState.needsFolder}') "
    'GROUP BY state',
    variables: [Variable<String>(token)],
  );
  return throttledRows(
    db,
    counts,
    tables: {db.uploadIntents, db.uploadRuns},
    gap: UploadIntentStore.countGap,
  ).map((rows) {
    var pending = 0, quarantined = 0;
    var waitingForFolder = 0, preparing = 0;
    for (final r in rows) {
      var n = r.read<int>('n');
      final kind = r.read<String>('kind');
      final state = r.read<String>('state');
      if (kind == 'for_folder') {
        if (!UploadStateGroup.needsBytesHere.contains(.of(state))) continue;
        n = -n;
      }
      if (kind == 'run') {
        if (state == UploadRunState.preparing) {
          preparing += n;
        } else if (state == UploadRunState.needsFolder) {
          waitingForFolder += n;
        }
      } else if (UploadStateGroup.pending.contains(.of(state))) {
        pending += n;
      } else if (UploadStateGroup.quarantined.contains(.of(state))) {
        quarantined += n;
      }
    }
    return UploadDiagnostics(
      pending: pending,
      quarantined: quarantined,
      waitingForFolder: waitingForFolder,
      preparing: preparing,
    );
  });
}

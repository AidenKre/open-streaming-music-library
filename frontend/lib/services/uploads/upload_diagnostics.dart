// What the uploads diagnostics row shows. Model state: counts of this
// binding's upload intents and of its runs that are preparing or waiting for
// their folder, plus rows left by an earlier sign-in, which are never sent. A
// file that needs its bytes while its run waits for its folder is counted by
// the run alone.
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:frontend/database/database.dart' show AppDatabase;
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:riverpod/riverpod.dart';

@immutable
class UploadDiagnostics {
  const UploadDiagnostics({
    required this.pending,
    required this.quarantined,
    required this.waitingForFolder,
    required this.preparing,
    required this.earlierSignIn,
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

  /// Rows of any other binding.
  final int earlierSignIn;

  /// The counts in one line: the one that a person most needs to see.
  String get summary {
    if (quarantined > 0) {
      return countText(
        quarantined,
        '1 file needs your attention',
        'files need your attention',
      );
    }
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

/// Emits on every change to the upload intents; zeros without a binding.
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
            earlierSignIn: 0,
          ),
          watch: (token) => _watchDiagnostics(db, token),
        );
  },
);

Stream<UploadDiagnostics> _watchDiagnostics(AppDatabase db, String token) => db
    .customSelect(
      "SELECT 'intent' AS kind, local_binding_id, last_state AS state, "
      'COUNT(*) AS n '
      'FROM upload_intents GROUP BY local_binding_id, last_state '
      'UNION ALL '
      // Read on its own, so that both counts stay in their indexes.
      "SELECT 'for_folder' AS kind, i.local_binding_id, i.last_state, COUNT(*) "
      'FROM upload_runs r CROSS JOIN upload_intents i '
      'ON i.local_binding_id = r.local_binding_id AND i.run_id = r.run_id '
      'WHERE r.local_binding_id = ?1 '
      "AND r.state = '${UploadRunState.needsFolder}' "
      'GROUP BY i.local_binding_id, i.last_state '
      'UNION ALL '
      "SELECT 'run' AS kind, local_binding_id, state, COUNT(*) AS n "
      'FROM upload_runs WHERE local_binding_id = ?1 AND state IN '
      "('${UploadRunState.preparing}', '${UploadRunState.needsFolder}') "
      'GROUP BY local_binding_id, state',
      readsFrom: {db.uploadIntents, db.uploadRuns},
      variables: [Variable<String>(token)],
    )
    .watch()
    .map((rows) {
      var pending = 0, quarantined = 0, earlier = 0;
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
        } else if (r.read<String>('local_binding_id') != token) {
          earlier += n;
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
        earlierSignIn: earlier,
      );
    });

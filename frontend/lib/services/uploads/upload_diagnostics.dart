// What the uploads diagnostics row shows. Model state: counts of this
// binding's upload intents and of its runs that are preparing or waiting for
// their folder, plus rows left by an earlier sign-in, which are never sent.
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart';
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
}

/// Emits on every change to the upload intents; zeros without a binding.
final uploadDiagnosticsProvider = StreamProvider.autoDispose<UploadDiagnostics>(
  (ref) async* {
    final db = ref.read(databaseProvider);
    final token = (await ref.read(serverBindingRepositoryProvider).current())
        ?.localBindingId;
    if (token == null) {
      yield const UploadDiagnostics(
        pending: 0,
        quarantined: 0,
        waitingForFolder: 0,
        preparing: 0,
        earlierSignIn: 0,
      );
      return;
    }
    yield* db
        .customSelect(
          "SELECT 'intent' AS kind, local_binding_id, last_state AS state, "
          'COUNT(*) AS n '
          'FROM upload_intents GROUP BY local_binding_id, last_state '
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
            final n = r.read<int>('n');
            final state = r.read<String>('state');
            if (r.read<String>('kind') == 'run') {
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
  },
);

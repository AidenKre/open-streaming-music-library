import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/ui/session_controller.dart';

/// The library sync's feedback for a feed (Home, Search, Tracks): a bounded
/// progress line while syncing unless [showProgress] is false (Tracks starts
/// a sync each time it opens), an error with Retry after a failure, and
/// nothing otherwise. A server whose library or listens look restored from an
/// older backup gets its own text and a Reset… in place of Retry, which asks
/// 'Reset and disconnect?'; the app never resets on its own.
/// A refusal shows the server's own sentence and keeps Retry: once the server
/// is repaired, trying again helps.
/// Observes the model status; input goes to the session controller.
class LibrarySyncStatusView extends ConsumerWidget {
  const LibrarySyncStatusView({super.key, this.showProgress = true});

  /// False: nothing shows while syncing; failure and restored are unchanged.
  final bool showProgress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final line = ref.watch(syncLineProvider);
    switch (line) {
      case NoSyncLine():
        return const SizedBox.shrink();
      case SyncingLine():
        if (!showProgress) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(SyncingLine.sentence, style: muted),
            ],
          ),
        );
      case SyncFailedLine(:final message) ||
          SyncRefusedLine(:final message) ||
          ServerRestoredLine(:final message) ||
          ListensRestoredLine(:final message):
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Icon(
                Icons.sync_problem,
                size: 18,
                color: theme.colorScheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
              if (line.needsReset)
                TextButton(
                  onPressed: () =>
                      unawaited(ref.read(sessionControlsProvider).disconnect()),
                  child: const Text('Reset…'),
                )
              else
                TextButton(
                  onPressed: () =>
                      ref.read(sessionControlsProvider).retryLibrarySync(),
                  child: const Text('Retry'),
                ),
            ],
          ),
        );
    }
  }
}

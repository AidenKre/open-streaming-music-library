import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

/// What the Conversions page needs to choose the body it shows when it has
/// no jobs: whether Conversions need a connection (offline, or no
/// session) and what the last read of the server's list found.
@immutable
class ConversionsEmptyView {
  const ConversionsEmptyView({
    required this.needsConnection,
    required this.read,
  });

  final bool needsConnection;
  final ConversionsRead read;
}

final conversionsEmptyViewProvider = Provider<ConversionsEmptyView>((ref) {
  return ConversionsEmptyView(
    needsConnection:
        ref.watch(offlineModeProvider) || !ref.watch(hasSessionProvider),
    read: ref.watch(conversionsReadProvider),
  );
});

/// The Conversions page's input: Retry after a read that failed.
abstract interface class ConversionsPageControls {
  /// Reads the server's list of conversions again.
  Future<void> retry();
}

final conversionsPageControlsProvider = Provider<ConversionsPageControls>(
  ConversionsController.new,
);

class ConversionsController implements ConversionsPageControls {
  ConversionsController(this._ref);

  final Ref _ref;

  @override
  Future<void> retry() => _ref.read(conversionServiceProvider).refreshAll();
}

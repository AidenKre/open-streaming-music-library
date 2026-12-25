import 'package:frontend/models/app/sync_line.dart';
import 'package:riverpod/riverpod.dart';

/// The library sync for the place where the user asks for one: [SyncingLine]
/// from the press on, and [SyncFailedLine] also when the request ended before
/// any sync could begin.
class LibrarySyncRequest extends Notifier<SyncLine> {
  @override
  SyncLine build() => throw UnimplementedError();

  /// Starts one sync. Does nothing offline, while one runs or was asked for,
  /// and when only a reset of this device can help.
  Future<void> syncNow() => throw UnimplementedError();
}

final librarySyncRequestProvider =
    NotifierProvider.autoDispose<LibrarySyncRequest, SyncLine>(
      LibrarySyncRequest.new,
    );

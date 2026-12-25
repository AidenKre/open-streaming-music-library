import 'package:frontend/models/app/value_equal.dart';
import 'package:riverpod/riverpod.dart';

/// The cover disk cache as a person sees it.
final class CoverCacheStatus extends ValueEqual {
  const CoverCacheStatus({
    this.bytes,
    this.isClearing = false,
    this.clearFailed = false,
  });

  /// What the cached covers take; null while that is not known.
  final int? bytes;

  /// Until the size after it is read too.
  final bool isClearing;

  /// Whether the last Clear did not end well.
  final bool clearFailed;

  @override
  List<Object?> get fields => [bytes, isClearing, clearFailed];
}

/// Reads the size of the cache once somebody asks, and again after a [clear].
/// Its state is null without a disk cache.
class CoverCacheStatusNotifier extends Notifier<CoverCacheStatus?> {
  @override
  CoverCacheStatus? build() => throw UnimplementedError();

  /// Empties the cache. The covers of downloaded tracks are not in it and stay.
  /// Does nothing while an earlier Clear runs.
  Future<void> clear() => throw UnimplementedError();
}

final coverCacheStatusProvider =
    NotifierProvider.autoDispose<CoverCacheStatusNotifier, CoverCacheStatus?>(
      CoverCacheStatusNotifier.new,
    );

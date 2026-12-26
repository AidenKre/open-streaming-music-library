import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/cover_cache.dart';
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

/// Reads the size of the cache once somebody asks, after a [clear], and when it
/// is told to ([readAgain]).
/// Its state is null without a disk cache.
class CoverCacheStatusNotifier extends Notifier<CoverCacheStatus?> {
  @override
  CoverCacheStatus? build() {
    final cache = ref.watch(coverArtDiskCacheProvider);
    if (cache == null) return null;
    unawaited(_readSize(cache));
    return const CoverCacheStatus();
  }

  /// Empties the cache. The covers of downloaded tracks are not in it and stay.
  /// Does nothing while an earlier Clear runs.
  Future<void> clear() async {
    final cache = ref.read(coverArtDiskCacheProvider);
    final before = state;
    if (cache == null || before == null || before.isClearing) return;
    state = CoverCacheStatus(bytes: before.bytes, isClearing: true);
    var failed = false;
    try {
      await cache.clear();
    } catch (error) {
      _log('not cleared', error);
      failed = true;
    }
    if (!ref.mounted) return;
    final bytes = await _sizeOf(cache);
    if (!ref.mounted) return;
    state = CoverCacheStatus(bytes: bytes, clearFailed: failed);
  }

  /// Reads the size again, as covers are stored all the time. Until it is read
  /// the state stays. Does nothing while a [clear] runs, which reads it itself.
  void readAgain() {
    final cache = ref.read(coverArtDiskCacheProvider);
    if (cache == null || (state?.isClearing ?? false)) return;
    unawaited(_readSize(cache));
  }

  Future<void> _readSize(CoverDiskCache cache) async {
    final bytes = await _sizeOf(cache);
    if (!ref.mounted) return;
    // A Clear may have been pressed since.
    state = CoverCacheStatus(
      bytes: bytes,
      isClearing: state?.isClearing ?? false,
      clearFailed: state?.clearFailed ?? false,
    );
  }

  /// Null when it cannot be read.
  static Future<int?> _sizeOf(CoverDiskCache cache) async {
    try {
      return await cache.sizeInBytes();
    } catch (error) {
      _log('size not read', error);
      return null;
    }
  }

  static void _log(String what, Object error) => developer.log(
    'Cover cache: $what: ${error.runtimeType}',
    name: 'CoverCacheStatus',
  );
}

final coverCacheStatusProvider =
    NotifierProvider.autoDispose<CoverCacheStatusNotifier, CoverCacheStatus?>(
      CoverCacheStatusNotifier.new,
    );

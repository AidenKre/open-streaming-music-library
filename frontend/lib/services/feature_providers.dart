import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/app_info_service.dart';

/// One feature block as this scope knows it.
class AdvertisedFeature<T> {
  const AdvertisedFeature(this.block, {required this.fromCache});
  final T block;

  /// The block came from the cached blob or the built-in default, not from a
  /// server response on this read. A network runner must not start work on a
  /// `fromCache` block; the UI may show it.
  final bool fromCache;
}

/// The server advertises `uploads`, from a live answer or the cache (offline,
/// the page still shows cached statuses). False while loading, on error, or
/// with no block.
final uploadsAdvertisedProvider = Provider<bool>(
  (ref) => ref.watch(uploadsFeatureProvider).value != null,
);

/// Nothing is known about the server's features (no live answer and no
/// cached one): unknown, never "not offered".
class FeatureInfoUnknown implements Exception {
  const FeatureInfoUnknown();

  @override
  String toString() => 'FeatureInfoUnknown';
}

/// One provider for one advertised feature: [select] picks its block out of
/// the scope's app info. The answer is the block with its provenance, null
/// when the server answered without the block, and a [FeatureInfoUnknown]
/// error when nothing at all is known about the server (no live answer and no
/// cache): unknown, never "not offered".
FutureProvider<AdvertisedFeature<T>?> advertisedFeatureProvider<T>(
  T? Function(FeatureBlocks) select,
) => FutureProvider<AdvertisedFeature<T>?>(
  (ref) async {
    final info = await ref.watch(appInfoProvider.future);
    final block = select(info.features);
    if (block == null && info.isBuiltInDefault) {
      throw const FeatureInfoUnknown();
    }
    return block == null
        ? null
        : AdvertisedFeature(block, fromCache: info.fromCache);
  },
  // Unknown is an answer, not a transient failure: re-running cannot learn
  // more, so it must surface at once rather than sit in retry.
  retry: (count, error) => error is FeatureInfoUnknown
      ? null
      : ProviderContainer.defaultRetry(count, error),
);

/// `history`, or null when the server doesn't advertise it.
final historyFeatureProvider = advertisedFeatureProvider<HistoryFeature>(
  (features) => features.history,
);

/// `uploads`, or null when the server doesn't advertise it.
final uploadsFeatureProvider = advertisedFeatureProvider<UploadsFeature>(
  (features) => features.uploads,
);

/// `library_tools`, or null when the server doesn't advertise it.
final libraryToolsFeatureProvider =
    advertisedFeatureProvider<LibraryToolsFeature>(
      (features) => features.libraryTools,
    );

/// `integrations`, or null when the server doesn't advertise it.
final integrationsFeatureProvider =
    advertisedFeatureProvider<IntegrationsFeature>(
      (features) => features.integrations,
    );

/// A feature could not be read for background work: its provider failed or
/// did not answer in time. Each wiring maps this itself.
class FeatureUnread implements Exception {
  const FeatureUnread(this.cause);
  final Object cause;

  @override
  String toString() => 'FeatureUnread';
}

/// The one reader of a feature for background work: the provider's value
/// (null when the server answered without the block), or [FeatureUnread] on
/// any error or when no answer comes within 10 seconds.
Future<AdvertisedFeature<T>?> readFeature<T>(
  Ref ref,
  FutureProvider<AdvertisedFeature<T>?> provider,
) async {
  try {
    return await ref
        .read(provider.future)
        .timeout(const Duration(seconds: 10));
  } catch (e) {
    throw FeatureUnread(e);
  }
}

/// The server advertises `library_tools`, from a live answer or the cache.
/// False while loading, on error, or with no block.
final libraryToolsAdvertisedProvider = Provider<bool>(
  (ref) => ref.watch(libraryToolsFeatureProvider).value != null,
);

/// The block network work may act on: null when absent or `fromCache`. A
/// cached block may be shown but never starts a request.
T? featureForNetwork<T>(AdvertisedFeature<T>? advertised) =>
    advertised == null || advertised.fromCache ? null : advertised.block;

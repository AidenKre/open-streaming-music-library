import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/cover_cache.dart';
import 'package:frontend/services/settings_service.dart';

/// A load of a cover that was begun: the thumbnail asked for, and the size it
/// is to be decoded at.
typedef CoverLoad = ({int id, CoverSize? size, int? width, int? height});

/// Stands in for the cover cache. A cover loads until the test ends its load
/// with [arrive] or [fail]; those in [ready] are there at once.
class FakeCovers extends Fake implements CoverArtCacheManager {
  FakeCovers({this.ready = const {}}) {
    addTearDown(() {
      imageCache
        ..clear()
        ..clearLiveImages();
    });
  }

  final Map<int, ui.Image> ready;

  /// Every load that was begun, in order.
  final loads = <CoverLoad>[];

  /// The files of the drawn covers that are stored, by their key.
  final drawn = <String, Uint8List>{};

  /// How often the test has cleared the cache.
  @override
  int clears = 0;

  /// The files of drawn covers that were not kept, as the cache was cleared
  /// while they were drawn.
  final refused = <Uint8List>[];

  final _open = <int, List<Completer<ImageInfo>>>{};

  List<int> get loadedIds => [for (final load in loads) load.id];

  /// Ends the open loads of cover [id] with [picture].
  void arrive(int id, ui.Image picture) {
    for (final load in _close(id)) {
      load.complete(ImageInfo(image: picture.clone()));
    }
  }

  /// Ends the open loads of cover [id] with an error.
  void fail(int id) {
    for (final load in _close(id)) {
      load.completeError(StateError('cover $id is not reached'));
    }
  }

  List<Completer<ImageInfo>> _close(int id) =>
      _open.remove(id) ?? (throw StateError('Cover $id is not loading.'));

  Future<ImageInfo> _begin(CoverLoad load) {
    loads.add(load);
    if (ready[load.id] case final picture?) {
      return SynchronousFuture(ImageInfo(image: picture.clone()));
    }
    final open = Completer<ImageInfo>();
    _open.putIfAbsent(load.id, () => []).add(open);
    return open.future;
  }

  @override
  ImageProvider imageProvider(
    int coverArtId, {
    int? cacheWidth,
    int? cacheHeight,
    int retry = 0,
    CoverSize? size,
  }) => _FakeCover(this, (
    id: coverArtId,
    size: size,
    width: cacheWidth,
    height: cacheHeight,
  ), retry);

  @override
  String drawnCoverKey(
    int coverArtId, {
    required CoverStyle style,
    required DrawnCoverSize size,
  }) => coverCacheKey('$coverArtId', style: style, size: size);

  @override
  Future<Uint8List?> drawnCover(String key) async => drawn[key];

  @override
  Future<void> storeDrawnCover(
    String key,
    Uint8List file, {
    required int clearsBefore,
  }) async => clearsBefore == clears ? drawn[key] = file : refused.add(file);
}

/// The key in the image cache is as that of a real cover: another [retry] is
/// another picture, and one that failed is not kept.
class _FakeCover extends ImageProvider<_FakeCover> {
  const _FakeCover(this.covers, this.load, this.retry);

  final FakeCovers covers;
  final CoverLoad load;
  final int retry;

  @override
  Future<_FakeCover> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_FakeCover key, ImageDecoderCallback decode) {
    final picture = covers._begin(load);
    unawaited(picture.then((_) {}, onError: (_) => imageCache.evict(key)));
    return OneFrameImageStreamCompleter(picture);
  }

  @override
  bool operator ==(Object other) =>
      other is _FakeCover &&
      identical(other.covers, covers) &&
      other.load == load &&
      other.retry == retry;

  @override
  int get hashCode => Object.hash(covers, load, retry);
}

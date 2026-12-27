import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts the images made from now until the end of the test, and those of
/// them that still hold memory. The clones of an image are one image with it.
/// Reading the pixels of a painted picture makes an image too, so read [made]
/// before that.
class ImageLedger {
  ImageLedger() {
    FlutterMemoryAllocations.instance.addListener(_note);
    addTearDown(() => FlutterMemoryAllocations.instance.removeListener(_note));
  }

  final _firstHandles = <ui.Image>[];
  final _openHandles = <ui.Image>{};

  /// How many images were made.
  int get made => _firstHandles.length;

  /// The images that are not freed yet.
  List<ui.Image> get live => [
    for (final first in _firstHandles)
      if (_openHandles.any(first.isCloneOf)) first,
  ];

  void _note(ObjectEvent event) {
    final image = event.object;
    if (image is! ui.Image) return;
    switch (event) {
      case ObjectCreated():
        if (!_firstHandles.any(image.isCloneOf)) _firstHandles.add(image);
        _openHandles.add(image);
      case ObjectDisposed():
        _openHandles.remove(image);
    }
  }
}

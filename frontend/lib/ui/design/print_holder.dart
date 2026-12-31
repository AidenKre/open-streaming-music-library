import 'dart:ui' as ui;

/// Holds the images one part of a page shows. Equal prints of all holders are
/// one image, which is disposed when no holder has it any more.
class PrintHolder {
  static final _shared = <Object, _SharedPrint>{};

  Object? _look;
  final _held = <Object, ui.Image>{};

  /// The image of [plate] in [look], which together name all that it depends
  /// on. It comes from [print] when no holder has it. Another [look] than
  /// before gives back all the images of the old one.
  ui.Image hold(Object look, Object plate, ui.Image Function() print) {
    if (look != _look) {
      dispose();
      _look = look;
    }
    return _held[plate] ??= _take((look, plate), print);
  }

  /// Gives every image back.
  void dispose() {
    for (final plate in _held.keys) {
      _giveBack((_look, plate));
    }
    _held.clear();
  }

  static ui.Image _take(Object key, ui.Image Function() print) {
    final shared = _shared[key] ??= _SharedPrint(print());
    shared.holders++;
    return shared.image;
  }

  static void _giveBack(Object key) {
    final shared = _shared[key]!;
    if (--shared.holders > 0) return;
    _shared.remove(key);
    shared.image.dispose();
  }
}

class _SharedPrint {
  _SharedPrint(this.image);

  final ui.Image image;
  int holders = 0;
}

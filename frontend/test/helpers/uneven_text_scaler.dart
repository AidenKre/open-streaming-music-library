import 'package:flutter/widgets.dart';

/// Large system text as some systems have it: small letters grow by a fifth,
/// large ones not at all.
class UnevenTextScaler extends TextScaler {
  const UnevenTextScaler();

  @override
  double scale(double fontSize) => fontSize < 100 ? fontSize * 1.2 : fontSize;

  @override
  double get textScaleFactor => 1.2;
}

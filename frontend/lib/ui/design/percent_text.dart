import 'dart:math';

/// The [part] of something that is done, from 0 to 1, in whole percent: '45%'.
/// It is '100%' only when all is done.
String percentText(double part) {
  final percent = (part * 100).round();
  return '${part < 1 ? min(percent, 99) : percent}%';
}

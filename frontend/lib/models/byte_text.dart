// Text formatter for byte counts. Pure: no I/O, nothing from ui/. A size
// under 1,024 bytes is a number of bytes ("0 bytes", "1 byte", "1,023
// bytes"); from there on KB, MB and GB.
import 'package:frontend/models/count_text.dart';

String formatBytes(int bytes) {
  if (bytes < 1024) return countText(bytes, '1 byte', 'bytes');
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// [formatBytes] for a size told in passing: '1.5 GB', and from 10 on whole,
/// '352 MB'.
String formatBytesBriefly(int bytes) {
  if (bytes < 1024) return formatBytes(bytes);
  var (size, unit) = (bytes / 1024, 'KB');
  for (final larger in const ['MB', 'GB']) {
    // From 1,023.5 on it would round to 1,024 of this unit.
    if (size < 1023.5) break;
    (size, unit) = (size / 1024, larger);
  }
  final tenths = (size * 10).round();
  return tenths < 100 && tenths % 10 != 0
      ? '${tenths / 10} $unit'
      : '${formatCount(size.round())} $unit';
}

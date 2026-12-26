// Text formatters for byte counts. Pure: no I/O, nothing from ui/.
import 'package:frontend/models/count_text.dart';

/// A size in units of 1,024: "1,023 bytes", "1.5 KB", "5.00 GB". The server
/// writes sizes the same way.
String formatBytes(int bytes) {
  if (bytes < 1024) return countText(bytes, '1 byte', 'bytes');
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// A size told in passing, in units of 1,000 as the settings of phones and
/// computers count storage: '1.5 GB', and from 10 on whole, '352 MB'. Megabytes
/// below 10 keep a 0 after the point, so that '7.0 MB' lines up with '7.4 MB'.
String formatBytesBriefly(int bytes) {
  if (bytes < 1000) return countText(bytes, '1 byte', 'bytes');
  var (size, unit) = (bytes / 1000, 'KB');
  for (final larger in const ['MB', 'GB', 'TB']) {
    // From 999.5 on it would round to 1,000 of this unit.
    if (size < 999.5) break;
    (size, unit) = (size / 1000, larger);
  }
  final tenths = (size * 10).round();
  return tenths < 100 && (unit == 'MB' || tenths % 10 != 0)
      ? '${tenths / 10} $unit'
      : '${formatCount(size.round())} $unit';
}

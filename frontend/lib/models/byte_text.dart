// Text formatter for byte counts. Pure: no I/O, nothing from ui/. A size
// under 1,024 bytes is a number of bytes ("0 bytes", "1 byte", "1,023
// bytes"); from there on KB, MB and GB.
import 'package:frontend/models/count_text.dart';

/// What a download that found no room on the device says.
const notEnoughSpaceMessage =
    'Not enough space on this device. Downloads are paused.';

String formatBytes(int bytes) {
  if (bytes < 1024) return countText(bytes, '1 byte', 'bytes');
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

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
String formatBytesBriefly(int bytes) => throw UnimplementedError();

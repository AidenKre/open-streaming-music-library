import 'package:flutter/widgets.dart';
import 'package:frontend/models/downloads_usage.dart';

/// The room that the downloads take on this device. What is not known of it is
/// left out.
class DownloadsUsageSection extends StatelessWidget {
  const DownloadsUsageSection(
    this.usage, {
    super.key,
    required this.volumeBytes,
    required this.isWide,
  });

  /// Of at least one track.
  final DownloadsUsage usage;
  final int? volumeBytes;

  /// Whether it is a block with a bar, or else one line.
  final bool isWide;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

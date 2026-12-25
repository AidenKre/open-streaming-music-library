import 'package:flutter/widgets.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/value_with_bar.dart';
import 'package:frontend/ui/design/osml_theme.dart';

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

  static const _title = 'On this device';

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final muted = osml.type(.detail).copyWith(color: osml.color(.textMuted));
    final room = usage.roomText(volumeBytes: volumeBytes);
    if (!isWide) {
      final facts = [countText(usage.trackCount, '1 track', 'tracks'), ?room];
      return Text(
        '${facts.join(RowWords.betweenFacts)} on this device',
        style: muted,
      );
    }
    return ValueWithBar(
      name: _title,
      title: Text(
        _title,
        style: osml
            .type(.title)
            .copyWith(color: osml.color(.text), fontWeight: FontWeight.w600),
      ),
      value: room,
      share: usage.shareOf(volumeBytes: volumeBytes),
      note: Text(usage.tracksText, style: muted),
    );
  }
}

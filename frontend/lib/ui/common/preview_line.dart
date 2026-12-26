import 'package:flutter/widgets.dart';
import 'package:frontend/models/audio_preview.dart';

/// The player line of one previewed file.
class PreviewLine extends StatelessWidget {
  const PreviewLine({
    super.key,
    required this.name,
    required this.preview,
    required this.length,
    required this.canPlay,
    required this.onPress,
    required this.onSeek,
  });

  final String name;
  final PreviewState preview;
  final Duration? length;
  final bool canPlay;
  final VoidCallback onPress;
  final ValueChanged<Duration> onSeek;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';

/// The downloads whose file does not play, as one sliver.
class DamagedDownloadsSection extends StatelessWidget {
  const DamagedDownloadsSection(
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  /// With at least one damaged download.
  final DownloadsState state;
  final DownloadsCommands commands;
  final DownloadsMeasures measures;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

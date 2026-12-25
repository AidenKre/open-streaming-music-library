import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/section.dart';

/// The page of the downloads: 'Active', 'Queued' and 'Finished' with Clear,
/// each a [Section] while it has a row, and each download a [JobRow]. On a
/// wide layout Finished stands right of the other two, else below them.
///
/// Under the title stand how many tracks run and wait, also when that is none,
/// and the quality set for new downloads: '3 active · 8 queued · 192 kbps'.
/// While offline, [downloadsOfflineMessage] stands between that and the lists.
///
/// The details of a row, on a wide layout and, where that is another order, on
/// a compact one; what is not known is left out:
///
/// - active: 'Lantern Coast · 3.4 MB of 5.6 MB', compact '3.4 MB of 5.6 MB ·
///   Lantern Coast'; until some of it has come only '5.6 MB';
/// - queued: 'Lantern Coast · 5.9 MB', compact '5.9 MB · Lantern Coast';
/// - an album's: 'Album · 6 of 9 tracks · 32 MB', or 'Album · 6 tracks' while
///   the album's own number is not known;
/// - saved: 'Mira Velde · 5.2 MB · 192 kbps', compact '5.2 MB · 192 kbps · Mira
///   Velde';
/// - failed: its message alone.
///
/// Where the original does not play here, the quality is '192 kbps (this device
/// can’t play ALAC)', and a row that runs or waits has it too, after the size.
class DownloadsPage extends ConsumerWidget {
  const DownloadsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

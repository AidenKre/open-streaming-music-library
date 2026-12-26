import 'package:flutter/widgets.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/fact_lines.dart';
import 'package:frontend/features/settings/view/settings_value_row.dart';
import 'package:frontend/features/settings/view/sync_storage_measures.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';

/// The room that the downloads take, the name of the server and how many
/// tracks are downloaded.
class StorageSection extends StatelessWidget {
  const StorageSection(this.state, {super.key, required this.measures});

  final SyncStorageState state;
  final SyncStorageMeasures measures;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Section('Storage'),
      SizedBox(height: measures.aboveUsage),
      if (state.usage case final usage?)
        Padding(
          padding: EdgeInsets.only(
            left: SyncStorageMeasures.beforeUsage,
            right: measures.afterUsage,
            bottom: measures.belowUsage,
          ),
          child: _usage(usage),
        ),
      Padding(
        padding: EdgeInsets.only(
          left: measures.beforeStorageLine,
          right: measures.afterLine,
        ),
        child: FactLines([
          if (state.serverName case final name?)
            LabelledFacts('Server', [name]),
          if (state.usage case final usage?)
            LabelledFacts('Downloads', [
              MediaKind.tracks.countLine(usage.trackCount),
            ]),
        ], betweenLines: measures.betweenLines),
      ),
      SizedBox(height: measures.belowStorage),
    ],
  );

  Widget _usage(DownloadsUsage usage) {
    final control = ValueControl(
      value: usage.roomText(volumeBytes: state.volumeBytes),
      share: usage.shareOf(volumeBytes: state.volumeBytes),
    );
    return SettingsValueRow(
      SettingsRowState(
        id: 'storage',
        title: DownloadsUsage.title,
        control: control,
      ),
      control,
      subtitle: usage.trackCount == 0 ? null : usage.tracksText,
      searched: '',
    );
  }
}

/// The albums whose downloads take the most room, and the way to all of them.
class LargestAlbumsSection extends StatelessWidget {
  const LargestAlbumsSection(
    this.albums, {
    super.key,
    required this.measures,
    required this.onOpenDownloaded,
  });

  final LargestAlbums albums;
  final SyncStorageMeasures measures;
  final VoidCallback onOpenDownloaded;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Section('Downloaded, by album', note: 'Largest first'),
      Padding(
        padding: EdgeInsets.only(
          left: measures.beforeStorageLine,
          top: measures.aboveAlbums,
          right: measures.afterLine,
        ),
        child: FactLines(albums.albums, betweenLines: measures.betweenLines),
      ),
      SizedBox(height: context.osml.space(.xs)),
      Row(
        children: [
          Expanded(
            child: albums.moreCount == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding: EdgeInsets.only(left: measures.beforeMore),
                    child: Text(
                      countText(
                        albums.moreCount,
                        '1 more album',
                        'more albums',
                      ),
                      style: context.osml
                          .type(.detail)
                          .copyWith(color: context.osml.color(.textMuted)),
                    ),
                  ),
          ),
          Button(
            label: 'Open Downloaded',
            kind: .textOnly,
            sign: .forward,
            onTap: onOpenDownloaded,
          ),
        ],
      ),
    ],
  );
}

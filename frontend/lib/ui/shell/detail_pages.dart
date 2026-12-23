import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/widgets/list_status_message.dart';

/// The old track list of [album] under an `AppBar` with Back and the album's
/// name, which it reads from `albumSummaryProvider`.
///
/// Until that has answered, the bar has no name and nothing is below it. While
/// the library does not have the album, `albumGoneMessage` stands in place of
/// the list; after a failed read, a `LoadFailureNotice` that reads again.
class AlbumDetailPage extends ConsumerWidget {
  const AlbumDetailPage(this.album, {super.key});

  final AlbumScope album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = albumSummaryProvider(album);
    final read = ref.watch(provider);
    return _DetailPage(
      read: read,
      name: switch (read.value) {
        null => null,
        final summary => albumDetailTitle(summary.album),
      },
      goneMessage: albumGoneMessage,
      onRetry: () => ref.invalidate(provider),
      list: TracksPage.album(album),
    );
  }
}

/// The old album grid of [artist] under a bar with Back and the artist's name,
/// as [AlbumDetailPage] is for an album: it reads `artistSummaryProvider` and
/// says `artistGoneMessage`.
class ArtistDetailPage extends ConsumerWidget {
  const ArtistDetailPage(this.artist, {super.key});

  final ArtistScope artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = artistSummaryProvider(artist.artistId);
    final read = ref.watch(provider);
    return _DetailPage(
      read: read,
      name: read.value?.artist.name,
      goneMessage: artistGoneMessage,
      onRetry: () => ref.invalidate(provider),
      list: AlbumsPage(artistId: artist.artistId),
    );
  }
}

/// [list] under the [name] of its item, once [read] has found that.
class _DetailPage extends StatelessWidget {
  const _DetailPage({
    required this.read,
    required this.name,
    required this.goneMessage,
    required this.onRetry,
    required this.list,
  });

  final AsyncValue<Object?> read;

  /// Null: not read, or gone.
  final String? name;

  final String goneMessage;
  final VoidCallback onRetry;
  final Widget list;

  @override
  Widget build(BuildContext context) {
    final name = this.name;
    return Scaffold(
      appBar: AppBar(title: name == null ? null : Text(name)),
      body: _buildBody(),
    );
  }

  Widget? _buildBody() {
    if (read.isGone) return ListStatusMessage(goneMessage);
    if (read.hasValue) return list;
    return read.hasError ? LoadFailureNotice(onRetry: onRetry) : null;
  }
}

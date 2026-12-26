import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/widgets/list_status_message.dart';

/// The old album grid of [artist] under an `AppBar` with Back and the artist's
/// name, which it reads from `artistSummaryProvider`.
///
/// Until that has answered, the bar has no name and nothing is below it. While
/// the library does not have the artist, `artistGoneMessage` stands in place of
/// the grid; after a failed read, a `LoadFailureNotice` that reads again.
class ArtistDetailPage extends ConsumerWidget {
  const ArtistDetailPage(this.artist, {super.key});

  final ArtistScope artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = artistSummaryProvider(artist.artistId);
    final read = ref.watch(provider);
    final name = read.value?.artist.name;
    return Scaffold(
      appBar: AppBar(title: name == null ? null : Text(name)),
      body: switch (read) {
        _ when read.isGone => const ListStatusMessage(artistGoneMessage),
        _ when read.hasValue => AlbumsPage(artistId: artist.artistId),
        _ when read.hasError => LoadFailureNotice(
          onRetry: () => ref.invalidate(provider),
        ),
        _ => null,
      },
    );
  }
}

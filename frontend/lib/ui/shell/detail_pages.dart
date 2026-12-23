import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';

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
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

/// The old album grid of [artist] under a bar with Back and the artist's name,
/// as [AlbumDetailPage] is for an album: it reads `artistSummaryProvider` and
/// says `artistGoneMessage`.
class ArtistDetailPage extends ConsumerWidget {
  const ArtistDetailPage(this.artist, {super.key});

  final ArtistScope artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

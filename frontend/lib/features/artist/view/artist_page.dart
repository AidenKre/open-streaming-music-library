import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/library_scope.dart';

/// The page of [artist].
class ArtistPage extends ConsumerWidget {
  const ArtistPage({super.key, required this.artist});

  final ArtistScope artist;

  /// The key of the row or card of the item [id] in [section]. A single stands
  /// in two sections of the overview.
  static Key rowKey(ArtistSection section, String id) =>
      ValueKey('artist.${section.name}.$id');

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

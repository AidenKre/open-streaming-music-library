import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:riverpod/riverpod.dart';

/// Reads an album or an artist for its Get info page.
class CollectionInfoRepository {
  const CollectionInfoRepository(AppDatabase db, BrowseRepository browse);

  /// The live album or artist [opened]. Once the library has it no more, the
  /// one that lists most of the tracks it had: an edit can give them another
  /// album or artist. Null while the library has neither.
  Stream<CollectionInfo?> watch(CollectionScope opened) =>
      throw UnimplementedError();
}

final collectionInfoRepositoryProvider = Provider<CollectionInfoRepository>(
  (ref) => CollectionInfoRepository(
    ref.watch(databaseProvider),
    ref.watch(browseRepositoryProvider),
  ),
);

/// [CollectionInfoRepository.watch], while something listens.
final collectionInfoProvider = StreamProvider.autoDispose
    .family<CollectionInfo?, CollectionScope>(
      (ref, opened) =>
          ref.watch(collectionInfoRepositoryProvider).watch(opened),
    );

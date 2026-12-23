import 'package:riverpod/riverpod.dart';

/// How many possible duplicates are open on the server; null while that is
/// not known.
final possibleDuplicatesCountProvider = FutureProvider.autoDispose<int?>(
  (ref) => throw UnimplementedError(),
);

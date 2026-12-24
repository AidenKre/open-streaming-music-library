import 'package:riverpod/riverpod.dart';

/// Whether this device is known to hold the whole library, so that no tracks
/// here means an empty library: a complete sync has finished, and none runs or
/// has failed since. Null while it is not known whether one ever finished.
final hasWholeLibraryProvider = Provider<bool?>(
  (ref) => throw UnimplementedError(),
);

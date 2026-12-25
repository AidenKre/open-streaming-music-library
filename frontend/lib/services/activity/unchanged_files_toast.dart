import 'package:riverpod/riverpod.dart';

/// Tells the person, in one toast, that edits meant for the files of these
/// tracks are saved in the library only.
final unchangedFilesToastProvider =
    Provider<void Function(Set<String> trackUuids)>(
      (ref) => throw UnimplementedError(),
    );

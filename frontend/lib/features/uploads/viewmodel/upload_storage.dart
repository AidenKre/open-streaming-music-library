import 'package:frontend/features/uploads/viewmodel/upload_storage_state.dart';
import 'package:riverpod/riverpod.dart';

/// The storage-limit card of the Uploads page; null while it has no line.
final uploadStorageProvider = Provider.autoDispose<UploadStorageState?>(
  (ref) => throw UnimplementedError(),
);

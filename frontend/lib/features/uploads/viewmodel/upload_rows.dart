import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:riverpod/riverpod.dart';

final uploadRowProvider = Provider.autoDispose
    .family<UploadRowSlot, UploadRowPlace>(
      (ref, place) => throw UnimplementedError(),
    );

final uploadSentProvider = Provider.autoDispose
    .family<UploadSent, UploadRowPlace>(
      (ref, place) => throw UnimplementedError(),
    );

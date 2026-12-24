import 'dart:async';

import 'package:frontend/models/app/value_equal.dart';
import 'package:riverpod/riverpod.dart';

/// What the server last said of the batches this app asks about, by batch id.
final class FollowedBatchEdits extends ValueEqual {
  FollowedBatchEdits({
    Map<String, double> progress = const {},
    Map<String, int?> filesLeft = const {},
  }) : progress = Map.unmodifiable(progress),
       filesLeft = Map.unmodifiable(filesLeft);

  /// 0 to 1, of those that run in the background. One the server has not
  /// answered for yet is left out.
  final Map<String, double> progress;

  /// How many files the server has still to write for each saved one; null
  /// until it has said.
  final Map<String, int?> filesLeft;

  @override
  List<Object?> get fields => [progress, filesLeft];
}

class FollowedBatchEditsNotifier extends Notifier<FollowedBatchEdits> {
  @override
  FollowedBatchEdits build() => FollowedBatchEdits();

  void set(FollowedBatchEdits value) => state = value;
}

final followedBatchEditsProvider =
    NotifierProvider<FollowedBatchEditsNotifier, FollowedBatchEdits>(
      FollowedBatchEditsNotifier.new,
    );

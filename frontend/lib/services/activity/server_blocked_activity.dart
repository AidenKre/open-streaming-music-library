import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:riverpod/riverpod.dart';

/// The server refuses this app, for whatever reason.
final serverBlockedActivityProvider = Provider<List<ActivityItem>>((ref) {
  final texts = serverBlockedTexts(
    ref.watch(libraryToolsServerBlockedProvider),
  );
  return [
    if (texts != null)
      ActivityItem(
        id: 'server:blocked',
        kind: ActivityKind.serverBlocked,
        severity: ActivitySeverity.error,
        title: texts.title,
        detail: texts.detail,
        destination: const OpenChangeServer(),
        endedTitle: 'The server accepts this app again',
        isWork: false,
      ),
  ];
});

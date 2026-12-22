import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/services/activity/conversion_activity.dart';
import 'package:frontend/services/activity/download_activity.dart';
import 'package:frontend/services/activity/upload_activity.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';
import 'package:riverpod/riverpod.dart';

/// The adapter of [kind], which gives its items whose condition holds now.
Provider<List<ActivityItem>> _sourceOf(ActivityKind kind) => switch (kind) {
  ActivityKind.upload => uploadActivityProvider,
  ActivityKind.deletion => deletionActivityProvider,
  ActivityKind.conversion => conversionActivityProvider,
  ActivityKind.download => downloadActivityProvider,
};

/// The adapter of every kind, in the order of [ActivityKind].
final activitySourcesProvider = Provider<List<Provider<List<ActivityItem>>>>(
  (ref) => [for (final kind in ActivityKind.values) _sourceOf(kind)],
);

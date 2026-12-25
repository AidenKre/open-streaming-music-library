import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';

/// The queue in one of its places, as a sliver of the scroll view it stands in.
class QueueSection extends ConsumerStatefulWidget {
  const QueueSection({super.key, required this.placement, this.topInset = 0});

  final QueuePlacement placement;

  /// How much of the top of the scroll view something else covers, besides what
  /// the slivers before this one keep there.
  final double topInset;

  @override
  ConsumerState<QueueSection> createState() => _QueueSectionState();
}

class _QueueSectionState extends ConsumerState<QueueSection> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

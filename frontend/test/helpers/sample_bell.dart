import 'package:flutter/widgets.dart';
import 'package:frontend/features/notifications/notifications.dart';

void _ignore() {}

/// The bell of the frame, with the [count] of what is new when there is any.
class SampleBell extends StatelessWidget {
  const SampleBell({super.key, this.count});

  final int? count;

  @override
  Widget build(BuildContext context) => Bell(count: count, onTap: _ignore);
}

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';

/// What is known of [track]: its tags, which can be edited here, and the facts
/// of its files.
class GetInfoPage extends ConsumerWidget {
  const GetInfoPage({super.key, required this.track});

  final TrackScope track;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

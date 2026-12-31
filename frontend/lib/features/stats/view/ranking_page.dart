import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';

/// The whole ranking of the tracks, artists or albums of a period, with Play
/// and Shuffle above it.
class RankingPage extends ConsumerWidget {
  const RankingPage(this.destination, {super.key});

  final OpenRanking destination;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

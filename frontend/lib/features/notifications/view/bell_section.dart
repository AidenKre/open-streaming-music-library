import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class Bell extends StatelessWidget {
  const Bell({super.key, required this.count, required this.onTap});

  final int? count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

class BellSection extends ConsumerWidget {
  const BellSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      throw UnimplementedError();
}

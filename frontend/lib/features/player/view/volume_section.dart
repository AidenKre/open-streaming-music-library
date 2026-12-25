import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class VolumeSection extends ConsumerStatefulWidget {
  const VolumeSection({super.key, required this.controls});

  final Widget controls;

  @override
  ConsumerState<VolumeSection> createState() => _VolumeSectionState();
}

class _VolumeSectionState extends ConsumerState<VolumeSection> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

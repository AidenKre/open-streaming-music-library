import 'package:file/memory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'render_capture.dart';

class _Probe extends StatefulWidget {
  const _Probe({required this.onInit, required this.onBuild});

  final VoidCallback onInit;
  final void Function(BuildContext context) onBuild;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) {
    widget.onBuild(context);
    return const SizedBox();
  }
}

void main() {
  testWidgets('each width and scale starts from a new tree', (tester) async {
    var inits = 0;
    final seen = <(double, double)>{};

    await captureRenders(
      tester,
      page: 'probe',
      state: 'ready',
      widths: const [400, 900],
      textScales: const [1, 1.3],
      environment: const {},
      fileSystem: MemoryFileSystem(),
      builder: (context) => MaterialApp(
        home: _Probe(
          onInit: () => inits++,
          onBuild: (context) => seen.add((
            MediaQuery.sizeOf(context).width,
            MediaQuery.textScalerOf(context).scale(10) / 10,
          )),
        ),
      ),
    );

    expect(inits, 4);
    expect(seen, {(400.0, 1.0), (400.0, 1.3), (900.0, 1.0), (900.0, 1.3)});
  });
}

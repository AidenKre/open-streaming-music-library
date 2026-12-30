import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/fake_covers.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/print_stage.dart';
import 'cover_stage.dart';

void main() {
  _printsTests();
}

void _printsTests() {
  testWidgets('the prints of a CoverScope run under another provider scope '
      'too', (tester) async {
    final prints = HeldPrints();

    await tester.pumpWidget(
      ProviderScope(
        child: CoverScope(
          covers: FakeCovers(ready: {1: stripes()}),
          offline: TestOffline(false),
          style: .asciiFullColor,
          prints: prints.run,
          child: const PrintStage(
            tokens: OsmlTokens.dark,
            children: [Positioned(width: 60, height: 60, child: Cover(1))],
          ),
        ),
      ),
    );

    await runAsyncUntil(
      tester,
      () => prints.jobs.isNotEmpty,
      reason: 'the print to begin',
    );
  });
}

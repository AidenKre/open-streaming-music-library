import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';

import 'page_stage.dart';

void main() {
  _otherHeightTests();
}

/// A page with an end of its own header that is [height] high.
PageSpec _pageWith({required double height}) => PageSpec(
  exit: .back,
  headerEnd: part('header end', height: height),
  slimHead: PageSlimHead(title: 'Salt and Signal', buttons: [part('slim')]),
  body: [pageRows(400)],
);

void _otherHeightTests() {
  testWidgets('while the slim head is shown the list stays where it is when '
      'the header gets another height', (tester) async {
    final stage = PageStage(tester);
    await stage.show(_pageWith(height: 500));
    // The last place is right after the slim head has come.
    for (final offset in [900.0, 505.0]) {
      await stage.scrollTo(offset);
      expect(isSeen('slim'), isTrue);
      final place = tester.getRect(rowAt(9));

      for (final height in [380.0, 500.0]) {
        await stage.show(_pageWith(height: height));
        await tester.pump();
        expect(tester.getRect(rowAt(9)), place, reason: '$height at $offset');
        expect(isSeen('slim'), isTrue, reason: '$height at $offset');
      }
    }
  });
}

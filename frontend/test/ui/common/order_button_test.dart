import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/ui/common/order_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
}

void _labelTests() {
  testWidgets('a roomy button says Sort before an order that has room after '
      'it, and only the order otherwise, as wide for each', (tester) async {
    for (final (order, label) in const [
      ('Date added', 'Sort: Date added'),
      ('Album title', 'Album title'),
    ]) {
      await showRowIn(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: OrderButton(
            sorts: [(sort: LibrarySort.title, label: order)],
            chosen: .title,
            isWide: false,
            saysSort: true,
            isRoomy: true,
            onChosen: (_) {},
          ),
        ),
        width: 390,
        screenWidth: 390,
      );
      expect(spokenLabels(tester), [label]);
      expect(tester.getSize(find.byType(OrderButton)).width, 192);
    }
  });
}

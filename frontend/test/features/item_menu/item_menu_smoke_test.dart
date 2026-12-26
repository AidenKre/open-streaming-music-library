import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/item_menu/view/item_menu_view.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/fake_item_menu_commands.dart';
import '../../helpers/page_smoke.dart';
import 'item_menu_samples.dart';
import 'item_menu_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  testWidgets(
    'the item menu holds in each state, at every width and size of text',
    (tester) => smokePage<ItemMenuState>(
      tester,
      page: const Align(
        alignment: .topLeft,
        child: ItemMenu(LibraryItemSubject(ArtistScope(artistId: 4))),
      ),
      states: {
        for (final isAnchored in [true, false]) ...{
          for (final MapEntry(key: name, value: sample) in menuSamples.entries)
            '$name, anchored: $isAnchored': sample.state(
              isAnchored: isAnchored,
            ),
          'not read, anchored: $isAnchored': ItemMenuState(
            head: null,
            actions: const [ItemAction(.play, label: 'Play', isOff: true)],
            isAnchored: isAnchored,
            isOpen: true,
          ),
        },
      },
      // The menu has no LoadStatus: it opens with what is known, and closes
      // when its item is gone.
      statusOf: null,
      overridesFor: (state) =>
          itemMenuFakes(FakeItemMenuCommands(), (_) => state),
    ),
  );
}

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

/// A cover that notes in [loads] each time it is put on the page anew, when a
/// real one asks for its picture.
class _Cover extends StatefulWidget {
  const _Cover(this.loads);

  final List<String> loads;

  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  @override
  void initState() {
    super.initState();
    widget.loads.add('load');
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
}

void _labelTests() {
  testWidgets('the cover of a card is loaded once, though its label "Playing" '
      'gives way to a mouse and comes and goes with the music', (tester) async {
    final loads = <String>[];
    Future<void> show({required bool isPlaying}) => showTile(
      tester,
      .album,
      sampleTile(
        .album,
        RowReports(),
        cover: _Cover(loads),
        isPlaying: isPlaying,
      ),
    );
    final label = contains('PLAYING');

    await show(isPlaying: true);
    expect(typedOnRow(tester), label);

    final mouse = await hoverOver(tester, TileKind.album.sampleName);
    expect(typedOnRow(tester), isNot(label));
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(typedOnRow(tester), label);

    await show(isPlaying: false);
    expect(typedOnRow(tester), isNot(label));
    await show(isPlaying: true);
    expect(typedOnRow(tester), label);
    expect(loads, ['load']);
  });
}

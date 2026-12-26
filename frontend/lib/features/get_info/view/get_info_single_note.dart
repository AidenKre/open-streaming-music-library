import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/muted_detail.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/typed_frame.dart';

/// Why a single has no track and no disc number; on a wide layout in a frame,
/// in the place of the two fields.
class SingleNote extends StatelessWidget {
  const SingleNote({super.key});

  static const _compact =
      'No track or disc number: a single has no album. Type an album name to '
      'move it into that album.';
  static const _wide =
      'None: a single has no album, so no track or disc number. Type an album '
      'name to move it into that album.';

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) => layout.responsive(
      compact: const Padding(
        padding: EdgeInsets.only(
          left: GetInfoMeasures.sentenceInset,
          right: GetInfoMeasures.sentenceInset,
          top: GetInfoMeasures.aboveNote,
          bottom: GetInfoMeasures.belowNote,
        ),
        child: MutedDetail(_compact),
      ),
      wide: const Padding(
        padding: EdgeInsets.only(top: GetInfoMeasures.aboveSingleBox),
        child: Box(
          marks: FrameMarks.sparse,
          color: .border,
          seed: 41,
          child: Padding(
            padding: EdgeInsets.only(
              left: GetInfoMeasures.singleBoxLeft,
              right: GetInfoMeasures.singleBoxRight,
              top: GetInfoMeasures.singleBoxEnds,
              bottom: GetInfoMeasures.singleBoxEnds,
            ),
            child: Column(
              crossAxisAlignment: .stretch,
              spacing: 10,
              children: [
                SpacedCapitals('Track · Disc', ink: .textMuted),
                MutedDetail(_wide),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

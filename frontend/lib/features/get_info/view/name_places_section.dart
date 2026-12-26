import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/features/get_info/view/muted_detail.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Where a new name of an artist shows: on a wide layout each album and the
/// singles, else one sentence.
class NamePlacesSection extends StatelessWidget {
  const NamePlacesSection(this.places, {super.key});

  final NamePlaces places;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) =>
        layout.responsive(compact: _buildSentence(), wide: _buildRows()),
  );

  Widget _buildSentence() => switch (namePlacesSentence(places)) {
    null => const SizedBox.shrink(),
    final sentence => Padding(
      padding: const EdgeInsets.only(
        left: GetInfoMeasures.sentenceInset,
        right: GetInfoMeasures.sentenceInset,
        top: GetInfoMeasures.abovePlacesSentence,
      ),
      child: MutedDetail(sentence),
    ),
  };

  Widget _buildRows() => Column(
    crossAxisAlignment: .stretch,
    children: [
      const SizedBox(height: GetInfoMeasures.abovePlaces),
      const Section('Where the name changes'),
      const SizedBox(height: GetInfoMeasures.abovePlaces),
      for (final (index, album) in places.albums.indexed)
        _PlaceRow(
          mark: ItemCover(
            tapeInk: null,
            seed: index,
            child: Cover(album.coverArtId, seed: index),
          ),
          name: album.title,
          detail: joinKnownFacts([
            album.year?.toString(),
            MediaKind.tracks.countLine(album.trackCount),
          ], separator: RowWords.betweenFacts)!,
          wordsDrop: GetInfoMeasures.albumWordsDrop,
        ),
      if (places.singleCount > 0)
        _PlaceRow(
          mark: const ExcludeSemantics(
            child: Padding(
              padding: EdgeInsets.only(
                left: GetInfoMeasures.singlesSignInset,
                top: GetInfoMeasures.singlesSignInset,
              ),
              child: Align(
                alignment: .topLeft,
                child: Sign(.pending, label: 'Singles', ink: .textMuted),
              ),
            ),
          ),
          wordsDrop: GetInfoMeasures.singlesWordsDrop,
          name: 'Singles',
          detail: MediaKind.tracks.countLine(places.singleCount),
        ),
    ],
  );
}

class _PlaceRow extends StatelessWidget {
  const _PlaceRow({
    required this.mark,
    required this.name,
    required this.detail,
    required this.wordsDrop,
  });

  /// The cover, or the sign in its place.
  final Widget mark;
  final String name;
  final String detail;
  final double wordsDrop;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: GetInfoMeasures.placeRow),
        child: Row(
          crossAxisAlignment: .start,
          children: [
            Padding(
              padding: const EdgeInsets.only(
                left: GetInfoMeasures.sentenceInset,
              ),
              child: SizedBox.square(
                dimension: GetInfoMeasures.placeCover,
                child: mark,
              ),
            ),
            const SizedBox(width: GetInfoMeasures.afterPlaceCover),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: wordsDrop),
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: .ellipsis,
                  style: osml
                      .type(.body)
                      .copyWith(
                        color: osml.color(.text),
                        fontWeight: FontWeight.w500,
                      ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.only(top: wordsDrop),
              child: Text(
                detail,
                style: osml
                    .type(.detail)
                    .copyWith(color: osml.color(.textMuted)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

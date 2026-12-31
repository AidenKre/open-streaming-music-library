import 'package:flutter/widgets.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The heading of a section of the overview: its name, how many it has and '>',
/// as one button that opens the full list. Without [onTap], for an empty
/// section, it is no button and has no '>'.
///
/// It is 44 pixels high. Its first letter begins [reach] pixels after the left
/// edge of its box, which takes the press there too.
class ArtistSectionHeading extends StatelessWidget {
  const ArtistSectionHeading(
    this.section, {
    super.key,
    required this.count,
    required this.isWide,
    required this.onTap,
  });

  final ArtistSection section;

  /// Null while not known.
  final int? count;
  final bool isWide;
  final VoidCallback? onTap;

  static const _height = 44.0;
  static const reach = 6.0;
  static const _reachAtEnd = 12.0;
  static const _gap = 12.0;
  static const _beforeSign = 8.0;
  static const _loweredBy = 5.0;
  static const _loweredOnWide = 8.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Align(
      alignment: .centerLeft,
      heightFactor: 1,
      child: SizedBox(
        height: _height,
        child: switch (onTap) {
          null => _row(context),
          final onTap => Pressable(
            onTap: onTap,
            builder: (context, states) => Semantics(
              button: true,
              header: true,
              label: _spoken,
              excludeSemantics: true,
              child: PressedGround(
                isPressed: states.contains(WidgetState.pressed),
                child: _row(context),
              ),
            ),
          ),
        },
      ),
    ),
  );

  /// 'See all 5 albums'.
  String get _spoken => switch (count) {
    null => 'See all ${section.label.toLowerCase()}',
    final count => 'See all ${section.kind.countLine(count)}',
  };

  String? get _count => count == null ? null : formatCount(count!);

  /// The small letters stand a little below the middle of the large ones.
  Widget _lowered(Widget part) => Padding(
    padding: EdgeInsets.only(top: isWide ? _loweredOnWide : _loweredBy),
    child: part,
  );

  Widget _row(BuildContext context) => Row(
    mainAxisSize: .min,
    children: [
      const SizedBox(width: reach),
      Flexible(
        child: Display(
          section.label,
          step: isWide ? .heading : .headingCompact,
          maxLines: 1,
        ),
      ),
      if (_count case final count?) ...[
        const SizedBox(width: _gap),
        _lowered(
          Text(
            count,
            style: context.osml
                .type(.body)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        ),
      ],
      if (onTap != null) ...[
        const SizedBox(width: _beforeSign),
        _lowered(Sign(.forward, label: _spoken, ink: .firstInk)),
        const SizedBox(width: _reachAtEnd),
      ],
    ],
  );
}

/// What a section without a row shows: the place of a cover that is not there,
/// 'No albums' and, where there is more to say, a [reason].
class EmptyArtistSection extends StatelessWidget {
  const EmptyArtistSection(this.section, {super.key, this.reason});

  final ArtistSection section;
  final String? reason;

  static const _place = 44.0;
  static const _gap = 16.0;
  static const _aboveWords = 1.0;
  static const _aboveReason = 3.5;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
      child: Row(
        crossAxisAlignment: .start,
        children: [
          const ExcludeSemantics(
            child: CrossedCoverPlace(size: _place, isTaped: false),
          ),
          const SizedBox(width: _gap),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: _aboveWords),
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Text(
                    section.emptyLabel,
                    style: osml
                        .type(.body)
                        .copyWith(
                          color: osml.color(.text),
                          fontWeight: const FontWeight(560),
                        ),
                  ),
                  if (reason case final reason?) ...[
                    const SizedBox(height: _aboveReason),
                    Text(
                      reason,
                      style: osml
                          .type(.detail)
                          .copyWith(color: osml.color(.textMuted)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

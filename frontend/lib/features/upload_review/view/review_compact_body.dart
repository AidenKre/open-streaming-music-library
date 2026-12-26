import 'package:flutter/widgets.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/features/upload_review/view/duplicate_panels.dart';
import 'package:frontend/features/upload_review/view/review_buttons.dart';
import 'package:frontend/features/upload_review/view/review_form.dart';
import 'package:frontend/features/upload_review/view/review_measures.dart';
import 'package:frontend/features/upload_review/view/review_messages.dart';
import 'package:frontend/features/upload_review/view/review_picture_box.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';

/// The file on screen in one column: the picture beside title and artist, and
/// all else below. A file that is done has no form, as its tags are gone.
class ReviewCompactBody extends StatelessWidget {
  const ReviewCompactBody(this.opened, this.state, this.commands, {super.key});

  final OpenUploadReview opened;
  final UploadReviewState state;
  final UploadReviewCommands commands;

  @override
  Widget build(BuildContext context) {
    final isDone = state.file!.isDone;
    return PulledUp(
      by: ReviewCompactMeasures.raised,
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          _inMargins(ReviewCompactMeasures.formMargin, _formWithPicture()),
          if (!isDone) ...[
            SizedBox(height: context.osml.space(.sm)),
            Padding(
              padding: const EdgeInsets.only(
                left: ReviewCompactMeasures.formMargin,
                right: ReviewCompactMeasures.textMargin,
              ),
              child: ReviewSwitch(state, commands, isCompact: true),
            ),
          ],
          const SizedBox(height: 6),
          _inMargins(
            ReviewCompactMeasures.panelMargin,
            DuplicatePanels(opened, state, isCompact: true),
          ),
          SizedBox(height: context.osml.space(.md)),
          _inMargins(
            ReviewCompactMeasures.buttonMargin,
            ReviewFileButtons(state, commands),
          ),
          SizedBox(height: context.osml.space(.lg)),
          if (!isDone)
            _inMargins(
              ReviewCompactMeasures.formMargin,
              ReviewOtherTags(state, commands),
            ),
          _inMargins(ReviewCompactMeasures.textMargin, ReviewFacts(state)),
          SizedBox(height: context.osml.space(.lg)),
        ],
      ),
    );
  }

  Widget _formWithPicture() {
    const size = ReviewCompactMeasures.picture;
    final picture = ReviewPictureBox(state, size: size);
    if (state.file!.isDone) {
      return Padding(
        padding: const EdgeInsets.only(
          left: ReviewCompactMeasures.pictureLeft,
          top: ReviewCompactMeasures.pictureTop,
        ),
        child: Align(alignment: .centerLeft, child: picture),
      );
    }
    return Stack(
      children: [
        ReviewTags(state, commands),
        Positioned(
          left: ReviewCompactMeasures.pictureLeft,
          top: ReviewCompactMeasures.pictureTop,
          child: picture,
        ),
      ],
    );
  }

  static Widget _inMargins(double margin, Widget child) => Padding(
    padding: EdgeInsets.symmetric(horizontal: margin),
    child: child,
  );
}

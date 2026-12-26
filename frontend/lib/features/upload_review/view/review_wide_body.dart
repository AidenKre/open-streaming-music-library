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

/// The file on screen with the form beside the picture and the switch and the
/// duplicates at the right. A file that is done has no form, as its tags are
/// gone.
class ReviewWideBody extends StatelessWidget {
  const ReviewWideBody(
    this.opened,
    this.state,
    this.commands, {
    super.key,
    required this.measures,
  });

  final OpenUploadReview opened;
  final UploadReviewState state;
  final UploadReviewCommands commands;
  final ReviewWideMeasures measures;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const SizedBox(height: ReviewWideMeasures.aboveRow),
      ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ReviewWideMeasures.rowHeight,
        ),
        child: _columns(
          beside: Padding(
            padding: EdgeInsets.only(
              left: measures.pictureLeft,
              top: ReviewWideMeasures.pictureTop,
            ),
            child: Align(
              alignment: .topLeft,
              child: ReviewPictureBox(state, size: measures.picture),
            ),
          ),
          form: state.file!.isDone ? null : ReviewTags(state, commands),
          column: _rightColumn(context),
        ),
      ),
      const SizedBox(height: ReviewWideMeasures.aboveButtons),
      Padding(
        padding: EdgeInsets.only(
          left: ReviewWideMeasures.buttonsLeft,
          right: measures.right,
        ),
        child: ReviewWideButtons(
          state,
          commands,
          importGap: measures.importGap,
        ),
      ),
      SizedBox(height: context.osml.space(.lg)),
      _columns(
        form: state.file!.isDone ? null : ReviewOtherTags(state, commands),
        column: ReviewFacts(state),
      ),
      SizedBox(height: context.osml.space(.lg)),
    ],
  );

  /// What stands [beside] the form, the form and the right column.
  Widget _columns({Widget? beside, Widget? form, required Widget column}) =>
      Row(
        crossAxisAlignment: .start,
        children: [
          SizedBox(width: measures.formLeft, child: beside),
          SizedBox(width: measures.formWidth, child: form),
          SizedBox(
            width: measures.columnLeft - measures.formLeft - measures.formWidth,
          ),
          Expanded(child: column),
          SizedBox(width: measures.right),
        ],
      );

  Widget _rightColumn(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      if (!state.file!.isDone)
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ReviewWideMeasures.switchHeight,
          ),
          child: Align(
            alignment: .topLeft,
            heightFactor: 1,
            child: ReviewSwitch(state, commands, isCompact: false),
          ),
        ),
      DuplicatePanels(opened, state, isCompact: false),
      SizedBox(height: context.osml.space(.md)),
      ReviewFileButtons(state, commands, isPaired: true),
    ],
  );
}

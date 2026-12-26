import 'package:flutter/widgets.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/memory_cover.dart';

/// The picture inside the file on screen, [size] wide and high with or without
/// one.
class ReviewPictureBox extends StatelessWidget {
  const ReviewPictureBox(this.state, {super.key, required this.size});

  final UploadReviewState state;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    // Another file begins without the print of the one before.
    child: ItemCover(
      key: ValueKey(state.file!.shown.itemUuid),
      tapeInk: .secondInk,
      child: MemoryCover(state.picture?.bytes),
    ),
  );
}

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/uploads_notice.dart';

import '../../../helpers/page_smoke.dart';
import '../../player/view/player_stage.dart' show longTitle;
import 'uploads_page_stage.dart';

void main() {
  testWidgets(
    'the uploads page holds in each state, at every width and size of text',
    (tester) => smokePage<_Shown>(
      tester,
      page: const UploadsPage(),
      states: _states,
      statusOf: (shown) => shown.state.status,
      moreWidths: const [320, 700, 1000],
      overridesFor: (shown) => UploadsStage(
        state: shown.state,
        adding: shown.adding,
        notice: shown.notice,
        rows: shown.rows,
      ).overrides,
    ),
  );
}

typedef _Shown = ({
  UploadsState state,
  UploadAddingState? adding,
  UploadsNotice? notice,
  List<UploadRowSlot>? rows,
});

_Shown _shown(
  UploadsState state, {
  UploadAddingState? adding,
  UploadsNotice? notice,
  List<UploadRowSlot>? rows,
}) => (state: state, adding: adding, notice: notice, rows: rows);

final _states = {
  'loading': _shown(loadingUploads, adding: addingState(canAdd: false)),
  'empty': _shown(emptyUploads),
  'not read': _shown(unreadableUploads),
  'every row': _shown(approvedUploads),
  'only the files to review': _shown(
    uploadsState(filter: .toReview),
    rows: [reviewRow],
  ),
  'offline, without folders': _shown(
    uploadsState(offReason: 'Unavailable while offline'),
    adding: addingState(canAdd: false, offersAddFolder: false),
  ),
  'busy, with a long name, rows to come and files left out': _shown(
    uploadsState(
      counts: const {.all: 12345, .waiting: 12000, .failed: 345},
      isUploading: true,
      checkLines: const [
        '3 files waiting to be checked',
        'The server is busy. Checking is slower until it is quieter.',
      ],
    ),
    adding: addingState(
      canAdd: false,
      isAdding: true,
      importWithoutReview: true,
    ),
    notice: UploadsNotice('2 files were left out', const [
      "$longTitle.flac: The file couldn't be read.",
      'b.flac: The file is empty.',
    ]),
    rows: [
      uploadRow(
        '$longTitle.flac',
        .needsReselect,
        status: 'Reselect file to retry',
        detail: overLimitText,
        size: '123.4 MB',
        needsAttention: true,
        actions: const [.reselectFile, .showFile, .cancel],
      ),
      for (var i = 0; i < 40; i++)
        i.isEven ? const UploadRowLoading() : const UploadRowUnreadable(),
    ],
  ),
};

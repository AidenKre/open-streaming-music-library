import 'package:frontend/features/uploads/uploads_viewmodel.dart';

import 'uploads_page_stage.dart';

/// What the button of each action reads.
const everyLabel = <UploadRowAction, String>{
  .reviewTags: 'Review tags',
  .retry: 'Retry',
  .reselectFile: 'Reselect file',
  .showFiles: 'Show files',
  .uploadAnyway: 'Upload anyway',
  .showFile: 'Show file',
  .cancel: 'Cancel',
  .dismiss: 'Dismiss',
};

/// A file in each state, as many together as a phone shows at once.
final everyRow = <List<UploadRowReady>>[
  [
    uploadRow('Harbour Lights.flac', .allocated, megabytes: 21),
    uploadRow('Open Light.flac', .transferring, megabytes: 24),
    uploadRow('Slow Tide.flac', .receiving, megabytes: 22),
    uploadRow('Morning Post.flac', .allocating, megabytes: 16),
    uploadRow('Lantern Bus.flac', .validating, megabytes: 30),
    reviewRow,
    uploadRow('Paper Moon.flac', .duplicateConflict, megabytes: 18),
    uploadRow('Glass Sea.flac', .reviewSubmitted, megabytes: 25),
    uploadRow('North Pier.flac', .committing, megabytes: 27),
  ],
  [
    uploadRow('Low Hour.flac', .imported, megabytes: 29),
    uploadRow('Copper Sky.flac', .duplicate, megabytes: 26),
    uploadRow('Tape Box.zip', .expanded, megabytes: 210),
    uploadRow(
      'Still Air.flac',
      .failed,
      megabytes: 18,
      errorCode: 'probe_timeout',
    ),
    uploadRow(
      'Winter Gate.flac',
      .failed,
      megabytes: 41,
      errorCode: 'storage_limit_exceeded',
    ),
  ],
  [
    uploadRow('Cold Station.flac', .needsReselect, megabytes: 24),
    uploadRow('Blue Hour.flac', .sourceChanged, megabytes: 19),
    uploadRow(
      'Loose Notes.ogg',
      .rejected,
      megabytes: 12,
      errorCode: 'upload_unsupported_audio',
    ),
  ],
  [
    uploadRow(
      'Grey Morning.flac',
      .receiving,
      megabytes: 23,
      isSentElsewhere: true,
    ),
    uploadRow(
      'Far Shore.flac',
      .onOtherDevice,
      megabytes: 20,
      isSentElsewhere: true,
    ),
    uploadRow('Dry River.flac', .cancelling),
    uploadRow('Old Road.flac', .cancelled),
    uploadRow('Last Train.flac', .expired),
    uploadRow('Night Bus.flac', .unknown),
  ],
];

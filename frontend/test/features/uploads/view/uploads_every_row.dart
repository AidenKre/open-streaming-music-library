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

/// A file in each state, with the words and the buttons that it has on a
/// computer.
final everyRow = <UploadRowReady>[
  waitingRow('Harbour Lights.flac', size: '21.0 MB'),
  sendingRow('Open Light.flac'),
  uploadRow(
    'Slow Tide.flac',
    .receiving,
    status: 'Uploading',
    size: '22.0 MB',
    actions: const [.cancel],
  ),
  uploadRow(
    'Lantern Bus.flac',
    .validating,
    status: 'Checking',
    size: '30.0 MB',
    actions: const [.cancel],
  ),
  reviewRow,
  uploadRow(
    'Paper Moon.flac',
    .duplicateConflict,
    status: 'Needs a decision',
    size: '18.0 MB',
    needsAttention: true,
    actions: const [.reviewTags, .cancel],
  ),
  uploadRow(
    'Glass Sea.flac',
    .reviewSubmitted,
    status: 'Sending',
    size: '25.0 MB',
  ),
  uploadRow(
    'North Pier.flac',
    .committing,
    status: 'Importing',
    size: '27.0 MB',
  ),
  ...approvedRows.skip(5).cast<UploadRowReady>(),
  uploadRow(
    'Tape Box.zip',
    .expanded,
    status: 'Archive unpacked',
    size: '210.0 MB',
    actions: const [.showFiles],
  ),
  uploadRow(
    'Still Air.flac',
    .failed,
    status: 'Failed',
    detail: "The server couldn't read this file. Try again.",
    size: '18.0 MB',
    needsAttention: true,
    actions: const [.retry, .showFile, .cancel],
  ),
  approvedRows[4] as UploadRowReady,
  uploadRow(
    'Cold Station.flac',
    .needsReselect,
    status: 'Reselect file to retry',
    size: '24.0 MB',
    needsAttention: true,
    actions: const [.reselectFile, .showFile, .cancel],
  ),
  uploadRow(
    'Blue Hour.flac',
    .sourceChanged,
    status: 'File changed',
    size: '19.0 MB',
    needsAttention: true,
    actions: const [.reselectFile, .showFile, .cancel],
  ),
  uploadRow(
    'Loose Notes.txt',
    .rejected,
    status: 'Not accepted',
    size: '12.0 KB',
    needsAttention: true,
    actions: const [.showFile, .cancel],
  ),
  uploadRow(
    'Far Shore.flac',
    .onOtherDevice,
    status: 'Uploading from another device',
    size: '20.0 MB',
    actions: const [.cancel],
  ),
  uploadRow('Dry River.flac', .cancelling, status: 'Cancelling'),
  uploadRow(
    'Old Road.flac',
    .cancelled,
    status: 'Cancelled',
    actions: const [.dismiss],
  ),
  uploadRow(
    'Last Train.flac',
    .expired,
    status: 'Expired',
    actions: const [.dismiss],
  ),
  uploadRow('Night Bus.flac', .unknown, status: 'Unknown status'),
];

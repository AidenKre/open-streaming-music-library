import 'package:flutter/widgets.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

/// The row of a download that can be downloaded again, with [other] beside
/// Re-download. While a new download is under way, the row says that it was
/// asked for, and Re-download stays in its place, turned off.
JobRow redownloadRow(
  TrackDownloadRow row, {
  required bool isRedownloading,
  required bool offersRedownload,
  required List<String> details,
  required VoidCallback onRedownload,
  required Button other,
}) => JobRow(
  cover: Cover(row.coverArtId),
  title: row.title,
  details: [if (isRedownloading) 'New download requested', ...details],
  buttons: [
    Button(
      label: 'Re-download',
      spokenLabel: 'Re-download ${row.title}',
      size: .low,
      enabled: offersRedownload,
      onTap: onRedownload,
    ),
    other,
  ],
);

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/collection_download.dart';

import 'collection_row_samples.dart';
import 'track_row_stage.dart';

/// Sheets of rows, each row named for what it shows. The keyboard comes to the
/// first row of a sheet, and a mouse stands over the second.
final collectionSheets = <String, List<Widget> Function(ui.Image cover)>{
  for (final kind in RowKind.values) ...{
    '${kind.name}_states': (image) => _states(kind, image),
    '${kind.name}_marks': (image) => _marks(kind, image),
  },
};

const _longName =
    'A long name, The Orchestra of the Northern Harbour Town Hall '
    'and the Choir of the Lighthouse Keepers, Live in the Winter of 1977';

const _threeOfTwelve = CollectionDownloading(counts: (saved: 3, total: 12));

Widget _pictureOf(RowKind kind, ui.Image image) {
  final picture = RawImage(image: image, fit: BoxFit.fill);
  return switch (kind) {
    .album => picture,
    .artist => ClipOval(child: picture),
  };
}

List<Widget> _states(RowKind kind, ui.Image image) {
  final reports = RowReports();
  final cover = _pictureOf(kind, image);
  return [
    sampleRow(kind, reports, name: 'With the keyboard on it', cover: cover),
    sampleRow(kind, reports, name: 'Under a mouse', cover: cover),
    sampleRow(kind, reports, name: 'At rest', cover: cover, ruled: true),
    sampleRow(kind, reports, name: 'Ticked', cover: cover, tickBox: .ticked),
    sampleRow(kind, reports, name: 'Not ticked', cover: cover, tickBox: .empty),
    sampleRow(
      kind,
      reports,
      name: 'Cannot be picked',
      cover: cover,
      tickBox: .unpickable,
    ),
    sampleRow(
      kind,
      reports,
      name: 'Nothing can play',
      cover: cover,
      canPlay: false,
    ),
  ];
}

List<Widget> _marks(RowKind kind, ui.Image image) {
  final reports = RowReports();
  final cover = _pictureOf(kind, image);
  return [
    sampleRow(
      kind,
      reports,
      name: 'Downloaded',
      cover: cover,
      download: const CollectionDownloaded(),
    ),
    sampleRow(
      kind,
      reports,
      name: 'Downloading',
      cover: cover,
      download: _threeOfTwelve,
    ),
    sampleRow(
      kind,
      reports,
      name: 'Counts not known',
      cover: cover,
      download: const CollectionDownloading(counts: null),
    ),
    sampleRow(kind, reports, name: 'Playing', cover: cover, isPlaying: true),
    sampleRow(
      kind,
      reports,
      name: 'Playing, downloading',
      cover: cover,
      isPlaying: true,
      download: _threeOfTwelve,
    ),
    sampleRow(kind, reports, name: _longName, cover: cover),
  ];
}

/// Artists with both play buttons, with one, with none and with both off.
List<Widget> artistButtonSheet(ui.Image image) {
  final reports = RowReports();
  final cover = _pictureOf(.artist, image);
  return [
    sampleRow(.artist, reports, name: 'Both', cover: cover, hasMore: false),
    sampleRow(.artist, reports, name: 'Both, with a menu', cover: cover),
    sampleRow(
      .artist,
      reports,
      name: 'Only Play',
      cover: cover,
      hasShuffle: false,
    ),
    sampleRow(
      .artist,
      reports,
      name: 'Only Shuffle',
      cover: cover,
      hasPlay: false,
    ),
    sampleRow(
      .artist,
      reports,
      name: 'None',
      cover: cover,
      hasPlay: false,
      hasShuffle: false,
    ),
    sampleRow(.artist, reports, name: 'Both off', cover: cover, canPlay: false),
    sampleRow(.artist, reports, name: _longName, cover: cover),
  ];
}

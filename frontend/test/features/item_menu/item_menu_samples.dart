import 'package:flutter/widgets.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../helpers/library_harness.dart' show conversionOf;

/// An item as the approved pages have it, with what its menu says.
class MenuSample {
  const MenuSample({
    required this.subject,
    required ItemMenuHead head,
    ItemMenuHead? sheetHead,
    required this.facts,
    this.anchor = const Rect.fromLTWH(790, 206, 0, 0),
  }) : _head = head,
       _sheetHead = sheetHead;

  final ItemMenuSubject subject;
  final ItemMenuHead _head;

  /// The head in a sheet, where it says less.
  final ItemMenuHead? _sheetHead;
  final ItemMenuFacts facts;

  /// Where the menu is opened on the approved wide page.
  final Rect anchor;

  ItemMenuHead head({required bool isAnchored}) =>
      isAnchored ? _head : _sheetHead ?? _head;

  ItemMenuState state({required bool isAnchored, bool isOpen = true}) =>
      ItemMenuState(
        head: head(isAnchored: isAnchored),
        actions: buildRowActions(subject, facts),
        isAnchored: isAnchored,
        isOpen: isOpen,
      );
}

const sampleCoverId = 31;

final _softMoon = sampleLibrary.restOfAlbum.last;
const _softMoonHead = ItemMenuHead(
  title: 'Soft Moon',
  subtitle: 'Mira Velde · Salt and Signal',
  coverArtId: sampleCoverId,
);

PlaybackAvailability _onDevice(int count, {required int of}) =>
    PlaybackAvailability.of(offline: false, downloaded: count, total: of);

/// The menus that are looked at, by the name of their picture.
final menuSamples = <String, MenuSample>{
  'track': MenuSample(
    subject: LibraryItemSubject(TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(1, of: 1),
      downloadedCount: 1,
      offersConvert: true,
    ),
  ),
  'album_partly': MenuSample(
    subject: const LibraryItemSubject(AlbumScope(artistId: 3, albumId: 21)),
    head: const ItemMenuHead(
      title: 'Long Division',
      subtitle: 'The Quiet Engines · 2021 · 11 tracks',
      coverArtId: sampleCoverId,
    ),
    sheetHead: const ItemMenuHead(
      title: 'Long Division',
      subtitle: 'The Quiet Engines · 2021',
      coverArtId: sampleCoverId,
    ),
    facts: ItemMenuFacts(
      availability: _onDevice(4, of: 11),
      downloadedCount: 4,
      offersConvert: false,
    ),
    anchor: const Rect.fromLTWH(462, 246, 0, 0),
  ),
  'artist': MenuSample(
    subject: const LibraryItemSubject(ArtistScope(artistId: 1)),
    head: const ItemMenuHead(
      title: 'Mira Velde',
      subtitle: 'Artist · 5 albums · 7 singles · 56 tracks',
      coverArtId: sampleCoverId,
    ),
    facts: ItemMenuFacts(
      availability: _onDevice(19, of: 56),
      downloadedCount: 19,
      offersConvert: false,
    ),
    anchor: const Rect.fromLTWH(250, 192, 0, 0),
  ),
  'queue_entry': MenuSample(
    subject: QueueEntrySubject(entryId: 7, scope: TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(1, of: 1),
      downloadedCount: 1,
      offersConvert: true,
    ),
  ),
  'damaged': MenuSample(
    subject: LibraryItemSubject(TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(0, of: 1),
      downloadedCount: 0,
      offersConvert: true,
      isDamaged: true,
    ),
  ),
  'converting': MenuSample(
    subject: LibraryItemSubject(TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(1, of: 1),
      downloadedCount: 1,
      offersConvert: true,
      conversion: conversionOf(_softMoon.uuidId, jobId: 5),
    ),
  ),
  // Every action that can be off is.
  'offline': MenuSample(
    subject: QueueEntrySubject(entryId: 7, scope: TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: PlaybackAvailability.of(
        offline: true,
        downloaded: 0,
        total: 1,
      ),
      downloadedCount: 0,
      offersConvert: false,
      conversion: conversionOf(_softMoon.uuidId, jobId: 5),
      isDamaged: true,
      isCurrentEntry: true,
    ),
  ),
};

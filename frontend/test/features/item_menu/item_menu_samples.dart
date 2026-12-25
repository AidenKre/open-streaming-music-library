import 'package:flutter/widgets.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import '../../helpers/library_harness.dart' show conversionOf;
import '../../ui/design/covered_page_sample.dart';

/// An item as the approved pages have it, with what its menu says.
class MenuSample {
  const MenuSample({
    required this.subject,
    required ItemMenuHead head,
    ItemMenuHead? sheetHead,
    required this.facts,
    this.anchor = const Rect.fromLTWH(790, 206, 0, 0),
    this.pageBehindSheet,
    this.approvedInMenu,
    this.approvedInSheet,
  }) : _head = head,
       _sheetHead = sheetHead;

  final ItemMenuSubject subject;
  final ItemMenuHead _head;

  /// The head in a sheet, where it says less.
  final ItemMenuHead? _sheetHead;
  final ItemMenuFacts facts;

  /// Where the menu is opened on the approved wide page.
  final Rect anchor;

  /// The approved compact page that the sheet lies over. Null, like the two
  /// below, where no approved page has this menu.
  final SamplePage? pageBehindSheet;

  /// Where the letters of the lines begin on the approved wide page. That menu
  /// has a row 'Select' of 44 pixels too, and the rows below it stand that much
  /// lower there.
  final Map<String, Offset>? approvedInMenu;

  /// The same on the approved compact page. A sheet stands on the tabs, so each
  /// row that is not in it takes the rows above down by 44 pixels: 'Select',
  /// and for an album and an artist 'Get info' and 'Convert'. The tabs are 2
  /// pixels lower here.
  final Map<String, Offset>? approvedInSheet;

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
      isOffline: false,
    ),
    pageBehindSheet: albumOnCompact,
    approvedInMenu: const {
      'Soft Moon': Offset(808, 224),
      'Play': Offset(852, 289),
      '+ Queue': Offset(852, 333),
      'Play next': Offset(1006, 333),
      'Go to album': Offset(852, 377),
      'Go to artist': Offset(852, 421),
      'Delete download': Offset(852, 465),
      'Get info': Offset(852, 509),
      'Convert': Offset(852, 553),
    },
    approvedInSheet: const {
      'Soft Moon': Offset(84, 406),
      'Mira Velde · Salt and Signal': Offset(84, 426),
      'Play': Offset(70, 479),
      '+ Queue': Offset(70, 523),
      'Play next': Offset(244, 523),
      'Go to album': Offset(70, 567),
      'Go to artist': Offset(70, 611),
      'Delete download': Offset(70, 655),
      'Get info': Offset(70, 699),
      'Convert': Offset(70, 743),
    },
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
      isOffline: false,
    ),
    anchor: const Rect.fromLTWH(462, 246, 0, 0),
    pageBehindSheet: albumsOnCompact,
    approvedInMenu: const {
      'Long Division': Offset(480, 264),
      'The Quiet Engines · 2021 · 11 tracks': Offset(480, 284),
      'Play': Offset(524, 329),
      'Shuffle': Offset(524, 373),
      '+ Queue': Offset(524, 417),
      'Play next': Offset(678, 417),
      'Download': Offset(524, 461),
      'Delete downloads': Offset(524, 505),
      'Go to artist': Offset(524, 549),
    },
    approvedInSheet: const {
      'Long Division': Offset(84, 450),
      'The Quiet Engines · 2021': Offset(84, 470),
      'Play': Offset(70, 523),
      'Shuffle': Offset(70, 567),
      '+ Queue': Offset(70, 611),
      'Play next': Offset(244, 611),
      'Download': Offset(70, 655),
      'Delete downloads': Offset(70, 699),
      'Go to artist': Offset(70, 743),
    },
  ),
  'artist': MenuSample(
    subject: const LibraryItemSubject(ArtistScope(artistId: 1)),
    head: const ItemMenuHead(
      title: 'Mira Velde',
      subtitle: 'Artist · 5 albums · 7 singles · 56 tracks',
      coverArtId: sampleCoverId,
    ),
    sheetHead: const ItemMenuHead(
      title: 'Mira Velde',
      subtitle: 'Artist · 5 albums · 7 singles',
      coverArtId: sampleCoverId,
    ),
    facts: ItemMenuFacts(
      availability: _onDevice(19, of: 56),
      downloadedCount: 19,
      offersConvert: false,
      isOffline: false,
    ),
    anchor: const Rect.fromLTWH(250, 192, 0, 0),
    pageBehindSheet: albumsOnCompact,
    approvedInMenu: const {
      'Mira Velde': Offset(268, 210),
      'Artist · 5 albums · 7 singles · 56 tracks': Offset(268, 230),
      'Play': Offset(312, 275),
      'Shuffle': Offset(312, 319),
      '+ Queue': Offset(312, 363),
      'Play next': Offset(466, 363),
      'Download': Offset(312, 407),
      'Delete downloads': Offset(312, 451),
    },
    approvedInSheet: const {
      'Mira Velde': Offset(84, 494),
      'Artist · 5 albums · 7 singles': Offset(84, 514),
      'Play': Offset(70, 567),
      'Shuffle': Offset(70, 611),
      '+ Queue': Offset(70, 655),
      'Download': Offset(70, 699),
      'Delete downloads': Offset(70, 743),
    },
  ),
  'queue_entry': MenuSample(
    subject: QueueEntrySubject(entryId: 7, scope: TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(1, of: 1),
      downloadedCount: 1,
      offersConvert: true,
      isOffline: false,
    ),
  ),
  'damaged': MenuSample(
    subject: LibraryItemSubject(TrackScope(_softMoon)),
    head: _softMoonHead,
    facts: ItemMenuFacts(
      availability: _onDevice(0, of: 1),
      downloadedCount: 0,
      offersConvert: true,
      isOffline: false,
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
      isOffline: false,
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
      isOffline: true,
      conversion: conversionOf(_softMoon.uuidId, jobId: 5),
      isDamaged: true,
      isCurrentEntry: true,
    ),
  ),
};

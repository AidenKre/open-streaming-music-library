import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/sheet.dart';

/// The menu of an album of which a part is on the device, as a sheet from the
/// bottom.
Widget albumMenuSheet(ui.Image cover) => Sheet(
  name: 'Long Division',
  child: MenuItems([
    MenuHeader(
      cover: RawImage(image: cover, fit: BoxFit.fill),
      title: 'Long Division',
      subtitle: 'The Quiet Engines · 2021',
    ),
    ...albumActions,
  ]),
);

/// The menu of an artist, with a round picture.
Widget artistMenuSheet(ui.Image cover) => Sheet(
  name: 'Mira Velde',
  child: MenuItems([
    MenuHeader(
      cover: ClipOval(
        child: RawImage(image: cover, fit: BoxFit.fill),
      ),
      title: 'Mira Velde',
      subtitle: _artistFacts,
    ),
    ...artistActions,
  ]),
);

/// The menu of a track that is on the device.
Widget trackMenuSheet(ui.Image cover) => Sheet(
  name: 'Soft Moon',
  child: MenuItems([
    MenuHeader(
      cover: RawImage(image: cover, fit: BoxFit.fill),
      title: 'Soft Moon',
      subtitle: 'Mira Velde · Salt and Signal',
    ),
    ...trackActions,
  ]),
);

Widget albumMenu(ui.Image _) => const Menu(
  name: 'Long Division',
  items: [
    MenuHeader(
      title: 'Long Division',
      subtitle: 'The Quiet Engines · 2021 · 11 tracks',
    ),
    ...albumActions,
  ],
);

Widget artistMenu(ui.Image _) => const Menu(
  name: 'Mira Velde',
  items: [
    MenuHeader(title: 'Mira Velde', subtitle: _artistFacts),
    ...artistActions,
  ],
);

Widget trackMenu(ui.Image _) => const Menu(
  name: 'Soft Moon',
  items: [
    MenuHeader(title: 'Soft Moon', subtitle: 'Mira Velde · Salt and Signal'),
    ...trackActions,
  ],
);

Widget sortMenu(ui.Image _) => Menu(
  name: 'Sort by',
  width: .narrow,
  items: [
    const MenuCaption('Sort by'),
    for (final order in const [
      'Recently added',
      'Title',
      'Artist',
      'Year',
      'Recently played',
    ])
      MenuChoice(
        label: order,
        isChosen: order == 'Recently added',
        onTap: _drop,
      ),
  ],
);

/// More choices than a phone has room for.
Widget yearMenu(ui.Image _) => Menu(
  name: 'Year',
  width: .narrow,
  items: [
    const MenuCaption('Year'),
    for (var year = 2024; year > 1999; year--)
      MenuChoice(label: '$year', isChosen: year == 2021, onTap: _drop),
  ],
);

Widget menuOfEveryKind(ui.Image cover) => Menu(
  name: 'Night Drive',
  items: [
    MenuHeader(
      cover: RawImage(image: cover, fit: BoxFit.fill),
      title: 'Night Drive',
      subtitle: 'Mira Velde · Salt and Signal',
    ),
    _play,
    _queueOrNext,
    _getInfo,
    const MenuAction(
      sign: .minus,
      label: 'Remove from queue',
      disabledBecause: 'This is the current track.',
      onTap: _drop,
    ),
    const MenuAction(
      sign: .close,
      label: 'Delete download',
      isDestructive: true,
      onTap: _drop,
    ),
    const MenuSeparator(),
    const MenuCaption('Sort by'),
    const MenuChoice(label: 'Title', isChosen: true, onTap: _drop),
    const MenuChoice(label: 'Year', isChosen: false, onTap: _drop),
  ],
);

/// The menu of an album of which nothing can play without a connection.
Widget offlineMenu(ui.Image _) => const Menu(
  name: 'Long Division',
  items: [
    MenuHeader(title: 'Long Division', subtitle: 'The Quiet Engines · 2021'),
    MenuAction(
      sign: .play,
      label: 'Play',
      disabledBecause: _offline,
      onTap: _drop,
    ),
    MenuAction(
      sign: .shuffle,
      label: 'Shuffle',
      disabledBecause: _offline,
      onTap: _drop,
    ),
    MenuSplit(
      MenuAction(
        sign: .queue,
        label: '+ Queue',
        disabledBecause: _offline,
        onTap: _drop,
      ),
      MenuAction(
        sign: .playNext,
        label: 'Play next',
        disabledBecause: _offline,
        onTap: _drop,
      ),
    ),
    _goToArtist,
    _getInfo,
  ],
);

const _artistFacts = 'Artist · 5 albums · 7 singles · 56 tracks';
const _offline = 'Nothing here plays offline.';

const albumActions = <MenuItem>[
  _play,
  _shuffle,
  _queueOrNext,
  _download,
  _deleteDownloads,
  _goToArtist,
  _getInfo,
  _convert,
];

const artistActions = <MenuItem>[
  _play,
  _shuffle,
  _queueOrNext,
  _download,
  _deleteDownloads,
  _getInfo,
  _convert,
];

const trackActions = <MenuItem>[
  _play,
  _queueOrNext,
  MenuAction(sign: .album, label: 'Go to album', onTap: _drop),
  _goToArtist,
  MenuAction(
    sign: .close,
    label: 'Delete download',
    isDestructive: true,
    onTap: _drop,
  ),
  _getInfo,
  _convert,
];

const _play = MenuAction(sign: .play, label: 'Play', onTap: _drop);
const _shuffle = MenuAction(sign: .shuffle, label: 'Shuffle', onTap: _drop);
const _queueOrNext = MenuSplit(
  MenuAction(sign: .queue, label: '+ Queue', onTap: _drop),
  MenuAction(sign: .playNext, label: 'Play next', onTap: _drop),
);
const _download = MenuAction(sign: .download, label: 'Download', onTap: _drop);
const _deleteDownloads = MenuAction(
  sign: .close,
  label: 'Delete downloads',
  isDestructive: true,
  onTap: _drop,
);
const _goToArtist = MenuAction(
  sign: .artist,
  label: 'Go to artist',
  onTap: _drop,
);
const _getInfo = MenuAction(sign: .info, label: 'Get info', onTap: _drop);
const _convert = MenuAction(sign: .convert, label: 'Convert', onTap: _drop);

void _drop() {}

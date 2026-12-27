import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/feature_blocks.dart';

import 'uploads_harness.dart';

void main() {
  _knownTests();
  _unknownTests();
}

const _gb = 1024 * 1024 * 1024;

UploadUsage _usage({
  int? library = 30 * _gb,
  int? sizesUnknown = 0,
  int? waiting = 10 * _gb,
  int? queued = 3 * _gb,
  SizeLimit limit = const SizeLimitBytes(50 * _gb),
}) => UploadUsage(
  libraryBytes: library,
  librarySizesUnknown: sizesUnknown,
  waitingBytes: waiting,
  queuedBytes: queued,
  limit: limit,
);

/// The card for each of [usages], one after another on an open page.
Future<List<UploadStorageState?>> _cards(List<UploadUsage?> usages) async {
  final h = await UploadsHarness.create();
  h.openPage();
  return [
    for (final usage in usages)
      (h..usage = usage).container.read(uploadsStateProvider).storage,
  ];
}

void _knownTests() {
  test('the library counts with what waits, what is only announced takes no '
      'room, and the card follows the server', () async {
    final cards = await _cards([
      _usage(),
      _usage(sizesUnknown: 2, waiting: 0, queued: 0),
    ]);
    expect(cards, const [
      UploadStorageState(
        libraryText: '40.00 GB of 50.00 GB',
        usedFraction: 0.8,
        batchText: '3.00 GB',
        roomLeftText: '10.00 GB',
      ),
      UploadStorageState(
        libraryText: 'At least 30.00 GB of 50.00 GB',
        usedFraction: 0.6,
        batchText: null,
        roomLeftText: 'At most 20.00 GB',
      ),
    ]);
  });

  test('a library past its limit has no room left, not less', () async {
    final [card, partlyKnown] = await _cards([
      _usage(library: 45 * _gb),
      _usage(library: 45 * _gb, sizesUnknown: 2),
    ]);
    expect(card!.libraryText, '55.00 GB of 50.00 GB');
    expect((card.usedFraction, card.roomLeftText), (1.0, '0 bytes'));
    expect(partlyKnown!.roomLeftText, '0 bytes');
  });

  test('without a limit the card shows the library only', () async {
    final [card] = await _cards([_usage(limit: const SizeLimitNone())]);
    expect(
      card,
      const UploadStorageState(
        libraryText: '40.00 GB',
        usedFraction: null,
        batchText: null,
        roomLeftText: null,
      ),
    );
  });
}

void _unknownTests() {
  test('a figure that is unknown leaves out the lines made of it and no '
      'other', () async {
    final cards = await _cards([
      _usage(library: null),
      _usage(waiting: null),
      _usage(limit: const SizeLimitUnknown()),
      _usage(sizesUnknown: null),
      _usage(queued: null),
    ]);
    expect(
      [
        for (final card in cards)
          (card!.libraryText, card.batchText, card.roomLeftText),
      ],
      [
        (null, '3.00 GB', null),
        (null, '3.00 GB', null),
        (null, '3.00 GB', null),
        (null, '3.00 GB', null),
        ('40.00 GB of 50.00 GB', null, '10.00 GB'),
      ],
    );
    expect(
      [for (final card in cards) card!.usedFraction],
      [null, null, null, null, 0.8],
    );
  });

  test('there is no card before the server said anything of the storage, and '
      'when it said nothing usable', () async {
    expect(
      await _cards([
        null,
        const UploadUsage(limit: SizeLimitUnknown()),
        const UploadUsage(limit: SizeLimitNone(), queuedBytes: 5),
      ]),
      [null, null, null],
    );
  });
}

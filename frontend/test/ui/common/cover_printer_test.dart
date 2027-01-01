// The queue that prints covers, and what carries a print out in the app.
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover_printer.dart';
import 'package:frontend/ui/design/character_masks.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/run_async_until.dart';

void main() {
  setUpAll(loadAppFonts);

  _queueTests();
  _sightTests();
  _runnerTests();
}

/// Names a cover.
class _Name extends ImageProvider<_Name> {
  const _Name(this.number);

  final int number;

  @override
  Future<_Name> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  bool operator ==(Object other) => other is _Name && other.number == number;

  @override
  int get hashCode => number;
}

final _picture = (
  rgba: Uint8List.fromList(List.filled(16, 255)),
  width: 2,
  height: 2,
);

const _size = (width: 4, columns: 2);

/// How a print ended, by the name of the cover.
typedef _Ends = Map<int, String>;

/// [count] covers that ask for a print one after the other, of which the test
/// says how many widgets show each.
class _Queue {
  _Queue(int count) : shown = List.filled(count, 1) {
    for (var cover = 0; cover < count; cover++) {
      _printer.show(_Name(cover));
    }
    done = Future.wait([
      for (var cover = 0; cover < count; cover++) _print(cover),
    ]);
    addTearDown(_printer.dispose);
  }

  final _prints = HeldPrints();
  late final _printer = CoverPrinter(_prints.run);
  final List<int> shown;

  /// How many of the widgets that show each cover are in sight.
  late final inSight = List.filled(shown.length, 0);
  final ends = <int, String>{};
  late final Future<void> done;

  /// The cover whose print is the one after [ended] others.
  Future<int> begunAfter(int ended) async {
    await turnsUntil(
      () => _prints.jobs.length > ended,
      reason: 'a print to begin after $ended others',
    );
    return _prints.seeds.last;
  }

  void finish({required bool well}) =>
      well ? _prints.finish(const Color(0xFF00FF00)) : _prints.fail();

  Future<void> _print(int cover) async {
    try {
      final print = await _printer.print(
        _Name(cover),
        drawing: (_) => Uint8List(0),
        picture: _picture,
        size: _size,
        seed: cover,
      );
      ends[cover] = print == null ? 'left' : 'printed ${print.width}';
      print?.dispose();
    } on CoverNotPrinted {
      ends[cover] = 'failed';
    }
  }

  void show(int cover) {
    shown[cover]++;
    _printer.show(_Name(cover));
  }

  void leave(int cover) {
    shown[cover]--;
    _printer.leave(_Name(cover));
  }

  /// Has a widget of some cover, of which up to two show it, come into sight or
  /// go out of it.
  void changeSight(Random chance) {
    final cover = chance.nextInt(shown.length);
    if (inSight[cover] > 0 && chance.nextInt(3) > 0) {
      inSight[cover]--;
      _printer.goOutOfSight(_Name(cover));
    } else if (inSight[cover] < 2) {
      if (inSight[cover] == shown[cover]) show(cover);
      inSight[cover]++;
      _printer.comeIntoSight(_Name(cover));
    }
  }
}

void _queueTests() {
  test('covers are printed one at a time and in turn, but for those that '
      'nothing shows then, whatever comes, goes and fails', () async {
    const count = 12;
    for (var run = 0; run < 8; run++) {
      final chance = Random(run);
      final queue = _Queue(count);
      final _Ends expected = {};

      var ended = 0;
      for (int? turn = 0; turn != null; ended++) {
        expect(await queue.begunAfter(ended), turn, reason: 'run $run');
        for (var change = 0; change < 10; change++) {
          final cover = chance.nextInt(count);
          final leaves = queue.shown[cover] > 0 && chance.nextInt(3) > 0;
          leaves ? queue.leave(cover) : queue.show(cover);
        }
        final well = chance.nextInt(4) > 0;
        expected[turn] = well ? 'printed 4' : 'failed';

        int? next;
        for (var cover = turn + 1; cover < count && next == null; cover++) {
          queue.shown[cover] > 0 ? next = cover : expected[cover] = 'left';
        }
        queue.finish(well: well);
        turn = next;
      }
      await queue.done;

      expect(queue.ends, expected, reason: 'run $run');
    }
  });
}

void _sightTests() {
  test(
    'covers in sight are printed before the others, each of the two in the '
    'order they were asked for, whatever comes into sight and goes',
    () async {
      const count = 12;
      for (var run = 0; run < 8; run++) {
        final chance = Random(run);
        final queue = _Queue(count);
        final waiting = [for (var cover = 1; cover < count; cover++) cover];

        for (int? turn = 0; turn != null;) {
          expect(
            await queue.begunAfter(count - 1 - waiting.length),
            turn,
            reason: 'run $run',
          );
          for (var change = 0; change < 6; change++) {
            queue.changeSight(chance);
          }

          final seen = waiting.where((cover) => queue.inSight[cover] > 0);
          turn = seen.firstOrNull ?? waiting.firstOrNull;
          waiting.remove(turn);
          queue.finish(well: chance.nextInt(4) > 0);
        }
        await queue.done;
      }
    },
  );
}

/// Whether [_noteHere] ran in this isolate.
var _isNotedHere = false;

Uint8List _noteHere(CoverPrintJob job) {
  _isNotedHere = true;
  final CoverInks(:text, :first, :second) = job.inks;
  return Uint8List.fromList([
    job.seed,
    job.masks.startOf(('b', 400)),
    for (final ink in [text, first, second]) (ink.r * 255).round(),
  ]);
}

void _runnerTests() {
  test(
    'the app prints in another isolate, which gets all of the job',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final job = CoverPrintJob(
        picture: _picture,
        size: _size,
        masks: CharacterMasks(
          characters: const [('a', 400), ('b', 400)],
          width: 2,
          height: 3,
          ink: Uint8List(12),
        ),
        inks: (
          text: const Color(0xFF010000),
          first: const Color(0xFF020000),
          second: const Color(0xFF030000),
        ),
        seed: 7,
      );

      final print = await container.read(coverPrintRunnerProvider)(
        _noteHere,
        job,
      );

      expect(print, [7, 6, 1, 2, 3]);
      expect(_isNotedHere, isFalse);
    },
  );
}

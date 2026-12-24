// The queue that prints covers, and what carries a print out in the app.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover_printer.dart';
import 'package:frontend/ui/design/character_masks.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import '../../helpers/app_fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  _queueTests();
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

  late final _printer = CoverPrinter(_run);
  final List<int> shown;
  final ends = <int, String>{};
  late final Future<void> done;

  Completer<Uint8List>? _open;
  var _begun = Completer<int>();

  /// The number of the next cover whose print begins.
  Future<int> get begun => _begun.future;

  Future<Uint8List> _run(CoverDrawing drawing, CoverPrintJob job) {
    expect(_open, isNull, reason: 'one print at a time');
    _begun.complete(job.seed);
    return (_open = Completer()).future;
  }

  void finish({required bool well}) {
    final open = _open!;
    _open = null;
    _begun = Completer();
    if (well) return open.complete(Uint8List(4 * 4 * 4));
    open.completeError(StateError('no print'));
  }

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
}

void _queueTests() {
  test('covers are printed one at a time and in turn, but for those that '
      'nothing shows then, whatever comes, goes and fails', () async {
    const count = 12;
    for (var run = 0; run < 8; run++) {
      final chance = Random(run);
      final queue = _Queue(count);
      final _Ends expected = {};

      for (int? turn = 0; turn != null;) {
        expect(await queue.begun, turn, reason: 'run $run');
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

/// Whether [_noteHere] ran in this isolate.
var _isNotedHere = false;

Uint8List _noteHere(CoverPrintJob job) {
  _isNotedHere = true;
  return Uint8List.fromList([job.seed, job.masks.startOf(('b', 400))]);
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
        paper: const Color(0xFF000000),
        seed: 7,
      );

      final print = await container.read(coverPrintRunnerProvider)(
        _noteHere,
        job,
      );

      expect(print, [7, 6]);
      expect(_isNotedHere, isFalse);
    },
  );
}

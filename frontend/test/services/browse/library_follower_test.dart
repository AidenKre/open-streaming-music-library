import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/browse/library_follower.dart';

void main() {
  late List<int> heard;
  late LibraryFollower<int> follower;

  setUp(() {
    heard = [];
    follower = LibraryFollower(heard.add);
  });

  tearDown(() => follower.dispose());

  test('goes on after an answer that failed', () {
    final first = StreamController<int>(sync: true);
    addTearDown(first.close);
    follower.follow(first.stream);
    first
      ..add(1)
      ..addError(StateError('no'))
      ..add(2);
    expect(heard, [1, 2]);
  });

  test('hears only what it was told to follow last', () {
    final first = StreamController<int>(sync: true);
    addTearDown(first.close);
    follower.follow(first.stream);
    final second = StreamController<int>(sync: true);
    addTearDown(second.close);
    follower.follow(second.stream);
    first.add(1);
    second.add(2);
    expect(heard, [2]);

    follower.follow(null);
    second.add(3);
    expect(heard, [2]);
  });

  test('rests while paused, also with answers it was told to follow '
      'meanwhile', () async {
    follower
      ..pause()
      ..pause();
    final second = StreamController<int>(sync: true);
    addTearDown(second.close);
    follower.follow(second.stream);
    second.add(2);
    await pumpEventQueue();
    expect(heard, isEmpty);

    follower.resume();
    await pumpEventQueue();
    expect(heard, [2]);
  });
}

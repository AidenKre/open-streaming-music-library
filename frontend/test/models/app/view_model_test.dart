import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

class _Counter extends ViewModel<int> {
  @override
  int build() => 1;

  void add() => state = state + 1;
}

final _counterProvider = NotifierProvider<_Counter, int>(_Counter.new);

void main() {
  test('a view model gives its state to a provider and replaces it', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(_counterProvider), 1);
    container.read(_counterProvider.notifier).add();
    expect(container.read(_counterProvider), 2);
  });
}

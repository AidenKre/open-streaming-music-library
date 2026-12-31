import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/gated_send.dart';

void main() => _refusalTests();

void _refusalTests() => group('refusalOf', () {
  test('a call that was refused unsent keeps its reason, and one that did not '
      'get through may still do so', () {
    for (final reason in BindingRefusal.values) {
      expect(refusalOf(BindingNotVerified(reason)), reason);
    }
    expect(refusalOf(const TokenWithheldException()), BindingRefusal.notYet);
    expect(
      refusalOf(NetworkException('down', attemptsMade: 1)),
      BindingRefusal.notYet,
    );
  });

  test('an answer of the server, and no failure at all, are no refusal', () {
    expect(refusalOf(ApiException(500, 'boom')), isNull);
    expect(refusalOf(StateError('other')), isNull);
    expect(refusalOf(null), isNull);
  });
});

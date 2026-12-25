// Every error code the server can answer has its own words in the app, or is
// named below as one the general words fit. The server's list is read from the
// shared contract file; a new server code fails here until it has a text.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';

const _unknownCode = 'a_code_this_app_does_not_know';

/// Codes allowed the general text, each with its reason.
const _generalTextAllowed = <String, String>{
  'range_not_satisfiable': 'download answer only',
  'upload_batch_not_found': 'expired row only',
  'upload_cleanup_failed': 'server clean-up only',
  'upload_commit_failed': 'general import text',
  'upload_cover_unread': 'answer to a picture',
  'upload_item_cancelled': 'answer to cancelled',
  'upload_item_not_cancellable': 'refused action answer',
  'upload_item_not_found': 'refused action answer',
  'upload_item_not_retryable': 'refused action answer',
  'upload_transfer_in_progress': 'refused action answer',
};

const _quotaCodes = ['user_staged_quota_exceeded', 'staged_quota_exceeded'];

const _states = ['allocated', 'failed', 'rejected', 'review_ready'];

/// Every text the app has for [code]: status and detail, per state.
Map<String, String?> _textsFor(String code) {
  final texts = <String, String?>{};
  for (final state in _states) {
    texts['status $state'] = uploadStatusText(.of(state), errorCode: code);
    texts['detail $state'] = uploadDetailText(.of(state), errorCode: code);
  }
  texts['status failed, from an archive'] = uploadStatusText(
    .failed,
    errorCode: code,
  );
  texts['detail failed, from an archive'] = uploadDetailText(
    .failed,
    errorCode: code,
    fromArchive: true,
  );
  return texts;
}

List<String> _serverCodes() {
  final file = File('../backend/tests/contracts/upload_error_codes.json');
  final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  return [for (final c in json['codes'] as List) c as String];
}

void main() {
  final codes = _serverCodes();

  test('the server publishes codes', () {
    expect(codes, isNotEmpty);
    expect(codes, isNot(contains('user_staged_quota_exceeded')));
    expect(codes, isNot(contains('staged_quota_exceeded')));
  });

  test('each server code has its own text or is allowed the general text', () {
    final general = _textsFor(_unknownCode);
    final missing = <String>[];
    for (final code in codes) {
      if (_generalTextAllowed.containsKey(code)) continue;
      final own = _textsFor(code);
      final hasOwn = own.keys.any((k) => own[k] != general[k]);
      if (!hasOwn) missing.add(code);
    }
    expect(missing, isEmpty);
  });

  test('every allowed code is a code of the server', () {
    expect(codes, containsAll(_generalTextAllowed.keys));
  });

  test('no text names a quota, and the removed quota codes have none', () {
    final general = _textsFor(_unknownCode);
    for (final code in [...codes, ..._quotaCodes, _unknownCode]) {
      final texts = _textsFor(code);
      for (final MapEntry(key: where, value: text) in texts.entries) {
        expect(
          text?.toLowerCase() ?? '',
          isNot(contains('quota')),
          reason: '$code, $where',
        );
        expect(
          text?.toLowerCase() ?? '',
          isNot(contains('upload space')),
          reason: '$code, $where',
        );
      }
    }
    for (final code in _quotaCodes) {
      expect(_textsFor(code), general, reason: code);
    }
  });

  test('neither quota code is one the server retries', () {
    for (final code in _quotaCodes) {
      expect(serverRetryableCodes, isNot(contains(code)), reason: code);
    }
  });

  test(
    'the storage codes are exactly the three, each a code of the server',
    () {
      expect(storageCodes, {
        'storage_limit_exceeded',
        'insufficient_storage',
        'free_space_unknown',
      });
      expect(codes, containsAll(storageCodes));
    },
  );
  group('a 503 on a review action', () {
    ApiException answer(Map<String, Object?> detail) =>
        ApiException(503, jsonEncode({'detail': detail}));

    test('a final refusal with a sentence shows that sentence', () {
      final text = reviewActionFailedText(
        answer({
          'error': 'library_folder_unusable',
          'message':
              "Your library folder can't be used. Ask the server's admin.",
          'retryable': false,
        }),
      );
      expect(
        text,
        "Your library folder can't be used. Ask the server's admin.",
      );
      expect(text, isNot(contains('Try again in a moment')));
    });

    test('a plain 503 and a retryable one still say the server is busy', () {
      const busy = 'The server is busy. Try again in a moment.';
      expect(reviewActionFailedText(ApiException(503, 'busy')), busy);
      expect(
        reviewActionFailedText(
          answer({
            'error': 'database_busy',
            'message': 'Some other sentence.',
            'retryable': true,
          }),
        ),
        busy,
      );
    });

    test(
      'a final refusal without a sentence still says the server is busy',
      () {
        expect(
          reviewActionFailedText(
            answer({'error': 'library_folder_unusable', 'retryable': false}),
          ),
          'The server is busy. Try again in a moment.',
        );
      },
    );

    test(
      'a final refusal with a blank message still says the server is busy',
      () {
        expect(
          reviewActionFailedText(
            answer({
              'error': 'library_folder_unusable',
              'message': '   ',
              'retryable': false,
            }),
          ),
          'The server is busy. Try again in a moment.',
        );
      },
    );
  });
}

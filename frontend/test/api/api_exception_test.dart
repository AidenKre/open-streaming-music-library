// ApiException exposes the typed error envelope
// ({"detail": {"error", "message", "retryable", ...extra}}) through lazily
// parsed, tolerant getters, replacing the per-feature ad-hoc parsers.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/operations/submission_failure_rules.dart';

ApiException _ex(int status, Object? body) =>
    ApiException(status, body is String ? body : jsonEncode(body));

void main() {
  _refusalTests();
  _openOutcomeTests();
  _signedOutTests();
  group('typed envelope', () {
    final e = _ex(409, {
      'detail': {
        'error': 'history_event_conflict',
        'message': 'Different values.',
        'retryable': false,
        'conflicting_event_uuids': ['a', 'b'],
      },
    });

    test('errorCode', () => expect(e.errorCode, 'history_event_conflict'));
    test('retryable', () => expect(e.retryable, isFalse));
    test('details carries code-specific fields', () {
      expect(e.details?['conflicting_event_uuids'], ['a', 'b']);
    });
    test('detailMessage prefers the human message', () {
      expect(e.detailMessage, 'Different values.');
    });
  });

  test('legacy detail.error without message/retryable', () {
    final e = _ex(409, {
      'detail': {'error': 'revision_conflict', 'current_revision': 7},
    });
    expect(e.errorCode, 'revision_conflict');
    // Unknown is not false: an absent flag stays null.
    expect(e.retryable, isNull);
    expect(e.details?['current_revision'], 7);
    expect(e.detailMessage, 'revision_conflict');
  });

  test('retryable true', () {
    expect(
      _ex(503, {
        'detail': {'error': 'busy', 'message': 'm', 'retryable': true},
      }).retryable,
      isTrue,
    );
  });

  test('string detail: no code, message is the string', () {
    final e = _ex(404, {'detail': 'Track not found'});
    expect(e.errorCode, isNull);
    expect(e.details, isNull);
    expect(e.retryable, isNull);
    expect(e.detailMessage, 'Track not found');
  });

  test('FastAPI validation list detail joins the msgs', () {
    final e = _ex(422, {
      'detail': [
        {
          'loc': ['body', 'x'],
          'msg': 'field required',
          'type': 'missing',
        },
        {
          'loc': ['body', 'y'],
          'msg': 'too long',
          'type': 'string_too_long',
        },
      ],
    });
    expect(e.errorCode, isNull);
    expect(e.detailMessage, 'field required; too long');
  });

  test('non-JSON, non-object and malformed bodies are tolerated', () {
    for (final body in [
      'Internal Server Error',
      '',
      '[1,2]',
      '{"detail": 5}',
      '{"detail": {"error": 3, "retryable": "yes"}}',
      '{"nodetail": true}',
    ]) {
      final e = ApiException(500, body);
      expect(e.errorCode, isNull, reason: body);
      expect(e.retryable, isNull, reason: body);
      expect(e.detailMessage, isNull, reason: body);
    }
  });

  test('statusCode and raw body are unchanged', () {
    final e = ApiException(500, 'raw body');
    expect(e.statusCode, 500);
    expect(e.body, 'raw body');
    expect(e.toString(), 'ApiException(500): raw body');
  });
}

void _refusalTests() {
  group('refusal', () {
    test('every 4xx but 401, 408 and 429 is one, and it is definitive unless '
        'the server calls it retryable', () {
      // status, retryable, is a refusal, is definitive
      const table = [
        (399, null, false, false),
        (400, null, true, true),
        (401, false, false, false),
        (403, null, true, true),
        (404, false, true, true),
        (408, false, false, false),
        (409, null, true, true),
        (413, null, true, true),
        (422, true, true, false),
        (429, false, false, false),
        (499, null, true, true),
        (500, false, false, false),
      ];
      for (final (status, retryable, isRefusal, isDefinitive) in table) {
        final e = _ex(status, {
          'detail': {'error': 'x', 'retryable': ?retryable},
        });
        expect(
          (e.isRefusal, e.isDefinitiveRefusal),
          (isRefusal, isDefinitive),
          reason: '$status, retryable $retryable',
        );
      }
    });

    test('an answer is known by its code, and without one by its status', () {
      final coded = _ex(409, {
        'detail': {'error': 'revision_conflict'},
      });
      expect(coded.codeOrStatus, 'revision_conflict');
      expect(ApiException(404, 'not json').codeOrStatus, 'http_404');
    });
  });
}

void _openOutcomeTests() {
  group('open outcome', () {
    test('a 5xx without the mark of the server and a success that cannot be '
        'read leave it open whether the work was done', () {
      for (final status in [500, 502, 503, 504, 520, 524, 599]) {
        expect(
          ApiException(status, '').leavesOutcomeOpen,
          isTrue,
          reason: '$status',
        );
        expect(
          ApiException(status, '', servedBy: 'server').leavesOutcomeOpen,
          isFalse,
          reason: '$status of the server',
        );
      }
      for (final status in [401, 404, 409, 429, 499]) {
        expect(
          ApiException(status, '').leavesOutcomeOpen,
          isFalse,
          reason: '$status',
        );
      }
      expect(MalformedBodyException(200, 'x').leavesOutcomeOpen, isTrue);
    });
  });
}

void _signedOutTests() {
  group('isUnauthorized', () {
    test('only a 401 answer', () {
      expect(isUnauthorized(ApiException(401, '')), isTrue);
      expect(isUnauthorized(ApiException(403, '')), isFalse);
      expect(
        isUnauthorized(NetworkException('lost', attemptsMade: 1)),
        isFalse,
      );
      expect(
        isUnauthorized(StatusQueryFailed(ApiException(401, ''))),
        isFalse,
        reason: 'the caller unwraps a failed status query first',
      );
    });
  });
}

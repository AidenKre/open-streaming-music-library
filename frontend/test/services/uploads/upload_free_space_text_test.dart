import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';

void main() {
  test(
    'a refused import says whether the server has too little space or cannot '
    'read how much it has',
    () {
      const texts = {
        'insufficient_storage':
            "The server doesn't have enough free space to import this file "
            'right now.',
        'free_space_unknown':
            "The server can't check its free space right now, so this file was "
            'not imported.',
      };
      for (final MapEntry(key: code, value: text) in texts.entries) {
        final refusal = ApiException(
          507,
          jsonEncode({
            'detail': {'error': code},
          }),
        );
        expect(reviewActionFailedText(refusal), text);
        expect(uploadDetailText(.reviewReady, errorCode: code), text);
      }
    },
  );

  test('a file that waits to be sent waits for space only when the server has '
      'too little of it', () {
    expect(
      uploadStatusText(.allocated, errorCode: 'insufficient_storage'),
      'Waiting for space',
    );
    expect(
      uploadStatusText(.allocated, errorCode: 'free_space_unknown'),
      'Waiting for the server',
    );
  });
}

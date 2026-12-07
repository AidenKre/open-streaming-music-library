import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Fails unless the top-level keys of [json] are exactly the keys the server
/// tests list for [answer] in `backend/tests/contracts/answer_keys.json`.
void expectAnswerKeys(String answer, Map<String, dynamic> json) {
  final file = File('../backend/tests/contracts/answer_keys.json');
  final listed = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final expected = listed[answer];
  if (expected == null) {
    fail('answer_keys.json has no entry for "$answer"');
  }
  expect(
    json.keys.toSet(),
    (expected as List<dynamic>).cast<String>().toSet(),
    reason: 'keys of "$answer" differ from answer_keys.json',
  );
}

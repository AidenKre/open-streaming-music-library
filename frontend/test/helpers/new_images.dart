import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

/// How many images were made since the call.
int Function() countNewImages() {
  var made = 0;
  final before = Image.onCreate;
  Image.onCreate = (_) => made++;
  addTearDown(() => Image.onCreate = before);
  return () => made;
}

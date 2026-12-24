import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';

void main() {
  test('shortcuts that differ in one field are not equal', () {
    HomeShortcut shortcut({
      String label = 'Uploads',
      int? count,
      Destination destination = const OpenUploads(),
    }) => HomeShortcut(label: label, count: count, destination: destination);

    expect(shortcut(), shortcut());
    expect(shortcut(count: 0), isNot(shortcut()));
    expect(shortcut(label: 'Downloads'), isNot(shortcut()));
    expect(shortcut(destination: const OpenDownloads()), isNot(shortcut()));
  });
}

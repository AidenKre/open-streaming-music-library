import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';

void main() => _storedFileChangedOnTheServer();

void _storedFileChangedOnTheServer() {
  test('a file changed on the server is told as changed there', () {
    String? detail({bool fromArchive = false}) => uploadDetailText(
      .failed,
      errorCode: 'upload_stored_file_changed',
      fromArchive: fromArchive,
    );
    expect(
      detail(),
      'The file changed on the server after it was uploaded. Add it again.',
    );
    expect(
      detail(fromArchive: true),
      'The file changed on the server after it was uploaded. Add the '
      'archive again.',
    );
  });
}

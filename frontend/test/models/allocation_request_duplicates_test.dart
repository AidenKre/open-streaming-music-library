// The allocation of an upload that is also wanted when the library has it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';

void main() {
  _wireTests();
}

void _wireTests() {
  test('import_duplicates is sent beside auto_import, and an allocation that '
      'does not ask for it has no such field', () {
    Map<String, dynamic> sent({required bool importDuplicates}) =>
        AllocationRequest(
          batchUuid: 'b-1',
          autoImport: true,
          importDuplicates: importDuplicates,
          items: const [],
        ).toJson();

    expect(sent(importDuplicates: true), {
      'batch_uuid': 'b-1',
      'auto_import': true,
      'import_duplicates': true,
      'items': <Object>[],
    });
    expect(sent(importDuplicates: false), {
      'batch_uuid': 'b-1',
      'auto_import': true,
      'items': <Object>[],
    });
  });
}

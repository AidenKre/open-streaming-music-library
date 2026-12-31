import 'package:flutter/widgets.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/upload_panel.dart';
import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/common/value_with_bar.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The storage limit: what the library takes of it, what is still to be sent
/// and what is left.
class UploadStorageCard extends StatelessWidget {
  const UploadStorageCard(this.storage, {super.key, required this.isWide});

  final UploadStorageState storage;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final batch = storage.batchText;
    return UploadPanel(
      title: 'Storage limit',
      isWide: isWide,
      seed: 53,
      titleRoom: isWide ? -2 : 2,
      children: [
        if (storage.libraryText case final library?) ...[
          const SizedBox(height: 4),
          ValueWithBar(
            name: 'Storage used',
            title: Text(
              'Your library',
              style: osml
                  .type(.body)
                  .copyWith(
                    color: osml.color(.text),
                    fontWeight: OsmlWeight.strong,
                  ),
            ),
            value: library,
            share: storage.usedFraction,
          ),
        ],
        if (batch != null) ...[
          const SizedBox(height: 4),
          ValueLine(label: 'This batch', value: batch),
        ],
        if (storage.roomLeftText case final roomLeft?) ...[
          SizedBox(height: batch == null ? 4 : 26),
          ValueLine(label: 'Room left', value: roomLeft),
        ],
      ],
    );
  }
}

import 'package:frontend/ui/common/row_action.dart';

void _ignore() {}

/// What the approved pages offer for the music that is selected, the main one
/// first.
const samplePlayActions = [
  RowAction(label: 'Play', sign: .play, onTap: _ignore),
  RowAction(label: 'Play next', onTap: _ignore),
  RowAction(label: 'Queue', sign: .add, onTap: _ignore),
];

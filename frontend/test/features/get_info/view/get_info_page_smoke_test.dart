import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/page_smoke.dart';
import '../../../ui/common/approved_tag_forms.dart' show nightDrive;
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'get_info_page_stage.dart';

void main() {
  testWidgets(
    'the Get info page holds in each state, at every width and size of text',
    (tester) => smokePage<GetInfoState>(
      tester,
      page: infoPage(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 1000],
      overridesFor: infoFakes,
    ),
  );
}

const _longFacts = GetInfoFacts(
  codec: 'FLAC',
  bitrateKbps: 123456,
  sampleRateHz: 192000,
  bitDepth: 32,
  length: Duration(days: 1),
  channels: 16,
  serverBytes: 123456789012,
  isOnDevice: true,
  deviceBytes: 123456789012,
  deviceQuality: 'Original',
  path:
      '/data/user/0/music/files/downloads/'
      '0f8fad5b-d9cb-469f-a165-70867728950e.flac',
);

final _states = {
  'loading': loadingInfo,
  'gone': goneInfo,
  'failed': infoState(
    status: const ErrorStatus(message: 'Not read.', canRetry: false),
  ),
  'view-only': infoState(),
  'nothing known': infoState(facts: unknownFacts, stored: const {}),
  'no tags': infoState(tags: const []),
  'editing': infoState(edit: const {}),
  'saving': infoState(edit: const {'title': 'Night'}, isSaving: true),
  'long names': infoState(
    facts: _longFacts,
    stored: {
      ...nightDrive,
      'title': longTitle,
      'artist': longArtist,
      'album': longTitle,
    },
    edit: const {'genre': longArtist},
    writesFile: true,
  ),
};

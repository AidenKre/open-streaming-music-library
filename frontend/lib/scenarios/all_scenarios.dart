import 'package:frontend/scenarios/features/album_scenarios.dart';
import 'package:frontend/scenarios/features/artist_scenarios.dart';
import 'package:frontend/scenarios/features/auth_scenarios.dart';
import 'package:frontend/scenarios/features/deletion_review_scenarios.dart';
import 'package:frontend/scenarios/features/downloads_scenarios.dart';
import 'package:frontend/scenarios/features/get_info_scenarios.dart';
import 'package:frontend/scenarios/features/integrations_scenarios.dart';
import 'package:frontend/scenarios/features/item_menu_scenarios.dart';
import 'package:frontend/scenarios/features/library_scenarios.dart';
import 'package:frontend/scenarios/features/player_scenarios.dart';
import 'package:frontend/scenarios/features/queue_scenarios.dart';
import 'package:frontend/scenarios/features/recently_added_scenarios.dart';
import 'package:frontend/scenarios/features/recently_played_scenarios.dart';
import 'package:frontend/scenarios/features/settings_scenarios.dart';
import 'package:frontend/scenarios/features/stats_scenarios.dart';
import 'package:frontend/scenarios/features/upload_review_scenarios.dart';
import 'package:frontend/scenarios/features/uploads_scenarios.dart';
import 'package:frontend/scenarios/scenario.dart';

/// One line per `features/<feature>_scenarios.dart` file.
List<Scenario> allScenarios() => [
  ...albumScenarios(),
  ...artistScenarios(),
  ...authScenarios(),
  ...deletionReviewScenarios(),
  ...downloadsScenarios(),
  ...getInfoScenarios(),
  ...integrationsScenarios(),
  ...itemMenuScenarios(),
  ...libraryScenarios(),
  ...playerScenarios(),
  ...queueScenarios(),
  ...recentlyAddedScenarios(),
  ...recentlyPlayedScenarios(),
  ...settingsScenarios(),
  ...statsScenarios(),
  ...uploadReviewScenarios(),
  ...uploadsScenarios(),
];

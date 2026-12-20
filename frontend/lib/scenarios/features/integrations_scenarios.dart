import 'package:flutter/widgets.dart';
import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/scenarios/fakes/integrations_fakes.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';

/// `integrations_connect`: the Integrations page with its real controller,
/// from not connected to scrobbling. Steps as (label, action):
/// ("Not connected", "open"), ("Waiting for approval", "connect"),
/// ("Ready to opt in", "finish"), ("Scrobbling", "enable").
/// The system browser is faked too, so connecting shows no error.
List<Scenario> integrationsScenarios() => const [
  Scenario(name: 'integrations_connect', open: _connect),
];

ScenarioScreen _connect() => ScenarioScreen(
  home: const IntegrationsPage(),
  overrides: [
    lastfmApiProvider.overrideWithValue(ScenarioLastfmApi()),
    externalBrowserProvider.overrideWithValue(ScenarioBrowser()),
    integrationsFeatureProvider.overrideWith(
      (ref) async => const AdvertisedFeature(
        IntegrationsFeature(
          version: 1,
          lastfm: LastfmIntegration(available: true),
        ),
        fromCache: false,
      ),
    ),
  ],
  steps: [
    const ScenarioStep(label: 'Not connected', action: 'open'),
    _press('Waiting for approval', 'connect', 'integrations.connect'),
    _press('Ready to opt in', 'finish', 'integrations.finish'),
    _press('Scrobbling', 'enable', 'integrations.optIn.confirm'),
  ],
);

ScenarioStep _press(String label, String action, String key) => ScenarioStep(
  label: label,
  action: action,
  run: () async => pressButton(Key(key)),
);

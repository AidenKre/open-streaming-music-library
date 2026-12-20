import 'package:frontend/scenarios/scenario.dart';

/// `integrations_connect`: the Integrations page with its real controller,
/// from not connected to scrobbling. Steps as (label, action):
/// ("Not connected", "open"), ("Waiting for approval", "connect"),
/// ("Ready to opt in", "finish"), ("Scrobbling", "enable").
/// The system browser is faked too, so connecting shows no error.
List<Scenario> integrationsScenarios() => throw UnimplementedError();

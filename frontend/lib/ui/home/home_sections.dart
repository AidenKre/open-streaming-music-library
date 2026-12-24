import 'package:flutter/foundation.dart';
import 'package:frontend/repositories/home_suggestions_service.dart'
    show SuggestionRail;
import 'package:frontend/services/app_settings.dart' show Setting;

// Home's section ids, the setting that shows each suggestion rail
// ([shownSettingOf]) and the rail engagement value, in a file of their own so
// the suggestions controller needs neither the Home page nor the feed view.

/// Stable Home section ids, in feed order. Reserving an id fixes its
/// position; it does not render anything until its feature registers a spec.
abstract final class HomeSectionIds {
  static const search = 'home.search';
  static const syncStatus = 'home.sync_status'; // library sync feedback
  static const entryPoints = 'home.entry_points';
  static const filters = 'home.filters'; // the Downloaded chip
  static const recents = 'home.recents';
  static const rediscover = 'home.rediscover';
  static const moreFromArtists = 'home.more_from_artists';

  static const order = [
    search,
    syncStatus,
    entryPoints,
    filters,
    recents,
    rediscover,
    moreFromArtists,
  ];
}

/// The setting that says whether a suggestion rail is shown on Home.
Setting<bool> shownSettingOf(SuggestionRail rail) => switch (rail) {
  SuggestionRail.rediscover => Setting.showRediscover,
  SuggestionRail.moreFromArtists => Setting.showMoreFromArtists,
};

/// Whether the user is looking into a rail: at its start offset
/// or scrolled in, and whether a pointer is down on it.
@immutable
class RailEngagement {
  const RailEngagement({required this.atStart, required this.pointerDown});

  final bool atStart;
  final bool pointerDown;

  /// At the start with no pointer down: changing the items moves nothing
  /// under the user.
  bool get atRest => atStart && !pointerDown;

  @override
  bool operator ==(Object other) =>
      other is RailEngagement &&
      other.atStart == atStart &&
      other.pointerDown == pointerDown;

  @override
  int get hashCode => Object.hash(atStart, pointerDown);

  @override
  String toString() =>
      'RailEngagement(atStart: $atStart, pointerDown: $pointerDown)';
}

import 'package:frontend/models/server_blocked_reason.dart';

/// Deliberately names all three kinds of server-side change: staleness is
/// revision-derived, so a tag or artwork edit made elsewhere flags a download
/// just like a master conversion does.
String staleDownloadsBannerLabel(int count) => throw UnimplementedError();

/// What a person reads about a blocked session; null when it is not blocked.
({String title, String detail})? serverBlockedTexts(
  ServerBlockedReason reason,
) => throw UnimplementedError();

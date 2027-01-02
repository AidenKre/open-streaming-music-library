import 'dart:async';

/// The [body] of a test in which every timer of less than a second fires in
/// the next turn of the event loop. So a pause the code makes on purpose, such
/// as the one between two answers of a live list, takes no real time.
Future<void> Function() withoutShortWaits(Future<void> Function() body) =>
    () => runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, duration, callback) =>
            parent.createTimer(
              zone,
              duration < const Duration(seconds: 1) ? Duration.zero : duration,
              callback,
            ),
      ),
    );

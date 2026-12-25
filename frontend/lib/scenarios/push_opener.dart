import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// Puts a page on top of the one that is shown, as the runner has no tabs.
class PushOpener implements DestinationOpener {
  const PushOpener(this._context);

  final BuildContext _context;

  @override
  bool takesPlaceOfScreen(Destination destination) => true;

  @override
  void open(Destination destination) => unawaited(
    Navigator.of(_context).push<void>(
      MaterialPageRoute(
        builder: (context) => ColoredBox(
          color: context.osml.color(.background),
          child: pageToPush(context, destination),
        ),
      ),
    ),
  );
}

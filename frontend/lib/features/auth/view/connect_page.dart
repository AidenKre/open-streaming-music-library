import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/features/auth/view/auth_columns.dart';
import 'package:frontend/features/auth/view/auth_head.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/features/auth/view/server_facts_box.dart';
import 'package:frontend/features/auth/view/servers_used.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_field.dart';

/// The address of a server is typed, or taken from those used before.
class ConnectPage extends StatefulWidget {
  const ConnectPage(
    this.state, {
    super.key,
    required this.commands,
    required this.times,
  });

  final AuthConnect state;
  final AuthCommands commands;
  final DeviceTimeFormatter times;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late String _address = widget.state.address ?? '';

  static const _headInsets = EdgeInsets.fromLTRB(_side, _headTop, _side, 0);
  static const _cardInsets = EdgeInsets.fromLTRB(_edge, 0, _edge, _foot);
  static const _side = 18.0;
  static const _headTop = 20.0;
  static const _edge = 12.0;

  /// How wide the second sentence is on a phone, and the left column of a wide
  /// layout.
  static const _askWidth = 240.0;
  static const _column = 480.0;
  static const _foot = 16.0;

  /// Inside the card of a phone, where the values of a server reach further
  /// right than the rest.
  static const _phoneCardInsets = EdgeInsets.fromLTRB(
    _inCard,
    _overForm,
    _inCard - _valuesReach,
    _underForm,
  );
  static const _inCard = 20.0;
  static const _overForm = 40.0;
  static const _underForm = 24.0;
  static const _valuesReach = 14.0;
  static const _overServers = EdgeInsets.only(top: _serversGap);
  static const _serversGap = 16.0;

  /// From the top of a phone to the card, as drawn.
  static const _aboveCard = 222.0;

  @override
  void didUpdateWidget(ConnectPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sent = widget.state.address;
    if (sent != null && sent != oldWidget.state.address) _address = sent;
  }

  void _type(String address) {
    setState(() => _address = address);
    widget.commands.typeAddress(address);
  }

  void _connect() => widget.commands.connect(_address);

  void _use(String address) {
    setState(() => _address = address);
    unawaited(widget.commands.connect(address));
  }

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      final isPhone = !layout.atLeast(.medium);
      final form = _form(
        isWide: isWide,
        valuesReach: isPhone ? _valuesReach : 0,
      );
      if (!isPhone) {
        return AuthColumns(
          head: _head(isWide: isWide),
          form: form,
          cardHeight: 560,
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: _headInsets, child: _head(isWide: false)),
          const SizedBox(height: 9.5),
          Padding(
            padding: _cardInsets,
            child: AuthCard(
              padding: _phoneCardInsets,
              minHeight: math.max(
                0,
                MediaQuery.sizeOf(context).height - _aboveCard - _foot,
              ),
              child: form,
            ),
          ),
        ],
      );
    },
  );

  Widget _head({required bool isWide}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AuthHead(
        title: 'Connect',
        titleStep: isWide ? .displayLarge : .displayConnect,
        belowMark: isWide ? 53 : 31,
      ),
      SizedBox(height: isWide ? 40 : 15),
      const AuthText('The address of your server.'),
      SizedBox(height: isWide ? 6 : 3),
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isWide ? _column : _askWidth),
        child: AuthText.quiet(
          'Ask whoever runs it if you do not have one.',
          step: isWide ? .body : .detail,
          height: isWide ? null : 1.5,
        ),
      ),
      if (isWide && widget.state.knownServers.isNotEmpty) ...[
        const SizedBox(height: 34),
        _servers(),
      ],
    ],
  );

  Widget _form({required bool isWide, required double valuesReach}) {
    final beside = EdgeInsets.only(right: valuesReach);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: beside,
          child: _addressForm(isWide: isWide),
        ),
        if (widget.state.server case final facts?)
          ServerFactsBox(facts, isWide: isWide, valuesReach: valuesReach),
        if (!isWide && widget.state.knownServers.isNotEmpty)
          Padding(padding: beside + _overServers, child: _servers()),
      ],
    );
  }

  Widget _addressForm({required bool isWide}) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        label: 'Server address',
        hint: 'https://music.example.net',
        helper: 'The same address you see in Settings.',
        error: widget.state.error,
        text: _address,
        size: .tall,
        keyboard: TextInputType.url,
        autocorrect: false,
        onChanged: _type,
        onSubmit: (_) => _connect(),
      ),
      SizedBox(height: isWide ? 28 : 18),
      SizedBox(
        height: 48,
        child: Button(
          label: 'Connect',
          kind: .primary,
          isBusy: widget.state.isConnecting,
          onTap: _connect,
        ),
      ),
    ],
  );

  Widget _servers() => ServersUsed(
    servers: widget.state.knownServers,
    times: widget.times,
    isEnabled: !widget.state.isConnecting,
    onUse: _use,
  );
}

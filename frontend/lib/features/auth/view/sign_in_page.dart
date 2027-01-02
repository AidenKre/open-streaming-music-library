import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/features/auth/view/auth_head.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/features/auth/view/signed_out_column.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_field.dart';

/// Signing in to the chosen server.
class SignInPage extends StatefulWidget {
  const SignInPage(this.state, {super.key, required this.commands});

  final AuthSignIn state;
  final AuthCommands commands;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  late String _username = widget.state.username;
  String _password = '';

  static const _cardPadding = EdgeInsets.fromLTRB(_in, _down, _in, _bottom);
  static const _in = 36.0;
  static const _down = 44.0;
  static const _bottom = 8.0;

  /// Above the card, as drawn, and below it.
  static const _around = EdgeInsets.only(top: _above, bottom: _below);
  static const _above = 89.0;
  static const _below = 10.0;

  /// How wide the sentence about the server is, so that it wraps evenly.
  static const _sentenceWidth = 340.0;

  /// Clear of what the button prints below itself.
  static const _underButton = 16.0;

  void _send() => widget.commands.signIn(_username, _password);

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final server = widget.state.serverUrl;
      if (!layout.atLeast(.medium)) {
        return SignedOutColumn(
          title: 'Sign in',
          titleStep: .displaySignIn,
          markTop: 64,
          belowTitle: 54,
          foot: server,
          form: _form(serverLine: null),
        );
      }
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: _around,
          child: SizedBox(
            width: 520,
            child: AuthCard.tapedAcross(
              padding: _cardPadding,
              minHeight: 600,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AuthHead(
                    title: 'Sign in',
                    titleStep: .displaySignInCard,
                    isCentered: true,
                    belowMark: 33,
                  ),
                  const SizedBox(height: 45),
                  _form(serverLine: server == null ? null : 'Server  $server'),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _form({required String? serverLine}) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ..._fields(),
      const SizedBox(height: 36),
      SizedBox(
        height: 48,
        child: Button(
          label: 'Sign in',
          kind: .primary,
          isBusy: widget.state.isSending,
          onTap: _send,
        ),
      ),
      if (serverLine != null) ...[
        const SizedBox(height: 29),
        AuthText.quiet(serverLine, textAlign: TextAlign.center),
      ],
      SizedBox(height: serverLine == null ? _underButton : 4),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _sentenceWidth),
          child: const AuthText.quiet(
            storesSentence,
            textAlign: TextAlign.center,
          ),
        ),
      ),
      _otherWays(),
    ],
  );

  List<Widget> _fields() => [
    if (widget.state.serverUrl case final server?) ...[
      TextField(
        label: 'Server',
        text: server,
        size: .tall,
        isReadOnly: true,
        onChanged: (_) {},
      ),
      const SizedBox(height: 24),
    ],
    TextField(
      label: 'Username',
      text: _username,
      size: .tall,
      action: TextInputAction.next,
      autocorrect: false,
      autofillHints: const [AutofillHints.username],
      onChanged: (text) => setState(() => _username = text),
    ),
    const SizedBox(height: 24),
    TextField(
      label: 'Password',
      text: _password,
      error: widget.state.error,
      size: .tall,
      isObscured: true,
      autofillHints: const [AutofillHints.password],
      onChanged: (text) => setState(() => _password = text),
      onSubmit: (_) => _send(),
    ),
  ];

  Widget _otherWays() => Wrap(
    alignment: WrapAlignment.center,
    spacing: 24,
    children: [
      Button(
        label: 'Create account',
        kind: .textOnly,
        enabled: !widget.state.isSending,
        onTap: widget.commands.pressCreateAccount,
      ),
      Button(
        label: 'Change server',
        kind: .textOnly,
        enabled: !widget.state.isSending,
        onTap: widget.commands.changeServer,
      ),
    ],
  );
}

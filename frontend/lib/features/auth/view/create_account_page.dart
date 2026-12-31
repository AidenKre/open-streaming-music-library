import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_columns.dart';
import 'package:frontend/features/auth/view/auth_head.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/features/auth/view/signed_out_column.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// Creating an account on the chosen server, or the sentence that it takes
/// none.
class CreateAccountPage extends StatefulWidget {
  const CreateAccountPage(this.state, {super.key, required this.commands});

  final AuthSignIn state;
  final AuthCommands commands;

  @override
  State<CreateAccountPage> createState() => _CreateAccountPageState();
}

class _CreateAccountPageState extends State<CreateAccountPage> {
  late String _username = widget.state.username;
  String _password = '';
  String _confirmation = '';

  static const _title = 'New account';

  void _send() => widget.commands.register(_username, _password, _confirmation);

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      if (!layout.atLeast(.medium)) {
        return SignedOutColumn(
          title: _title,
          titleStep: .displayConnect,
          markTop: 40,
          belowMark: 35,
          belowTitle: 27,
          foot: widget.state.serverUrl,
          form: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ..._lines(isCentered: true),
              const SizedBox(height: 22),
              _form(isWide: false, isCentered: true),
            ],
          ),
        );
      }
      return AuthColumns(
        head: _head(isWide: isWide),
        form: _form(isWide: isWide),
        cardHeight: 480,
      );
    },
  );

  List<Widget> _lines({required bool isCentered, bool isWide = false}) {
    final align = isCentered ? TextAlign.center : TextAlign.start;
    return [
      if (widget.state.serverUrl case final server?)
        AuthText('An account on $server.', textAlign: align),
      const SizedBox(height: 6),
      AuthText.quiet(
        'Your library and downloads stay yours.',
        textAlign: align,
        step: isWide ? .body : .detail,
      ),
    ];
  }

  Widget _head({required bool isWide}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AuthHead(
        title: _title,
        titleStep: isWide ? .displayLarge : .displayConnect,
        belowMark: isWide ? 53 : 24,
      ),
      SizedBox(height: isWide ? 40 : 20),
      ..._lines(isCentered: false, isWide: isWide),
      if (isWide) ...[
        const SizedBox(height: 118),
        const Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(width: 420, height: 220, child: TonerPatch(seed: 3)),
        ),
      ],
    ],
  );

  Widget _form({required bool isWide, bool isCentered = false}) {
    final closed = widget.state.closedNotice;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (closed != null)
          AuthText(closed, textAlign: isCentered ? .center : .start)
        else
          ..._fields(isWide: isWide),
        const SizedBox(height: 14),
        SizedBox(
          height: 48,
          child: Button(
            label: 'I have an account',
            enabled: !widget.state.isSending,
            onTap: widget.commands.pressHaveAccount,
          ),
        ),
        const SizedBox(height: 14),
        const AuthText.quiet(storesSentence, textAlign: TextAlign.center),
      ],
    );
  }

  List<Widget> _fields({required bool isWide}) => [
    TextField(
      label: 'Username',
      text: _username,
      size: .tall,
      action: TextInputAction.next,
      autocorrect: false,
      autofillHints: const [AutofillHints.newUsername],
      onChanged: (text) => setState(() => _username = text),
    ),
    const SizedBox(height: 12),
    TextField(
      label: 'Password',
      text: _password,
      helper: passwordRule,
      size: .tall,
      isObscured: true,
      action: TextInputAction.next,
      autofillHints: const [AutofillHints.newPassword],
      onChanged: (text) => setState(() => _password = text),
    ),
    SizedBox(height: isWide ? 15.5 : 12),
    TextField(
      label: 'Confirm password',
      text: _confirmation,
      error: widget.state.error,
      size: .tall,
      isObscured: true,
      autofillHints: const [AutofillHints.newPassword],
      onChanged: (text) => setState(() => _confirmation = text),
      onSubmit: (_) => _send(),
    ),
    const SizedBox(height: 20),
    SizedBox(
      height: 48,
      child: Button(
        label: 'Create account',
        kind: .primary,
        isBusy: widget.state.isSending,
        onTap: _send,
      ),
    ),
  ];
}

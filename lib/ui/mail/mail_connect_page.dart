import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../state/mail.dart';
import '../assistant/assistant_model_page.dart' show SettingsInputRow;
import '../browser/browser.dart';
import '../settings/settings_widgets.dart';
import 'mail_account_page.dart';
import 'mail_labels.dart';

/// 接一个邮箱：填地址与授权码，两个服务器都登录成功才存。
///
/// 给了 [account] 是更新它的授权码，成功后回到它那一页；没给是新接一个，成功后换成新邮箱
/// 那一页。
class MailConnectPage extends ConsumerStatefulWidget {
  const MailConnectPage({super.key, required this.kind, this.account});

  final MailKind kind;
  final MailAccount? account;

  @override
  ConsumerState<MailConnectPage> createState() => _MailConnectPageState();
}

/// 提示的轻重：没填全是警示色，服务器拒绝是人大红。
typedef _Problem = ({String text, bool wrong});

class _MailConnectPageState extends ConsumerState<MailConnectPage> {
  late final _address = TextEditingController(text: switch (widget.account) {
    final a? => widget.kind.domain == null ? a.address : a.address.split('@').first,
    null => '',
  });
  final _code = TextEditingController();
  late final _imap = TextEditingController(text: widget.account?.imapHost ?? '');
  late final _smtp = TextEditingController(text: widget.account?.smtpHost ?? '');

  /// 用户自己填过服务器地址，不再跟着邮箱地址改。清空了又接着跟。
  late bool _imapOwn = _imap.text.isNotEmpty;
  late bool _smtpOwn = _smtp.text.isNotEmpty;
  // 一行里除了输入框还有能点的地方，默认的「下一个」会停在那上面，所以指明去哪一格。
  final _codeFocus = FocusNode();
  final _imapFocus = FocusNode();
  final _smtpFocus = FocusNode();
  bool _showCode = false;
  bool _busy = false;
  _Problem? _problem;

  bool get _other => widget.kind == MailKind.other;

  @override
  void dispose() {
    for (final c in [_address, _code, _imap, _smtp]) {
      c.dispose();
    }
    for (final f in [_codeFocus, _imapFocus, _smtpFocus]) {
      f.dispose();
    }
    super.dispose();
  }

  void _edited() => setState(() => _problem = null);

  /// 服务器地址多半能从邮箱地址看出来，先替用户填上，仍然可以改。
  void _addressEdited() {
    if (_other) {
      final hosts = guessMailHosts(_address.text);
      if (!_imapOwn) _imap.text = hosts?.imap ?? '';
      if (!_smtpOwn) _smtp.text = hosts?.smtp ?? '';
    }
    _edited();
  }

  void _warn(String text) => setState(() => _problem = (text: text, wrong: false));

  Future<void> _paste() async {
    final l10n = L10n.of(context);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    // 授权码是一串字母数字（QQ 的分段复制时带空格）；剪贴板里是别的东西就不填进去。
    final code = text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^[\x21-\x7e]{6,64}$').hasMatch(code)) return _warn(l10n.mailNoClipboard);
    _code.text = code;
    _edited();
  }

  /// 用户可能连着 @ 后面一起填了：照填的来。
  String get _fullAddress {
    final text = _address.text.trim();
    final domain = widget.kind.domain;
    return domain == null || text.contains('@') ? text : '$text@$domain';
  }

  Future<void> _connect() async {
    if (_busy) return;
    final l10n = L10n.of(context);
    final code = _code.text.trim();
    if (_address.text.trim().isEmpty) return _warn(l10n.mailNoAddress);
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_fullAddress)) return _warn(l10n.mailBadAddress);
    if (code.isEmpty) return _warn(l10n.mailNoCode);
    if (_other && (_imap.text.trim().isEmpty || _smtp.text.trim().isEmpty)) return _warn(l10n.mailNoHosts);

    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _problem = null;
    });
    final notifier = ref.read(mailAccountsProvider.notifier);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final existing = widget.account ??
          (await ref.read(mailAccountsProvider.future))
              .where((a) => a.address.toLowerCase() == _fullAddress.toLowerCase())
              .firstOrNull;
      final fresh = MailAccount(
        id: existing?.id ?? DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        kind: widget.kind,
        address: _fullAddress,
        code: code,
        imapHost: widget.kind.imapHost ?? _imap.text.trim(),
        smtpHost: widget.kind.smtpHost ?? _smtp.text.trim(),
        name: existing?.name ?? '',
        folders: existing?.folders ?? const [MailFolder.inbox],
        range: existing?.range ?? MailRange.quarter,
        blocked: existing?.blocked ?? const [],
        remi: existing?.remi ?? true,
      );
      await ref.read(mailClientProvider).check(fresh);
      await notifier.put(fresh);
      // 连接的这几秒里用户可能已经离开这一页：邮箱照样接好了，页面不再动。
      if (!mounted) return;
      messenger.showRucSnackBar(l10n.mailConnected);
      if (widget.account != null) {
        navigator.pop();
      } else {
        await navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => MailAccountPage(id: fresh.id)));
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _problem = (text: error is MailAuthFailure ? l10n.mailWrongCode : mailFailureText(l10n, error), wrong: true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final problem = _problem;
    final console = widget.kind.console;
    const label = 92.0;
    return Scaffold(
      body: RucPage(
        title: mailKindName(l10n, widget.kind),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucMaybe(
                child: problem == null
                    ? null
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                        child: SizedBox(
                          width: double.infinity,
                          child: Text(problem.text, style: t.rowMeta.copyWith(color: problem.wrong ? c.brand : c.warning)),
                        ),
                      ),
              ),
              RucButton(
                label: _busy ? l10n.mailConnecting : l10n.mailConnect,
                primary: true,
                busy: _busy,
                onPressed: _connect,
              ),
            ],
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          SettingsGroup(
            first: true,
            footer: switch (widget.kind) {
              MailKind.ruc => l10n.mailHowRuc,
              MailKind.qq => l10n.mailHowQq,
              MailKind.netease163 => l10n.mailHow163,
              MailKind.other => l10n.mailHowOther,
            },
            children: [
              SettingsInputRow(
                label: l10n.mailAddress,
                labelWidth: label,
                controller: _address,
                keyboard: TextInputType.emailAddress,
                hint: _other ? 'name@example.com' : null,
                suffix: switch (widget.kind.domain) {
                  final String domain when !_address.text.contains('@') => '@$domain',
                  _ => null,
                },
                onChanged: _addressEdited,
                onDone: () {},
                action: TextInputAction.next,
                onSubmitted: _codeFocus.requestFocus,
              ),
              SettingsInputRow(
                label: l10n.mailCode,
                labelWidth: label,
                controller: _code,
                focusNode: _codeFocus,
                obscure: !_showCode,
                onChanged: _edited,
                onDone: () {},
                action: _other ? TextInputAction.next : TextInputAction.done,
                onSubmitted: _other ? _imapFocus.requestFocus : _connect,
                trailing: RucSwitcher(
                  fast: true,
                  alignment: Alignment.centerRight,
                  child: _code.text.isEmpty
                      ? RucTextButton(key: const ValueKey('paste'), label: l10n.mailPaste, onPressed: _paste)
                      : IconButton(
                          key: const ValueKey('eye'),
                          tooltip: _showCode ? l10n.mailHideCode : l10n.mailShowCode,
                          onPressed: () => setState(() => _showCode = !_showCode),
                          icon: RucSwitcher(
                            fast: true,
                            scale: true,
                            alignment: Alignment.center,
                            child: Icon(
                              _showCode ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                              key: ValueKey(_showCode),
                              size: 20,
                              color: c.textTertiary,
                            ),
                          ),
                        ),
                ),
              ),
              if (_other) ...[
                SettingsInputRow(
                  label: l10n.mailImap,
                  labelWidth: label,
                  controller: _imap,
                  focusNode: _imapFocus,
                  keyboard: TextInputType.url,
                  hint: 'imap.example.com',
                  onChanged: () {
                    _imapOwn = _imap.text.isNotEmpty;
                    _edited();
                  },
                  onDone: () {},
                  action: TextInputAction.next,
                  onSubmitted: _smtpFocus.requestFocus,
                ),
                SettingsInputRow(
                  label: l10n.mailSmtp,
                  labelWidth: label,
                  controller: _smtp,
                  focusNode: _smtpFocus,
                  keyboard: TextInputType.url,
                  hint: 'smtp.example.com',
                  onChanged: () {
                    _smtpOwn = _smtp.text.isNotEmpty;
                    _edited();
                  },
                  onDone: () {},
                  action: TextInputAction.done,
                  onSubmitted: _connect,
                ),
              ],
            ],
          ),
          if (console != null)
            SettingsGroup(
              children: [
                SettingsTile(
                  title: l10n.mailGetCode,
                  external: true,
                  onTap: () => openInApp(context, Uri.parse(console), mailKindName(l10n, widget.kind)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

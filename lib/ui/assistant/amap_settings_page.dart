import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agent/places/amap.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/places.dart';
import '../failure.dart' show errorReason;
import '../settings/settings_widgets.dart';
import 'assistant_model_page.dart' show SettingsInputRow;

/// 高德开放平台的控制台：登录后在「应用管理 › 我的应用」里建 Key。
final _console = Uri.parse('https://console.amap.com/dev/key/app');

sealed class _Test {
  const _Test();
}

class _TestOk extends _Test {
  const _TestOk(this.ms);
  final int ms;
}

class _TestFailed extends _Test {
  const _TestFailed(this.message);
  final String message;
}

class _TestEmpty extends _Test {
  const _TestEmpty();
}

/// 位置与地图 › 高德地图：填 Key、测试连接。Key 在离开这一页、输入完或测试前存。
class AmapSettingsPage extends ConsumerStatefulWidget {
  const AmapSettingsPage({super.key, required this.initial});

  final String? initial;

  @override
  ConsumerState<AmapSettingsPage> createState() => _AmapSettingsPageState();
}

class _AmapSettingsPageState extends ConsumerState<AmapSettingsPage> {
  late final _key = TextEditingController(text: widget.initial ?? '');
  late final _notifier = ref.read(amapKeyProvider.notifier);
  late String _saved = widget.initial ?? '';
  bool _showKey = false;
  bool _testing = false;
  _Test? _result;

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    _save();
    _key.dispose();
    super.dispose();
  }

  void _save() {
    final text = _key.text.trim();
    if (text == _saved) return;
    _saved = text;
    _notifier.save(text);
  }

  Future<void> _test() async {
    final key = _key.text.trim();
    if (key.isEmpty) {
      setState(() => _result = const _TestEmpty());
      return;
    }
    _save();
    setState(() {
      _testing = true;
      _result = null;
    });
    final watch = Stopwatch()..start();
    _Test result;
    try {
      await ref.read(amapClientFactoryProvider)(key).check();
      result = _TestOk(watch.elapsedMilliseconds);
    } on AmapError catch (error) {
      result = _TestFailed(error.reason);
    } on Object catch (error) {
      if (!mounted) return;
      result = _TestFailed(errorReason(L10n.of(context), error));
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final result = _result;
    return Scaffold(
      body: RucPage(
        title: l10n.amapTitle,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucExpand(
                open: result != null,
                builder: (context) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                  child: switch (result) {
                    _TestOk(:final ms) => Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.check_rounded, size: 18, color: c.positive),
                          const SizedBox(width: Gap.xs + 2),
                          Expanded(child: Text(l10n.amapTestOk(ms), style: t.rowMeta.copyWith(color: c.positive))),
                        ],
                      ),
                    _TestFailed(:final message) =>
                      Text(l10n.amapTestFailed(message), style: t.rowMeta.copyWith(color: c.brand)),
                    _TestEmpty() => Text(l10n.amapTestEmpty, style: t.rowMeta.copyWith(color: c.warning)),
                    null => const SizedBox.shrink(),
                  },
                ),
              ),
              RucButton(label: l10n.amapTest, primary: true, busy: _testing, onPressed: _test),
            ],
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset + Gap.xs, 0),
            child: Text(l10n.amapIntro, style: t.rowMeta.copyWith(color: c.textSecondary)),
          ),
          SettingsGroup(
            footer: l10n.amapHowTo,
            children: [
              SettingsInputRow(
                label: l10n.amapKeyLabel,
                controller: _key,
                obscure: !_showKey,
                onChanged: () => setState(() => _result = null),
                onDone: _save,
                trailing: IconButton(
                  tooltip: _showKey ? l10n.assistantSettingsHideKey : l10n.assistantSettingsShowKey,
                  onPressed: () => setState(() => _showKey = !_showKey),
                  icon: RucSwitcher(
                    fast: true,
                    alignment: Alignment.center,
                    child: Icon(
                      _showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      key: ValueKey(_showKey),
                      size: 20,
                      color: c.textTertiary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsTile(
                title: l10n.amapOpenConsole,
                external: true,
                onTap: () => launchUrl(_console, mode: LaunchMode.externalApplication),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

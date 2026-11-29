import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../auth/topology.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import 'webvpn_pass.dart';

/// 真人登录界面。
///
/// 每次页面加载结束就采集一次 Cookie 并调用 [verifyWith] 的探针；探针不再报
/// 失效即视为登录完成。以探针而非 Cookie 名称做判据，是因为两个认证方的凭据
/// 命名完全不同，而探针对两者同样适用，不引入任何假设。
class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.provider,
    required this.verifyWith,
    required this.store,
    required this.manager,
    this.entry,
  });

  final IdentityProvider provider;

  /// 打开哪个地址。不给就是认证方的登录入口，见 [RemoteSystem.loginEntry]。
  final Uri? entry;

  /// 用哪个子系统的探针确认登录已完成。取该认证方登录后必然可用的那一个。
  final RemoteSystem verifyWith;

  final SessionStore store;
  final SessionManager manager;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _webVpn = WebVpnPass();
  String? _status;
  bool _checking = false;
  bool _againAfterCurrent = false;

  /// 每次页面加载结束都要检查一次，但检查本身要发网络探针、耗一两秒。
  ///
  /// 期间到达的加载事件**不能丢弃**：CAS 提交登录后会连续触发多次加载，真正
  /// 带着新凭据的那一次很可能正好落在上一次检查进行中。丢掉它之后再无事件触发，
  /// 登录页就会一直停住——表现为「输入完点登录没反应」。所以这里只记下「还需要
  /// 再查一次」，等当前这次结束后补做。
  Future<void> _checkAfterLoad() async {
    if (_checking) {
      _againAfterCurrent = true;
      return;
    }
    _checking = true;
    try {
      do {
        _againAfterCurrent = false;
        if (await _checkOnce()) return;
      } while (_againAfterCurrent);
    } finally {
      _checking = false;
    }
  }

  /// 采集一轮 Cookie 并验证，已登录返回 true（此时界面已关闭）。
  Future<bool> _checkOnce() async {
    final harvested = await widget.store.harvest(widget.provider.cookieOrigins);
    if (!mounted) return true;
    setState(() => _status = L10n.of(context).loginHarvested);

    try {
      await widget.manager.probe(widget.verifyWith);
    } on SessionExpired catch (expired) {
      if (mounted) {
        final l10n = L10n.of(context);
        setState(() => _status = expired is SecondFactorRequired
            ? l10n.loginSecondFactor
            : l10n.loginNotYet);
      }
      return false;
    }

    if (harvested == 0) {
      throw StateError('探针已通过，但一条 Cookie 都没有采集到——'
          '${widget.provider.id.name} 的凭据不在 cookieOrigins 所列的来源下');
    }
    if (!mounted) return true;
    Navigator.of(context).pop(true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucFixedPage(
        title: widget.provider.label(l10n),
        pinned: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
          child: Text(_status ?? l10n.loginWaiting, style: context.type.rowMeta),
        ),
        body: InAppWebView(
          initialUrlRequest: URLRequest(
            url: WebUri((widget.entry ?? widget.provider.loginEntry).toString()),
          ),
          onLoadStop: (controller, url) async {
            // 微人大的登录页在校外也挡在网关后面。
            await _webVpn.onLoadStop(controller, url);
            await _checkAfterLoad();
          },
        ),
      ),
    );
  }
}

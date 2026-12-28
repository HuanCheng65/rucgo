import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../auth/credentials.dart';
import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../auth/topology.dart';
import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import 'failure.dart';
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
  InAppWebViewController? _controller;
  bool _steered = false;
  String? _status;

  /// 上一次验证本身没跑成（断网、超时），状态行后面给「重试」。
  bool _failed = false;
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
    if (_failed) setState(() => _failed = false);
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

    // 用户还在登录页上就不去查。查的时候原生连不上会让无头 WebView 去走一遍入口，它
    // 也会打开统一身份认证的登录页、领一份新的会话 Cookie；两个 WebView 共用 Cookie，
    // 用户这边的登录表单就对不上了，提交了也登不进去。
    final here = await _controller?.getUrl().timeout(const Duration(seconds: 3), onTimeout: () => null);
    final atForm = here != null && SessionManager.atLoginPage(Uri.parse(here.toString()));
    widget.manager.loginFormOpen = atForm;
    if (atForm) {
      if (mounted) setState(() => _status = L10n.of(context).loginWaiting);
      return false;
    }

    final transport = widget.verifyWith.credential;
    if (transport is StorageTokenTransport && !await _adoptVisibleToken(transport)) {
      if (mounted) setState(() => _status = L10n.of(context).loginNotYet);
      return false;
    }

    try {
      // 凭据在本地存储里的系统，上面已经从眼前这一页取到了；探针失效就是真没登好，
      // 不再另开 WebView 重读，见 [SessionManager.adoptToken]。
      await widget.manager.probe(widget.verifyWith,
          refresh: transport is! StorageTokenTransport);
    } on SessionExpired catch (expired) {
      if (mounted) {
        final l10n = L10n.of(context);
        setState(() => _status = expired is SecondFactorRequired
            ? l10n.loginSecondFactor
            : l10n.loginNotYet);
      }
      await _steerTo(expired.system);
      return false;
    } on Object catch (error, stack) {
      // 探针本身出了别的错（断网、超时）。以前这里不接，错误落进没人管的 Future，
      // 状态停在「已采集」，之后没有新的加载事件，登录页看上去就卡住了。说清原因、给
      // 「重试」；下一次加载也还会再查。原始报错只进开发日志。
      log('验证登录时出错', name: 'login', error: error, stackTrace: stack);
      if (mounted) {
        final l10n = L10n.of(context);
        setState(() {
          final reason = errorReason(l10n, error);
          // 认不出的错，errorReason 照给原文；这里只说「出错了」一类的话。
          _status = l10n.loginCheckFailed(reason == '$error' ? l10n.reasonOther : reason);
          _failed = true;
        });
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

  /// 网页里已经登着、App 却还是换不来会话时，把眼前这一页带到那个系统自己的入口。
  ///
  /// 原生与无头 WebView 都试过了（见 [SessionManager.probe] 里的重试），仍不行，多半
  /// 是统一身份认证对这个系统还要人做点什么，比如二次身份验证，而用户眼前停着的是
  /// 门户首页，看不到那一步，只看见「尚未登录」（2026-12-01 内测截图）。带过去，要
  /// 做的事就摆在用户面前；做完页面加载结束，照常再查一次。每个登录页只带一次，免得
  /// 来回跳。
  Future<void> _steerTo(RemoteSystem system) async {
    final controller = _controller;
    if (_steered || controller == null || !mounted) return;
    final at = await controller.getUrl().timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (at == null || SessionManager.atLoginPage(Uri.parse(at.toString()))) return;
    final entry = SessionManager.webEntry(system);
    if (at.host == entry.host) return;
    _steered = true;
    await controller.loadUrl(urlRequest: URLRequest(url: WebUri(entry.toString())));
  }

  /// 从用户眼前这一页的本地存储里取凭据，交给 [SessionManager.adoptToken]。
  ///
  /// 页面要在凭据的站点上才取。单页应用换完票回到教务、加载结束之后，还要再跑一会儿
  /// 脚本才把凭据写进去，而那之后不会再有加载事件，所以在这里多等一会儿。
  Future<bool> _adoptVisibleToken(StorageTokenTransport transport) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (mounted && DateTime.now().isBefore(deadline)) {
      final controller = _controller;
      if (controller == null) return false;
      final at = await controller.getUrl().timeout(const Duration(seconds: 3), onTimeout: () => null);
      if (at == null || at.host != transport.origin.host) return false;
      final token = await controller
          .evaluateJavascript(source: 'window.localStorage.getItem(${jsonEncode(transport.storageKey)})')
          .timeout(const Duration(seconds: 3), onTimeout: () => null);
      if (token is String && await widget.manager.adoptToken(widget.verifyWith, token)) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  @override
  void dispose() {
    widget.manager.loginFormOpen = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucFixedPage(
        title: widget.provider.label(l10n),
        actions: [
          RucBarAction(
            icon: Icons.refresh,
            tooltip: l10n.actionRefresh,
            onPressed: () => unawaited(_controller?.reload()),
          ),
        ],
        pinned: Padding(
          padding: EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, _failed ? Gap.xs : pageInset, _failed ? 0 : Gap.s),
          child: Row(
            children: [
              // 走到哪一步，新旧两句交替。只淡入淡出，不让高度一帧帧地变：下面是网页，跟着
              // 改大小要一遍遍重排。
              Expanded(
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.centerLeft,
                  child: Text(_status ?? l10n.loginWaiting,
                      key: ValueKey(_status), style: context.type.rowMeta),
                ),
              ),
              RucSwitcher(
                fast: true,
                alignment: Alignment.centerRight,
                child: _failed
                    ? RucTextButton(label: l10n.actionRetry, onPressed: () => unawaited(_checkAfterLoad()))
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
        body: InAppWebView(
          initialUrlRequest: URLRequest(
            url: WebUri((widget.entry ?? widget.provider.loginEntry).toString()),
          ),
          // 本地存储里那个被拒的凭据，页面一打开就删掉，让它直接去换新的；不删的话
          // 页面拿着它照常显示，[_adoptVisibleToken] 却不收，登录页停在「还没登录」。
          initialUserScripts: switch (widget.verifyWith.credential) {
            StorageTokenTransport(:final origin, :final storageKey) => UnmodifiableListView([
                UserScript(
                  source: dropDeadTokenScript(
                      storageKey, widget.manager.rejectedToken(widget.verifyWith)),
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  allowedOriginRules: {'${origin.scheme}://${origin.host}'},
                ),
              ]),
            _ => null,
          },
          onWebViewCreated: (controller) => _controller = controller,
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

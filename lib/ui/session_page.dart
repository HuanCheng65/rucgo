import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../auth/topology.dart';
import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../systems/json.dart';
import 'card/exchange_log_page.dart';
import 'login_page.dart';

/// 一条日志。
///
/// 屏幕上显示截短版，复制出去的是完整版。两者分开，是因为「防止个人信息随手截图
/// 外泄」和「排查问题需要看到完整内容」本就是两件事，先前把它们做成同一个开关，
/// 结果两头都不好用。
class _Entry {
  _Entry(this.at, this.display, this.full);

  final String at;
  final String display;
  final String full;
}

/// 会话调试界面。
///
/// 分两段，对应学校 IT 系统的真实结构：上面是**认证方**（用户实际登录的对象），
/// 下面是**子系统探针**（各自持有独立会话）。
class SessionPage extends StatefulWidget {
  const SessionPage({super.key, required this.store, required this.manager});

  final SessionStore store;
  final SessionManager manager;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> {
  /// 成功响应在屏幕上只显示开头这么多字符：响应体里含姓名、学号、手机号。
  static const _successPreview = 80;

  /// 失败响应放宽到这个长度。错误页与错误码不含个人信息，而定位问题恰恰需要它们。
  static const _failurePreview = 400;

  final _log = <_Entry>[];

  void _write(String display, {String? full}) {
    final at = DateTime.now().toIso8601String().substring(11, 19);
    setState(() => _log.insert(0, _Entry(at, display, full ?? display)));
  }

  void _writeHops(List<String> hops) {
    for (final hop in hops) {
      _write('  → $hop');
    }
  }

  Future<void> _copyAll() async {
    final l10n = L10n.of(context);
    final text = _log.reversed.map((e) => '${e.at}  ${e.full}').join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showRucSnackBar(l10n.logCopied(_log.length));
  }

  String _preview(String body, int status) {
    final limit =
        status >= 200 && status < 300 ? _successPreview : _failurePreview;
    return body.length > limit ? '${body.substring(0, limit)}…' : body;
  }

  Future<void> _login(IdentityProvider provider, RemoteSystem verifyWith) async {
    final l10n = L10n.of(context);
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => LoginPage(
          provider: provider,
          verifyWith: verifyWith,
          store: widget.store,
          manager: widget.manager,
        ),
      ),
    );
    if (!mounted) return;
    _write(ok == true
        ? l10n.logLoginDone(provider.label(l10n))
        : l10n.logLoginAborted(provider.label(l10n)));
  }

  /// 把响应的**结构**整段打出来——键名、类型、集合长度，没有取值。
  ///
  /// 与上面那个 80 字符的上限是配套的，不是绕开它：那条限制拦的是内容，而接一个
  /// 新接口时真正要看的是字段长什么样。两者分开之后，既不必为了写解析代码去放宽
  /// 上限，也不用靠 80 个字符猜剩下的。
  void _writeShape(dynamic body) {
    final Object? decoded;
    try {
      decoded = body is String ? jsonDecode(body) : body;
    } on FormatException {
      // 不是 JSON——多半被重定向到了 HTML 页面。上面那行预览已经说明问题了。
      return;
    }
    _write('  结构 ${describeJsonShape(decoded)}');
  }

  Future<void> _probe(RemoteSystem system) async {
    final l10n = L10n.of(context);
    _write(l10n.logProbing(system.probe.toString()));
    final hops = <String>[];
    try {
      final response = await widget.manager.probe(system, hops: hops);
      final status = response.statusCode!;
      final body = response.data.toString();
      if (!mounted) return;
      _writeHops(hops);
      _write(l10n.logProbeResult(status, body.length, _preview(body, status)),
          full: l10n.logProbeResult(status, body.length, body));
      _writeShape(response.data);
    } on SessionExpired catch (e) {
      if (!mounted) return;
      _writeHops(hops);
      _write(e is SecondFactorRequired
          ? l10n.logSecondFactor(system.provider.label(l10n), e.terminal.toString())
          : l10n.logSessionExpired(system.provider.label(l10n), e.terminal.toString()));
      // 把判定为失效的那个响应也打出来：同样是「未认证」，服务端给的错误码不同，
      // 指向的原因完全不同。
      final failed = e.response;
      if (failed != null) {
        final status = failed.statusCode!;
        final body = failed.data.toString();
        _write(l10n.logProbeResult(status, body.length, _preview(body, status)),
            full: l10n.logProbeResult(status, body.length, body));
      }
    } catch (error) {
      // 调试页是唯一该兜住所有异常的地方：它存在的意义就是把失败摆出来。此前
      // 这里只捕获 SessionExpired，换令牌抛出的错误落进了没人处理的 Future，
      // 屏幕上只留下一行「探测中」，看起来像卡死——真正的原因只在 logcat 里。
      if (!mounted) return;
      _writeHops(hops);
      _write('$error');
    }
  }

  /// 单独走一遍会话引导地址。
  ///
  /// 与探测分开，才能区分「引导本身没走通」和「引导走通了但业务接口另有原因
  /// 失败」——这两种情况需要的下一步完全不同。
  Future<void> _bootstrap(RemoteSystem system) async {
    final l10n = L10n.of(context);
    final url = system.bootstrap!;
    _write(l10n.logBootstrapping(url.toString()));
    final hops = <String>[];
    final (terminal, response) =
        await widget.manager.traceBootstrap(system, hops: hops);
    final status = response.statusCode!;
    final body = response.data.toString();
    if (!mounted) return;
    _writeHops(hops);
    _write(l10n.logTerminal(terminal.toString()));
    _write(l10n.logProbeResult(status, body.length, _preview(body, status)),
        full: l10n.logProbeResult(status, body.length, body));
  }

  Future<void> _providerCookies(IdentityProvider provider) async {
    await _dumpCookies(provider.cookieOrigins);
  }

  Future<void> _systemCookies(RemoteSystem system) async {
    await _dumpCookies(system.cookiePaths);
    if (!mounted) return;
    _write(await widget.manager.describeCredential(system));
  }

  Future<void> _dumpCookies(List<Uri> origins) async {
    final l10n = L10n.of(context);
    for (final origin in origins) {
      final cookies = await widget.store.cookiesFor(origin);
      if (!mounted) return;
      _write(l10n.logCookies(origin.toString(), cookies.length,
          cookies.map((c) => c.name).join(', ')));
    }
  }

  Widget _row(BuildContext context, String label, List<Widget> actions) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.s, Gap.xs),
          child: Row(
            children: [
              Expanded(child: Text(label, style: context.type.rowTitle)),
              ...actions,
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Scaffold(
      body: RucPage(
        title: l10n.sessionDebugTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        actions: [
          RucBarAction(
            tooltip: l10n.actionCopyAll,
            icon: Icons.copy_all_rounded,
            onPressed: _log.isEmpty ? null : _copyAll,
          ),
          RucBarAction(
            tooltip: l10n.actionClearLog,
            icon: Icons.delete_outline_rounded,
            onPressed: _log.isEmpty ? null : () => setState(_log.clear),
          ),
          RucBarAction(
            tooltip: l10n.actionClearSessions,
            icon: Icons.logout_rounded,
            onPressed: () async {
              await widget.manager.clear();
              if (!mounted) return;
              _write(l10n.logSessionsCleared);
            },
          ),
        ],
        children: [
          RucSectionLabel(text: l10n.sectionProviders, first: true),
          for (final (i, provider) in providers.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == providers.length - 1,
              child: _row(context, provider.label(l10n), [
                RucTextButton(
                  label: l10n.actionLogin,
                  onPressed: () => _login(
                    provider,
                    systems.firstWhere((s) => s.provider.id == provider.id),
                  ),
                ),
                RucTextButton(
                  label: l10n.actionViewCookies,
                  onPressed: () => _providerCookies(provider),
                ),
              ]),
            ),
          RucSectionLabel(text: l10n.sectionSystems),
          for (final (i, system) in systems.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == systems.length - 1,
              child: _row(context, system.label(l10n), [
                if (system.bootstrap != null)
                  RucTextButton(
                    label: l10n.actionBootstrap,
                    onPressed: () => _bootstrap(system),
                  ),
                RucTextButton(
                  label: l10n.actionProbe,
                  onPressed: () => _probe(system),
                ),
                IconButton(
                  tooltip: l10n.actionViewCookies,
                  icon: Icon(Icons.cookie_outlined, size: 20, color: c.textSecondary),
                  onPressed: () => _systemCookies(system),
                ),
              ]),
            ),
          RucSectionLabel(text: l10n.tabCard),
          RucGroupedItem(
            first: true,
            last: true,
            child: InkWell(
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const ExchangeLogPage())),
              child: _row(context, l10n.exchangesTitle, [
                Padding(
                  padding: const EdgeInsets.only(right: Gap.s),
                  child: Icon(Icons.chevron_right_rounded, size: 22, color: c.textTertiary),
                ),
              ]),
            ),
          ),
          if (_log.isNotEmpty) ...[
            const SizedBox(height: Gap.xl),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: pageInset),
              padding: const EdgeInsets.all(Gap.l),
              decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Gap.xs,
                children: [
                  for (final entry in _log)
                    SelectableText(
                      '${entry.at}  ${entry.display}',
                      style: t.rowMeta.copyWith(fontFamily: 'monospace', color: c.textPrimary),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

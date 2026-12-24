import 'dart:typed_data';

import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../auth/topology.dart';
import '../net/http_client.dart';
import '../systems/local_data.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/smartcard/smartcard_repository.dart';
import 'dependencies.dart';
import 'local_wipe.dart';
import 'plugins.dart' show pluginKernelProvider;

/// 这个人名下的全部身份与现在登录的那一个，各带培养层次。存在本机，见
/// [PortalRepository.account]；仍 watch 登录代次，是为了第一次取的时候没登录、
/// 登录之后能接着取。
final accountProvider = FutureProvider<Account>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(portalRepositoryProvider).account();
}, name: 'account');

/// 当前身份的头像，图片的原始字节。
///
/// 给字节而不是文件：下拉重取时文件路径不变，按路径缓存的图片会一直显示旧的。
final avatarProvider = FutureProvider<Uint8List>((ref) async {
  final account = await ref.watch(accountProvider.future);
  final file =
      await ref.watch(portalRepositoryProvider).avatar(account.currentCode);
  return file.readAsBytes();
}, name: 'avatar');

/// 查微人大登录状态最多等多久。
const campusProbeLimit = Duration(seconds: 30);

/// 微人大现在登没登着。它是另一套账号，与统一身份认证各管各的。
///
/// 只认「会话失效」这一种答案为「没登录」；别的错照常抛出去显示，太久没有答案抛
/// [TimeoutException]。
final campusSignedInProvider = FutureProvider<bool>((ref) async {
  ref.watch(signInEpochProvider);
  try {
    await ref.watch(sessionManagerProvider).probe(campusSystem).timeout(campusProbeLimit);
    return true;
  } on SessionExpired {
    return false;
  }
}, name: 'campusSignedIn');

final identitySwitchProvider = Provider<IdentitySwitch>(
  (ref) => IdentitySwitch(
    store: ref.watch(sessionStoreProvider),
    sessions: ref.watch(sessionManagerProvider),
    portal: ref.watch(portalRepositoryProvider),
    smartcard: ref.watch(smartcardRepositoryProvider),
    wipe: (at) => wipeLocal(ref.container, ref.read(pluginKernelProvider), at),
  ),
  name: 'identitySwitch',
);

/// 切换身份与退出登录。
///
/// **身份是整个应用的**：切过去之后余额、课表、通知、成绩都换成那个学号的，与网页
/// 门户切换身份是同一个效果。所以切换不只是让 CAS 换人，还要把上一个身份留下的
/// 一切丢干净——各系统的会话 Cookie、本科教务存在本地的凭据、缓存的凭据头、校园
/// 卡的 `openid`、磁盘上的课表与校历。漏掉任何一样，新身份就会看到旧身份的数据，
/// 而且看起来只是「有点旧」。界面层的状态由调用方重启整个界面来丢。
class IdentitySwitch {
  IdentitySwitch({
    required this.store,
    required this.sessions,
    required this.portal,
    required this.smartcard,
    required this.wipe,
  });

  final SessionStore store;
  final SessionManager sessions;
  final PortalRepository portal;
  final SmartcardRepository smartcard;

  /// 清掉存在本机的，各样东西各自登记在 local_wipe.dart。
  final Future<void> Function(WipeAt at) wipe;

  /// 换成 [identity]。
  ///
  /// 次序照抄网页：先让门户把它设为主身份，再在 WebView 里走一遍 CAS 的校验地址，
  /// 由 CAS 换人。这一步必须在 WebView 里做：WebView 是登录态的正本，原生罐里的
  /// 只是搬过来的副本，只在原生侧换的话，下一次搬运就会被换回去。
  ///
  /// 最后向门户核对现在是谁。对不上就抛，不当作已经换好。
  Future<void> switchTo(Identity identity) async {
    await portal.setMainIdentity(identity);
    await _visit(PortalRepository.casSwitchUrl(identity));
    await _forgetOldIdentity();
    await store.harvest(casProvider.cookieOrigins);
    final now = await portal.currentCode();
    if (now != identity.code) {
      throw StateError('切换后门户里登录的是 $now，不是 ${identity.code}');
    }
    // 记下新的当前身份与它的培养层次。
    await portal.refreshAccount();
  }

  /// 退出：两侧的登录态、本地存储、磁盘缓存全清。
  Future<void> signOut() async {
    await sessions.clear();
    smartcard.forgetLanding();
    await wipe(WipeAt.signOut);
  }

  /// 清掉能从学校系统再取回来的本机数据，即「存储空间」页列的那几类
  /// （[LocalDataKind]）。登录状态与身份记录不动。
  Future<void> clearCaches() => wipe(WipeAt.cache);

  Future<void> _forgetOldIdentity() async {
    await store.forgetSites(
      origins: [
        for (final system in systems) ...system.cookiePaths,
      ],
      // CAS 与门户刚在 WebView 里换成新身份；微人大是另一套账号，不归这里管。
      keepHosts: {'cas.ruc.edu.cn', 'my.ruc.edu.cn', 'v.ruc.edu.cn'},
      storageOrigins: [Uri.parse('https://jw.ruc.edu.cn/')],
    );
    await sessions.forgetCredentials();
    smartcard.forgetLanding();
    await wipe(WipeAt.switchIdentity);
  }

  /// 在不可见的 WebView 里打开 [url]，等它落回门户。
  ///
  /// 落在 CAS 登录页说明统一身份认证本身没登录着，抛 [SessionExpired]，由界面
  /// 唤起登录。半分钟还没落地就抛超时，不无限等。
  Future<void> _visit(Uri url) async {
    final landed = Completer<void>();
    final headless = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url.toString())),
      onLoadStop: (controller, at) {
        if (at == null || landed.isCompleted) return;
        final where = Uri.parse(at.toString());
        if (where.host == 'my.ruc.edu.cn') {
          landed.complete();
        } else if (where.host == 'cas.ruc.edu.cn' && where.path == '/cas/login') {
          landed.completeError(SessionExpired(portalSystem, url, where));
        }
      },
    );
    await headless.run();
    try {
      await landed.future.timeout(const Duration(seconds: 30));
    } finally {
      await headless.dispose();
    }
  }
}

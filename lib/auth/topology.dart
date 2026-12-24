/// 学校的 IT 系统不是一个整体，而是一堆各自独立的小系统，中间由认证方连起来。
/// 因此这里分成两层：
///
///   认证方（IdentityProvider）—— 用户真正登录的对象。一次登录可覆盖多个系统。
///   子系统（RemoteSystem）—— 各自持有独立会话、独立过期、独立的失效特征。
///
/// 两条容易踩空的实测结论支撑这个划分：
///
/// 1. **失效判据必须挂在子系统上，不能挂在认证方上。** 同属 CAS 的门户与研究生
///    系统未登录时会停在 CAS 登录页，而本科教务未登录时既不重定向也不返回 401，
///    而是以 HTTP 200 返回一段带错误码的 JSON。判据放在认证方那一层会直接漏掉
///    第三种。
///
/// 2. **一个系统可以同时是多个认证方的客户端。** 本科教务的前端广告的是微人大
///    的 OAuth2 地址，而它自己的回调入口默认走 CAS 的 OAuth2。
library;

import 'package:dio/dio.dart';

import '../l10n/l10n.dart';
import '../net/webvpn.dart';
import 'credentials.dart';
import 'request_signing.dart';

// ---------------------------------------------------------------------------
// 失效特征
// ---------------------------------------------------------------------------

/// 未登录时重定向链的终点停在某个登录页面。CAS 与微人大的网页系统属于这一种。
///
/// 判据必须作用于**终点**而非中间跳转：持有有效凭据时访问任何子系统，链条同样
/// 会经过认证方的登录地址，但会立刻带着票据跳回业务系统。以「是否跳向登录页」
/// 作判据，会把正常的换票过程误判成会话失效。
bool Function(Uri, Response<dynamic>) terminatesAt(String host, String path) =>
    (terminal, _) => terminal.host == host && terminal.path == path;

/// 未登录时不重定向，而是以 HTTP 200 返回带错误码的 JSON。
///
/// 本科教务属于这一种：服务端只在响应体里给错误码
/// （`security.httpstatu.401.1006`），HTTP 状态码始终是 200。
bool Function(Uri, Response<dynamic>) jsonErrorCode(String prefix) =>
    (_, response) {
      final data = response.data;
      return data is Map && '${data['errorCode']}'.startsWith(prefix);
    };

/// 按 HTTP 状态码判定。
bool Function(Uri, Response<dynamic>) statusIs(int status) =>
    (_, response) => response.statusCode == status;


/// 重定向链停在了 CAS 的登录页。
///
/// 与 [terminatesAt] 同义，单独具名是因为它用在换令牌的握手上——那里拿到的响应
/// 类型与接口调用的不同，判据签名也就不同。
bool casLoginPage(Uri terminal, dynamic _) =>
    terminal.host == 'cas.ruc.edu.cn' && terminal.path == '/cas/login';

/// 重定向链停在了 CAS 的二次身份验证页。
///
/// 那一页与登录页同一个地址，区别只在表单：二次验证提交的事件是 `doubleSubmit`
/// （2026-11-29 校外实测的页面）。认它要看正文，单看地址会当成没登录。
bool casSecondFactor(Uri terminal, Response<dynamic> response) =>
    casLoginPage(terminal, null) &&
    '${response.data}'.contains('name="_eventId" value="doubleSubmit"');

/// 重定向链停在了微人大的登录页。用途同 [casLoginPage]。
bool tiupLoginPage(Uri terminal, dynamic _) =>
    terminal.host == 'v.ruc.edu.cn' && terminal.path == '/account/login';

// ---------------------------------------------------------------------------
// 认证方
// ---------------------------------------------------------------------------

enum ProviderId { cas, tiup }

class IdentityProvider {
  IdentityProvider({
    required this.id,
    required this.loginEntry,
    required this.cookieOrigins,
  });

  final ProviderId id;

  /// WebView 打开的登录入口。用户在此真人登录，本程序不接触密码。
  final Uri loginEntry;

  /// 登录完成后需要采集 Cookie 的来源，按路径从浅到深排列。
  ///
  /// 只需列出认证方自己的凭据所在之处。各子系统的会话 Cookie 不必采集——原生
  /// 客户端逐跳跟随重定向时，服务端下发的 Set-Cookie 会经拦截器直接落进 Cookie
  /// 罐。这是关闭 dio 内建重定向、自己逐跳跟随换来的好处。
  final List<Uri> cookieOrigins;
}

final casProvider = IdentityProvider(
  id: ProviderId.cas,
  loginEntry: Uri.parse('https://my.ruc.edu.cn/'),
  cookieOrigins: [
    // 两个路径都要查：Android 的 CookieManager 按路径匹配，而票据授予票据
    // CASTGC 挂在 /cas 下，只查根路径取不到它。取不到票据就无法给其他子系统
    // 换票，会退化成每个系统各登录一次。
    Uri.parse('https://cas.ruc.edu.cn/'),
    Uri.parse('https://cas.ruc.edu.cn/cas/'),
    Uri.parse('https://my.ruc.edu.cn/'),
  ],
);

final tiupProvider = IdentityProvider(
  id: ProviderId.tiup,
  loginEntry: Uri.parse('https://v.ruc.edu.cn/campus'),
  cookieOrigins: [Uri.parse('https://v.ruc.edu.cn/')],
);

final providers = [casProvider, tiupProvider];

// ---------------------------------------------------------------------------
// 子系统
// ---------------------------------------------------------------------------

enum SystemId {
  portal,
  graduate,
  graduateGrades,
  campus,
  undergraduate,
  bookingLibrary,
  bookingCampus,
  serviceHall,
  easybook,
  sportsVenue,
  smartcard,
  studentAffairs,
  graduateCourses,
  graduatePlan,
  graduateEvaluation,
  webvpn,
  finance,
  visitor,
  easyform,
  library,
  hospital,
}

class RemoteSystem {
  RemoteSystem({
    required this.id,
    required this.provider,
    required this.probe,
    required this.isUnauthenticated,
    required this.cookiePaths,
    this.credential = const CookieTransport(),
    this.bootstrap,
    this.needsBootstrap,
    this.seedCookies = const {},
    this.signer,
    this.loginEntry,
    this.closedNotice,
    this.headers = const {},
    this.probeBody,
  });

  final SystemId id;

  /// 学校系统用一次跳转说「现在不办理」时，取出跳转地址里给人看的原话；别的跳转
  /// 返回 null。
  ///
  /// 跟随重定向时每一跳都先问它，认出来就停下，抛 [SystemClosed]。不停的话，校园卡
  /// 的 `/noPayTime` 会接着跳回自己，二十跳之后被当成重定向循环报出来。
  final String? Function(Uri target)? closedNotice;
  final IdentityProvider provider;

  /// 登录时在 WebView 里打开的地址。不给就用认证方自己的登录入口。
  ///
  /// 本科教务要它：凭据在教务页面自己的本地存储里，只有在 WebView 里打开教务、让它
  /// 走完一遍 CAS 才会写进去；停在门户首页什么也拿不到。
  final Uri? loginEntry;

  /// 每个请求都要现算的签名。
  ///
  /// 与 [credential] 是两件事：凭据回答「我是谁」，签名回答「这个请求是本应用发
  /// 的」。easybook 两样都要，且**没登录也得签**——公开接口不带签名同样被拒。
  ///
  /// 传 null 表示这个系统不签名，绝大多数如此。
  final RequestSigner? signer;

  /// 判断本系统会话是否可用的接口。
  final Uri probe;

  /// 探针要用 POST 发时的 JSON 体；为 null 就是 GET。
  final Map<String, Object?>? probeBody;

  /// 每个请求都要带的固定请求头，登没登录都带。
  final Map<String, String> headers;

  /// 凭据随请求发出的方式。默认由 Cookie 罐自动携带。
  final CredentialTransport credential;

  /// 模块初始化地址。
  ///
  /// 金智的系统把「本次会话已授权哪些模块」记在服务端，以会话号为键，取不到也
  /// 带不走。因此登录之后首次访问某个模块，必须先请求一次该模块自己的页面，它的
  /// 接口才可用。这是**每个会话一次**的开销，不是每次请求都要。
  final Uri? bootstrap;

  /// 终点响应是否表示「会话有效，但本模块尚未初始化」。
  ///
  /// 与 [isUnauthenticated] 必须分开：前者只需重放一次 [bootstrap]，用户无感；
  /// 后者要求用户重新登录。研究生系统的 403 属于前者——401 才是未认证，403 是
  /// 已认证但被拒。混作一件事会把一次静默重试变成一次多余的登录提示。
  final bool Function(Uri terminal, Response<dynamic> response)? needsBootstrap;

  /// 首次访问前需要预置的 Cookie。
  ///
  /// 研究生系统按 `EMAP_LANG` 决定返回中文还是英文名称；浏览器里有这个 Cookie，
  /// 原生侧没有，取到的学院名就是英文。
  final Map<String, String> seedCookies;

  /// 终点响应是否表示未登录，需要用户重新登录。
  final bool Function(Uri terminal, Response<dynamic> response) isUnauthenticated;

  /// 查看会话 Cookie 时要检查的路径。
  ///
  /// Cookie 可能被限定在某个子路径下，只查根路径会看不见。研究生系统的会话
  /// Cookie 就可能挂在 /gsapp 下，本科教务的则可能在 /secService 或 /Njw2017 下。
  final List<Uri> cookiePaths;
}

final portalSystem = RemoteSystem(
  id: SystemId.portal,
  provider: casProvider,
  probe: Uri.parse(
      'https://my.ruc.edu.cn/sopplus/_web/portal/api/user/loginInfo.rst'),
  // 门户的大部分模块未登录时跳 CAS；资讯中心的 mediacenter 模块例外，直接回
  // HTTP 401 `{"code":"UNAUTHORIZED","message":"Invalid token"}`（2026-11-29 不带
  // Cookie 实测）。门户里没有别的接口会在已登录时回 401，两种都认作未登录。
  isUnauthenticated: (terminal, response) =>
      terminatesAt('cas.ruc.edu.cn', '/cas/login')(terminal, response) ||
      statusIs(401)(terminal, response),
  cookiePaths: [
    Uri.parse('https://my.ruc.edu.cn/'),
    Uri.parse('https://my.ruc.edu.cn/sopplus/'),
  ],
);

/// 研究生教育信息系统。
///
/// 2026-09-01 真机实测确认：登录后首次调用课表接口返回 403；先请求一次课表模块
/// 自己的页面，同一接口随即返回数据。**按模块授权**因此成立——服务端以会话号为
/// 键记录本次会话已初始化哪些模块，这份状态取不到也带不走，只能触发一次。
///
/// 引导地址必须是模块自身的页面，不能用系统首页门户：浏览器在调用模块接口前会
/// 先请求 `funauthapp/api/getAppConfig/wdkbapp-….do`，走首页门户恰好绕过这一步。
final graduateSystem = RemoteSystem(
  id: SystemId.graduate,
  provider: casProvider,
  probe: Uri.parse(
      'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/wdkcb/initXsxx.do'),
  bootstrap: Uri.parse(
      'https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/*default/index.do'),
  needsBootstrap: statusIs(403),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  seedCookies: const {'EMAP_LANG': 'zh'},
  cookiePaths: [
    Uri.parse('https://yjs2.ruc.edu.cn/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/'),
  ],
);

/// 研究生系统的「我的成绩」模块。
///
/// 与课表是同一个系统、同一份会话，单列出来只因为**按模块授权**：引导地址必须是
/// 成绩模块自己的页面，课表模块初始化过不代表成绩模块也初始化过。探针用
/// `hqxh.do`（取学号姓名），GET 即可，不带副作用。
final graduateGradesSystem = RemoteSystem(
  id: SystemId.graduateGrades,
  provider: casProvider,
  probe: Uri.parse(
      'https://yjs2.ruc.edu.cn/gsapp/sys/wdcjapp/modules/wdcj/hqxh.do'),
  bootstrap: Uri.parse(
      'https://yjs2.ruc.edu.cn/gsapp/sys/wdcjapp/*default/index.do'),
  needsBootstrap: statusIs(403),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  seedCookies: const {'EMAP_LANG': 'zh'},
  cookiePaths: [
    Uri.parse('https://yjs2.ruc.edu.cn/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdcjapp/'),
  ],
);

/// 研究生系统的「课表查询」模块（全校课程）。理由同 [graduateGradesSystem]：按模块
/// 授权，引导地址必须是这个模块自己的页面。探针取学期清单，GET 即可。
final graduateCoursesSystem = RemoteSystem(
  id: SystemId.graduateCourses,
  provider: casProvider,
  probe: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/kbcxapp/kbdy/loadXnxqList.do'),
  bootstrap: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/kbcxapp/*default/index.do'),
  needsBootstrap: statusIs(403),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  seedCookies: const {'EMAP_LANG': 'zh'},
  cookiePaths: [
    Uri.parse('https://yjs2.ruc.edu.cn/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/kbcxapp/'),
  ],
);

/// 研究生系统的「我的培养方案」模块。理由同 [graduateGradesSystem]：按模块授权，
/// 引导地址必须是这个模块自己的页面。探针取本人的方案代码，GET 即可。
final graduatePlanSystem = RemoteSystem(
  id: SystemId.graduatePlan,
  provider: casProvider,
  probe: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdpyfaapp/modules/pyfaxq/gjxhcxdyfadm.do'),
  bootstrap: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdpyfaapp/*default/index.do'),
  needsBootstrap: statusIs(403),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  seedCookies: const {'EMAP_LANG': 'zh'},
  cookiePaths: [
    Uri.parse('https://yjs2.ruc.edu.cn/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdpyfaapp/'),
  ],
);

/// 研究生系统的「网上评教」模块。理由同 [graduateGradesSystem]：按模块授权，引导地址
/// 必须是这个模块自己的页面。探针取待评课程，GET 即可。
final graduateEvaluationSystem = RemoteSystem(
  id: SystemId.graduateEvaluation,
  provider: casProvider,
  probe: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wspjapp/modules/wspj/xskcpjwjcx.do'),
  bootstrap: Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wspjapp/*default/index.do'),
  needsBootstrap: statusIs(403),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  seedCookies: const {'EMAP_LANG': 'zh'},
  cookiePaths: [
    Uri.parse('https://yjs2.ruc.edu.cn/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/'),
    Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wspjapp/'),
  ],
);

final campusSystem = RemoteSystem(
  id: SystemId.campus,
  provider: tiupProvider,
  probe: Uri.parse('https://v.ruc.edu.cn/campus/Index/todo'),
  // 注意不是 /Login。/Login 只是链条的第一跳，最终落在 /account/login。
  isUnauthenticated: terminatesAt('v.ruc.edu.cn', '/account/login'),
  cookiePaths: [
    Uri.parse('https://v.ruc.edu.cn/'),
    Uri.parse('https://v.ruc.edu.cn/campus/'),
  ],
);

/// 本科教务（强智科技 Njw2017）。
///
/// **凭据不是 Cookie。**实测：名为 `token` 的 Cookie 是空的，真正的凭据是一段
/// JWT，存在浏览器本地存储的 `qzdatasoft` 键下，以 `token` 请求头发送，且必须同
/// 时带上 `app: PCWEB`——只带凭据头会返回 `security.RequestHolder.app.isNull`，
/// 只带 Cookie 会返回 `security.httpstatu.401.1006`。
///
/// 也因此**不设引导地址**。曾尝试由原生重放它的 OAuth 回调入口来换票，链条走到
/// CAS 即失败：`oauth20_callbackUrl is missing from the session`——CAS 把回调地址
/// 存在自己的服务端会话里，原生重放对不上。而且即便走通也没有意义，凭据本来就
/// 不在 Cookie 里。唯一的路径是从 WebView 的本地存储把 JWT 取出来。
///
/// **认证方是 CAS，不是微人大。**它的登录链经过 `v.ruc.edu.cn/oauth2`，但 2026-11-28
/// 实测：浏览器里只登着 CAS、微人大没登，打开教务照样直接进去；切换 CAS 身份后清掉
/// 本地存储里的旧凭据，重进就是新身份。挂在微人大名下的话，「需要登录」会打开微人大
/// 的密码页，而那是另一套账号。
final undergraduateSystem = RemoteSystem(
  id: SystemId.undergraduate,
  provider: casProvider,
  loginEntry: Uri.parse('https://jw.ruc.edu.cn/'),
  probe: Uri.parse('https://jw.ruc.edu.cn/secService/assert.json'
      '?resourceCode=resourceCode'
      '&apiCode=framework.sign.controller.SignController.asserts'),
  credential: StorageTokenTransport(
    origin: Uri.parse('https://jw.ruc.edu.cn/'),
    storageKey: 'qzdatasoft',
    headerName: 'token',
    // `Accept` 不带的话，同一个接口回的是 XML（2026-11-28 实测）。`userrolecode`
    // 照抄网页。
    extraHeaders: {
      'app': 'PCWEB',
      'Accept': 'application/json, text/plain, */*',
      'userrolecode': 'student',
    },
  ),
  isUnauthenticated: jsonErrorCode('security.httpstatu.401'),
  cookiePaths: [
    Uri.parse('https://jw.ruc.edu.cn/'),
    Uri.parse('https://jw.ruc.edu.cn/secService/'),
    Uri.parse('https://jw.ruc.edu.cn/Njw2017/'),
  ],
);

/// 空间预约系统（`jsq-v`）的一份部署。
///
/// 同一套产品在校内跑了三份，各占一个域名，数据互不相通。**它们是同一产品的三个
/// 版本，不是一份部署的三个域名**——zwlib 与 jyc 的接口路径、字段名、鉴权方案完全
/// 一致，只有域名与回跳地址不同，所以这里参数化就够；yxkj 的接口基址是 `/jsq` 而
/// 非 `/spa`，照这个模子套只会得到 404，要接它得单独扒一次包。
///
/// 令牌是按站点发的，因此每一份必须各算一个系统：[SessionManager] 的凭据缓存以
/// [SystemId] 为键，两站共用一个标识就会拿 zwlib 的令牌去请求 jyc。
///
/// 握手地址在此写定，不向 `getFrontVueConfig` 取。那个公开接口确实会给出本站的
/// `casLoginUrl` 与 `mobileCasServiceUrl`，但取一次要多一个请求与一层解析，而这
/// 两个值不随会话变化——写死并注明实测出处更划算。变了会响亮地失败：握手停在一个
/// 非登录页的地址上，[SessionManager] 直接抛出。
///
/// 它们的失效判据是干净的 HTTP 401：`{"code":401,"message":"认证失败,token为空"}`。
/// 在校内这批系统里少见——不必像门户那样提防「装作正常的空结果」。
RemoteSystem _spaceBookingSystem({
  required SystemId id,
  required String host,
  required String servicePath,
}) =>
    RemoteSystem(
      id: id,
      provider: casProvider,
      probe: Uri.parse('https://$host/spa/static/api/book/getVenueList'),
      credential: HandshakeTokenTransport(
        entry: Uri.parse('https://$host/rem/static/sso/login'
            '?redirectUrl=https://$host$servicePath'),
        exchange:
            Uri.parse('https://$host/spa/static/public/api/remoteCasLogin'),
        ticketParam: 'token',
        headerName: 'Authorization',
        stalledAtLogin: casLoginPage,
      ),
      isUnauthenticated: statusIs(401),
      cookiePaths: [
        Uri.parse('https://$host/'),
        Uri.parse('https://$host/spa/'),
      ],
    );

/// 图书馆与藏书馆的空间。
final libraryBookingSystem = _spaceBookingSystem(
  id: SystemId.bookingLibrary,
  host: 'zwlib.ruc.edu.cn',
  servicePath: '/spa-v',
);

/// 教学楼、食堂、学生社区等处的空间，含苏州与通州校区。
final campusBookingSystem = _spaceBookingSystem(
  id: SystemId.bookingCampus,
  host: 'jyc.ruc.edu.cn',
  servicePath: '/space',
);

/// 网上办事大厅。办事流程与另一套空间预约（面试间、学生社区成长空间）都在这里。
///
/// 凭据是 Cookie，会话由接口自己的重定向链建立：请求任一接口时若没有 `PHPSESSID`，
/// 它 302 去 `/site/login/cas-login`，再去 CAS，带着票据回来的那一跳下发
/// `PHPSESSID`——它的值就是 CAS 的服务票据（`ST-…-casruceducn`）。逐跳跟随即可，
/// 与门户是同一套路，不需要引导地址。
///
/// **未登录时它有两副面孔，取决于请求头。**带 `X-Requested-With: XMLHttpRequest`
/// 时不跳转，回 HTTP 200 加 `{"e":"10042","m":"该操作需要登录，请登录后重试"}`；
/// 不带就是上面那条重定向链。本客户端不发那个头，走的是链条这一条，所以失效判据
/// 是「停在 CAS 登录页」。日后若为某个接口加上那个头，判据要跟着改，否则会把一句
/// 「请先登录」当成正常返回解析。
final serviceHallSystem = RemoteSystem(
  id: SystemId.serviceHall,
  provider: casProvider,
  // 用最轻的一个：它只回几个计数，不带任何个人信息。
  probe: Uri.parse('https://service.ruc.edu.cn/site/my-task/count'),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  cookiePaths: [
    Uri.parse('https://service.ruc.edu.cn/'),
    Uri.parse('https://service.ruc.edu.cn/site/'),
  ],
);

/// 创高智联「智慧场馆」（chingo）在校内的一份部署。
///
/// **同一套产品跑了两份，签名常量一模一样，认证方却不同**——两份包里那个配置模块
/// 的 `s`／`a` 数组逐字相同，而 easybook 走微人大 OAuth2、cgyy 走 CAS OAuth2。
/// 能共用的只有签名与握手的形状，认证方必须逐份指定。
///
/// 接口基址是 `/venue-server`，少了这一段是 404。
///
/// **每个请求都要签名，未登录时也要**：不带签名统一回 HTTP 200 加
/// `{"code":400,"message":"请求参数错误"}`。见 [ChingoSigner]。
///
/// cgyy 前面还有一道 WAF：**不带 `User-Agent` 直接 HTTP 403**。本客户端的 UA 取自
/// WebView，天然满足；拿 curl 摸接口时忘了加会以为是接口坏了。
RemoteSystem _chingoVenueSystem({
  required SystemId id,
  required String host,
  required IdentityProvider provider,
  required bool Function(Uri terminal, dynamic response) stalledAtLogin,
}) {
  // 结尾不带斜杠：签名要的 `path` 是把这一段从地址里去掉之后剩下的部分。
  final base = Uri.parse('https://$host/venue-server');

  // 两个常量藏在前端包 `chingo.<hash>.js` 里，拆成 base64 片段（`s` 直接拼接解码，
  // `a` 拼接后整体反转再解码）。它们是应用级常量，人人拿到的都是同一份，与账号无关。
  final signer = ChingoSigner(
    base: base,
    salt: 'c640ca392cd45fb3a55b00a63a86c618',
    appKey: '8fceb735082b5a529312040b58ea780b',
  );

  // **不要写成 `base.resolve('api/right')`。**基址结尾没有斜杠，`resolve` 会把
  // `venue-server` 当成一个文件名替换掉，得到 `/api/right`——那个地址是 404，也就是
  // 整个接口前缀被悄悄丢了。2026-09-01 我这么写过一次，模拟器上的握手停在
  // `easybook.ruc.edu.cn/loginto` 才发现。
  Uri url(String path) => Uri.parse('$base$path');

  return RemoteSystem(
    id: id,
    provider: provider,
    // 学生角色对权限树无权，它回 `{"code":401,"message":"Unauthorized"}`；而没有
    // 会话时同一个地址回的是 408。**正是这个差别让它成为一个好探针**：两种回答把
    // 「没登录」与「登录了但不让看」分得干干净净，响应只有 42 字节，且不含任何个人
    // 信息。拿一个能读到数据的接口当探针反而要担心响应里带姓名学号。
    probe: url('/api/right'),
    credential: OAuthTicketTransport(
      entry: url('/loginto'),
      exchange: url('/api/login'),
      ticketParam: 'oauth_token',
      ticketHeader: 'oauth-token',
      headerName: 'cgAuthorization',
      stalledAtLogin: stalledAtLogin,
    ),
    signer: (target, body) =>
        body == null ? signer.get(target) : signer.post(target, body),
    isUnauthenticated: _chingoNeedsLogin,
    cookiePaths: [
      Uri.parse('https://$host/'),
      Uri.parse('https://$host/venue-server/'),
    ],
  );
}

/// easybook：全校预约的导航页。
///
/// 它自己的场地目录里只有一条「测试场馆」，首页那些卡片是指向别处的外链——「体育
/// 场馆」那一条就指向 [sportsVenueSystem]。留着这份部署是因为接口层已经通了，学校
/// 哪天把场馆填进去就能直接用。
final easybookSystem = _chingoVenueSystem(
  id: SystemId.easybook,
  host: 'easybook.ruc.edu.cn',
  provider: tiupProvider,
  stalledAtLogin: tiupLoginPage,
);

/// 体育场馆预约。世纪馆、游泳馆、拳道馆等九处场馆共 41 个场地，跨中关村与通州。
///
/// **钱不走预约这条路。**41 个场地全部 `isTimePay = 0`、`isFee` 为空，下单流程里
/// 没有付款这一步。要花钱的只有两种，都在流程之外：六处场地要先买会员卡（健身房、
/// 普拉提大器械、精品瑜伽课、更衣室、泳池、拳道馆健身房），二十六处标着线下购票、
/// 在现场售票处付。**买卡不要做进原生**——那是真的付款，带支付密码与卡号。
final sportsVenueSystem = _chingoVenueSystem(
  id: SystemId.sportsVenue,
  host: 'cgyy.ruc.edu.cn',
  provider: casProvider,
  stalledAtLogin: casLoginPage,
);

/// 智慧场馆说「请先登录」。
///
/// **HTTP 状态码永远是 200**，只能看响应体里的 `code`。取值照抄前端的分支
/// （`HTTP_STATUS` 常量与 `Y` 里的判断）：408 会话过期、406 同样跳登录、401 只有
/// 在 `data.toLogin === 1` 时才算未登录，否则是「已登录但无权」。
///
/// **400 不在此列，这是要紧的一条。**400 是「请求参数错误」，也就是签名算错了。
/// 把它当成会话失效，用户会被反复请去登录，而真正的毛病在签名那一层，一次也照不到。
bool _chingoNeedsLogin(Uri _, Response<dynamic> response) {
  final body = response.data;
  if (body is! Map) return false;

  final code = '${body['code']}';
  if (code == '408' || code == '406') return true;

  final data = body['data'];
  return code == '401' && data is Map && data['toLogin'] == 1;
}

/// 虚拟校园卡的入口，从学校微信小程序里取下来的。它就是一个普通网页，不限小程序
/// 环境。
///
/// 链条：`m.ruc.edu.cn` 的 OAuth 入口 → CAS（已登录则静默放票）→ 回 `m.ruc.edu.cn`
/// → 带一次性 `code` 到 `smartcard.ruc.edu.cn/openV8HomePage`，那里签发
/// `JSESSIONID`，再 302 到首页，身份写在地址片段里，见 [SmartcardLanding]。
final smartcardEntry = Uri.parse('https://m.ruc.edu.cn/uc/api/oauth/index'
    '?redirect=https://smartcard.ruc.edu.cn/openV8HomePage'
    '&appid=200250106093804417&state=miniapp');

/// 虚拟校园卡：余额、付款码、流水、账单、用水码、宿舍电量。
///
/// **凭据就是 `JSESSIONID` Cookie。**2026-11-28 实测：网页每个请求都带
/// `iswechatapp`、`orgid`、`session-type` 三个头，去掉照样返回数据；不带 Cookie
/// 则是干净的 HTTP 403、空响应体。`openid` 另说，见 [SmartcardLanding]。
///
/// 会话只能靠走一遍入口链来建立，接口自己不跳转。所以探针就用入口本身：走得通
/// 说明 CAS 登录态还在，顺手把会话也建好了。
///
/// **「系统不支持当前域名的访问！」**是另一种失败，原生侧碰不上，但要知道：最后
/// 一跳若带着 `cas.ruc.edu.cn` 的 Origin／Referer（浏览器里在 CAS 登录页提交表单
/// 后直接跳过去就是这样），`openV8HomePage` 回 HTTP 200 加这句话。本客户端逐跳
/// 跟随，最后一跳的来源是 `m.ruc.edu.cn`，实测放行。
final smartcardSystem = RemoteSystem(
  id: SystemId.smartcard,
  provider: casProvider,
  probe: smartcardEntry,
  isUnauthenticated: (terminal, response) =>
      casLoginPage(terminal, response) ||
      response.statusCode == 401 ||
      response.statusCode == 403,
  // 零点前后的夜间时段，接口回 302 到 `/noPayTime?openid=…&message=不在缴费期间，请稍后重试`，
  // 那一页再跳回自己（2026-12-03 00:01 真机撞上，电费页报「重定向超过 20 跳」）。过了
  // 时段不重新登录即恢复（00:22 实测）。同一时段网页与官方小程序弹「登录已过期」，
  // 那是它们前端对各种拒绝的统一说法，与登录无关。
  closedNotice: (target) =>
      target.host == 'smartcard.ruc.edu.cn' && target.path == '/noPayTime'
          ? (target.queryParameters['message'] ?? '').trim()
          : null,
  cookiePaths: [
    Uri.parse('https://smartcard.ruc.edu.cn/'),
    Uri.parse('https://m.ruc.edu.cn/'),
  ],
);

/// 学务中心（xwzx，页面标题「微人大」）：第二课堂的活动、报名与积分。
///
/// **认证方是 CAS 的 OAuth2，不是带 `service=` 的票据。**链条是
/// `/sso/login` → 自家 `oauth2/authorize`（client_id `accounts.tiup.cn`）→
/// `/account/login` → `/auth/login` → `cas/oauth2.0/authorize` →（已登录则静默
/// 放行）→ 回调 → `/sso/callback` → `/` → `/me` → `http://…/campus`。最后那一跳
/// 是明文 http，跟随时换回 https，见 `RucHttp`。
///
/// **未登录时它也有两副面孔。**带 `X-Requested-With: XMLHttpRequest` 回 HTTP 401
/// 加一段 JSON；不带就走上面那条重定向链，停在 CAS 登录页。本客户端不发那个头，
/// 判据与办事大厅相同。2026-11-29 实测：不带 Cookie 罐地跟随会在 CAS 与它之间
/// 来回跳，带上 Cookie 罐则停在 CAS 登录页——会话 Cookie 必须一路存住。
final studentAffairsSystem = RemoteSystem(
  id: SystemId.studentAffairs,
  provider: casProvider,
  // 只回几个待办计数，不带个人信息。
  probe: Uri.parse('https://xwzx.ruc.edu.cn/campus/Index/todo'),
  // **登录链走完落在首页，不回到原来请求的接口。**链条的末段是
  // `/sso/callback` → `/` → `/me` → `/campus`，原地址丢了，拿回来的是首页 HTML。
  // 此时会话已经建好，借引导的机制把原请求再发一次即可。本客户端从不请求首页
  // 本身，所以落在 `/campus` 只能是这种情况。
  bootstrap: Uri.parse('https://xwzx.ruc.edu.cn/campus'),
  needsBootstrap: (terminal, _) => terminal.host == 'xwzx.ruc.edu.cn' && terminal.path == '/campus',
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  cookiePaths: [
    Uri.parse('https://xwzx.ruc.edu.cn/'),
    Uri.parse('https://xwzx.ruc.edu.cn/campus/'),
  ],
);

/// 学校的 WebVPN 网关。
///
/// 它不是一个有数据可取的系统，而是挡在一批系统前面的一道门，只在校外出现（见
/// [WebVpn]）。单列成一个系统，是为了让「网关登录不上」有自己的归属：CAS 会话
/// 没了时抛的 [SessionExpired] 指向它，界面据此唤起 CAS 登录，再用它的探针确认
/// 网关进得去——拿被拦的那个系统去验，在校内验过了也说明不了网关。
final webvpnSystem = RemoteSystem(
  id: SystemId.webvpn,
  provider: casProvider,
  // 登录就在网关自己的入口上做：CAS 要求二次验证时，验证页正是从这里出现的；验完
  // 网关领到它的那份 Cookie，落在门户。
  loginEntry: WebVpn.signIn,
  probe: WebVpn.signIn,
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  cookiePaths: [Uri.parse('https://${WebVpn.host}/')],
);

/// 财务网上综合平台的入口：统一身份认证的登录地址，回跳到门户的 CAS 回调。
///
/// 不从门户自己的 `casRdLogin` 进：没有门户会话时，那个地址回的是 HTTP 200 加一段
/// `window.location.href` 脚本，不是 302，逐跳跟随到它就停了（2026-11-29 实测）。
/// 直接走脚本要去的那个地址，CAS 有会话时 302 回 `casRdLogin?ticket=…`，门户验票
/// 后 302 到首页 `newindex.action`。
final financeEntry = Uri.parse('https://cas.ruc.edu.cn/cas/login'
    '?service=http%3A%2F%2F10.21.2.36%2FFINPortal%2FcasRdLogin');

/// 财务网上综合平台，以及从它进入的「网上查询系统」。
///
/// 两台机器、两份会话：门户在 10.21.2.36，查询系统在 10.21.2.35。查询系统不认
/// CAS，只认门户菜单里那条带签名的链接（`saveUserInfo.action?userid=…&cypt=…&stamp=…`），
/// 302 进去之后签发自己的会话。签名由门户现算，链接里带着时间，不能存下来重用，见
/// `FinanceRepository`。
///
/// 都是内网地址、只跑 HTTP，WebVPN 不覆盖，校外连不上。
///
/// **门户未登录时不跳 CAS**，而是回它自带的账号密码登录页（HTTP 200，表单提交到
/// `checkUser.action`）。查询系统会话过期时同样是 HTTP 200，正文一段
/// `alert('会话已过期，请重新登录！')`；那一种不算未登录——重新领一条门户链接就好，
/// 不必惊动用户，由仓库自己处理。
final financeSystem = RemoteSystem(
  id: SystemId.finance,
  provider: casProvider,
  probe: financeEntry,
  isUnauthenticated: (terminal, response) =>
      casLoginPage(terminal, response) ||
      (terminal.host == '10.21.2.36' &&
          '${response.data}'.contains('checkUser.action')),
  cookiePaths: [
    Uri.parse('http://10.21.2.36/FINPortal/'),
    Uri.parse('http://10.21.2.35/wcsys6.0/'),
  ],
);

/// 人大通（访客预约）。海康的访客组件，前面套着它自己的门户与 CAS 客户端，最后
/// 由学校的 CAS 认证（不是微人大）。
///
/// **不带 `X-Requested-With`。**网页带着它，未登录时服务端回 HTTP 200 加
/// `{"errorCode":"pleaseRefreshByHeader"}`、让前端自己整页跳转；不带它则是一路 302
/// 到 CAS，罐里有票据授予票据时原生逐跳跟随就换回了会话。两种都认作未登录：前者
/// 万一出现也不该当成数据。
final visitorSystem = RemoteSystem(
  id: SystemId.visitor,
  provider: casProvider,
  // 校区清单：不含个人信息，未登录时同样回 302。
  probe: Uri.parse('https://guest.ruc.edu.cn/visitor/ui/v1/parkService/list'),
  isUnauthenticated: (terminal, response) =>
      casLoginPage(terminal, response) ||
      (response.data is Map && (response.data as Map)['errorCode'] == 'pleaseRefreshByHeader'),
  // 头一次换票之后，跳转链停在人大通门户的首页（一张网页），不回到原来要的接口；
  // 会话这时已经建好，再请求一次就是数据（2026-11-30 模拟器上实测）。
  needsBootstrap: (terminal, response) =>
      terminal.host == 'guest.ruc.edu.cn' &&
      response.data is String &&
      (response.data as String).trimLeft().startsWith('<'),
  bootstrap: Uri.parse('https://guest.ruc.edu.cn/visitor/ui/v1/parkService/list'),
  cookiePaths: [
    Uri.parse('https://guest.ruc.edu.cn/'),
    Uri.parse('https://guest.ruc.edu.cn/visitor/'),
    Uri.parse('https://guest.ruc.edu.cn/iportal/'),
  ],
);

/// 表单中心（easyform3）：报修等学校表单的填写、提交与「我申请的」。
///
/// 与门户同在 my.ruc.edu.cn，会话也是同一个 Cookie（`_sop_session_`，挂在根路径）。
/// 单列一个系统，是因为它的探针与失效判据要落在它自己的接口上：未登录时接口 302
/// 到 CAS，`service` 是 `my.ruc.edu.cn/commoncallback/<原路径>`，带着票据回来那一跳
/// 再 301 回原路径（2026-11-30 浏览器里实测，原路径不带查询串）。
final easyformSystem = RemoteSystem(
  id: SystemId.easyform,
  provider: casProvider,
  // 本人的学工号、姓名与联系方式，不带查询串，表单页预填本来就要取它。
  probe: Uri.parse('https://my.ruc.edu.cn/easyform3/api/user/userInfo'),
  isUnauthenticated: terminatesAt('cas.ruc.edu.cn', '/cas/login'),
  cookiePaths: [
    Uri.parse('https://my.ruc.edu.cn/'),
    Uri.parse('https://my.ruc.edu.cn/easyform3/'),
  ],
);

/// 图书馆的书目系统（图星 libsp）：检索、馆藏、借阅记录与续借。
///
/// 每个请求都要带 [RemoteSystem.headers] 里的 `groupCode` 和 `Referer`，少一个就回
/// `{"errCode":9999,"message":"系统访问中断，请稍后再试！"}`（2026-12-24 实测）。检索与馆藏
/// 不用登录，校外也能直连；借阅要登录，令牌见 [LandingTokenTransport]，有效期 24 小时。
///
/// **未登录没有像样的说法。**2026-12-24 不带令牌、带过期令牌实测：在借回的就是上面那句
/// 9999，历史则是 HTTP 200 加一份空列表。所以探针用在借，历史取到空的要另行核对，见
/// `LibraryRepository.history`。网页前端另外把 HTTP 401 当作登录过期，照样认。
final librarySystem = RemoteSystem(
  id: SystemId.library,
  provider: casProvider,
  probe: Uri.parse('https://opac.ruc.edu.cn/find/loanInfo/loanList'),
  probeBody: libraryLoanQuery(page: 1, rows: 1),
  headers: const {'groupCode': '800364', 'Accept': 'application/json, text/plain, */*'},
  credential: LandingTokenTransport(
    entry: Uri.parse('https://opac.ruc.edu.cn/sso-cas/cas/ruc/init'
        '?refer=https://opac.ruc.edu.cn/find/sso/login/ruc/0'),
    headerName: 'jwtOpacAuth',
  ),
  isUnauthenticated: (terminal, response) =>
      response.statusCode == 401 ||
      (terminal.path.startsWith('/find/loanInfo/') &&
          response.data is Map &&
          '${(response.data as Map)['errCode']}' == '9999'),
  cookiePaths: [Uri.parse('https://opac.ruc.edu.cn/')],
);

/// 在借与历史的查询，照抄网页的参数。
Map<String, Object?> libraryLoanQuery({required int page, required int rows}) => {
      'page': page,
      'rows': rows,
      'searchType': 1,
      'searchContent': '',
      'sortType': 0,
      'startDate': null,
      'endDate': null,
    };

/// 校医院的「医疗服务」：挂号、门诊与收费记录、体检报告。
///
/// 一套微信公众号式的 PHP 网页，公网可达。没带身份的请求 302 到门户的 OAuth 入口
/// （`m.ruc.edu.cn/uc/api/oauth/index`，与 [smartcardEntry] 同一条），再到 CAS，回来时带一次性
/// `code`，落地页的每个链接里都带着 `openid`；之后各页只认参数里的 `openid`，见
/// `HospitalRepository`。探针就是带身份的那一页（个人中心）。
final hospitalSystem = RemoteSystem(
  id: SystemId.hospital,
  provider: casProvider,
  probe: Uri.parse('https://xyywx.ruc.edu.cn/site/index7.php'),
  isUnauthenticated: casLoginPage,
  cookiePaths: [
    Uri.parse('https://xyywx.ruc.edu.cn/'),
    Uri.parse('https://m.ruc.edu.cn/'),
  ],
);

final systems = [
  portalSystem,
  graduateSystem,
  graduateGradesSystem,
  campusSystem,
  undergraduateSystem,
  libraryBookingSystem,
  campusBookingSystem,
  serviceHallSystem,
  easybookSystem,
  sportsVenueSystem,
  smartcardSystem,
  studentAffairsSystem,
  graduateCoursesSystem,
  graduatePlanSystem,
  graduateEvaluationSystem,
  webvpnSystem,
  financeSystem,
  visitorSystem,
  easyformSystem,
  librarySystem,
  hospitalSystem,
];

// ---------------------------------------------------------------------------
// 显示名不放在模型里。模型只持标识，文案一律来自本地化资源。
// ---------------------------------------------------------------------------

extension ProviderLabel on IdentityProvider {
  String label(L10n l10n) => switch (id) {
        ProviderId.cas => l10n.providerCas,
        ProviderId.tiup => l10n.providerTiup,
      };
}

extension SystemLabel on RemoteSystem {
  String label(L10n l10n) => switch (id) {
        SystemId.portal => l10n.systemPortal,
        SystemId.graduate => l10n.systemGraduate,
        SystemId.graduateGrades => l10n.systemGraduateGrades,
        SystemId.campus => l10n.systemCampus,
        SystemId.undergraduate => l10n.systemUndergraduate,
        SystemId.bookingLibrary => l10n.systemBookingLibrary,
        SystemId.bookingCampus => l10n.systemBookingCampus,
        SystemId.serviceHall => l10n.systemServiceHall,
        SystemId.easybook => l10n.systemEasybook,
        SystemId.sportsVenue => l10n.systemSportsVenue,
        SystemId.smartcard => l10n.systemSmartcard,
        SystemId.studentAffairs => l10n.systemStudentAffairs,
        SystemId.graduateCourses => l10n.systemGraduateCourses,
        SystemId.graduatePlan => l10n.systemGraduatePlan,
        SystemId.graduateEvaluation => l10n.systemGraduateEvaluation,
        SystemId.webvpn => l10n.systemWebvpn,
        SystemId.finance => l10n.systemFinance,
        SystemId.visitor => l10n.systemVisitor,
        SystemId.easyform => l10n.systemEasyform,
        SystemId.library => l10n.systemLibrary,
        SystemId.hospital => l10n.systemHospital,
      };
}

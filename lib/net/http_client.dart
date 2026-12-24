import 'dart:async';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../auth/topology.dart';
import 'credential_scope.dart';
import 'request_log.dart';
import 'webvpn.dart';

export 'credential_scope.dart' show OffCampusBlocked;

/// 系统明确不让当前身份用，并且说了原因（或者把人送到了它的错误页）。
///
/// 与 [SessionExpired] 不同：重新登录没用，账号本身在那个系统里被拒。也不是程序
/// 出错：服务端好好地回了话。界面照原话显示，不包成「加载失败」。换了身份（比如
/// 切到校友）之后最常见——研究生在用的系统，校友账号多半被禁用或者没开户。
class AccessDenied implements Exception {
  AccessDenied(this.system, this.reason);

  final RemoteSystem system;

  /// 服务端的原话；没给原话时是对发生了什么的如实描述。
  final String reason;

  @override
  String toString() => 'AccessDenied(${system.id.name}: $reason)';
}

/// 学校系统用一次跳转说「现在不办理」，比如校园卡在缴费时段之外。
///
/// 不是程序出错，也不是没登录：重新登录没用，过一会儿再来就好。界面照 [message]
/// 原话显示。见 [RemoteSystem.closedNotice]。
class SystemClosed implements Exception {
  SystemClosed(this.message, this.at);

  /// 学校给的原话；跳转里没带原话时为空字符串。
  final String message;

  /// 跳去的地址。查询串里可能有 `openid`，[toString] 只给站点与路径。
  final Uri at;

  @override
  String toString() => 'SystemClosed($message) ${at.origin}${at.path}';
}

/// 某个认证方的凭据已失效，需要用户重新登录。
///
/// 不在拦截器里自动重试：自动重试意味着要围绕一个需要用户操作的 WebView 给并发
/// 请求排队。由调用方决定何时唤起登录界面、何时重试，错误只有这一层拥有者。
class SessionExpired implements Exception {
  SessionExpired(this.system, this.url, this.terminal, [this.response]);

  final RemoteSystem system;
  final Uri url;

  /// 重定向链实际停下的地址。判断问题出在哪一环全靠它。
  final Uri terminal;

  /// 判定为失效的那个响应。
  ///
  /// 必须带上：同样是「未认证」，本科教务用 `security.httpstatu.401.1006` 表示
  /// 没有凭据、用 `security.RequestHolder.app.isNull` 表示少了必需的请求头，两者
  /// 的下一步完全不同。只报「凭据已失效」会把这个区别丢掉。取不到凭据、根本没
  /// 发出请求时为 null。
  final Response<dynamic>? response;

  IdentityProvider get provider => system.provider;

  /// 面向开发者的诊断信息，不是给用户看的文案。
  @override
  String toString() =>
      'SessionExpired(${system.id.name} via ${provider.id.name}, $url → $terminal)';
}

/// 凭据还在，但统一身份认证要求先完成二次身份验证。
///
/// 是 [SessionExpired] 的一种：下一步同样是让用户在认证方的页面里操作一次，登录
/// 流程原样适用；只是界面不能说成「登录已失效」——CAS 认得这个人（页面上写着
/// 「您好，<姓名>」），要的是微信或短信验证。2026-11-29 用户在校外用移动数据探测
/// WebVPN 时撞上：CAS 对网关的换票请求回的是这张页面，此前被报成数智人大凭据失效。
class SecondFactorRequired extends SessionExpired {
  SecondFactorRequired(super.system, super.url, super.terminal, [super.response]);

  @override
  String toString() =>
      'SecondFactorRequired(${system.id.name} via ${provider.id.name}, $url → $terminal)';
}

/// 按落地页决定抛哪一种：停在 CAS 的二次身份验证页时是 [SecondFactorRequired]，
/// 其余照旧是 [SessionExpired]。
SessionExpired sessionExpiredAt(
  RemoteSystem system,
  Uri url,
  Uri terminal,
  Response<dynamic> response,
) =>
    casSecondFactor(terminal, response)
        ? SecondFactorRequired(system, url, terminal, response)
        : SessionExpired(system, url, terminal, response);

/// 这个错误是不是「就是没网」。
///
/// 只认连接这一层的两种：域名解析不了、连不上。**别的一律不算**——响应体变了、
/// 服务端报错、会话失效，那些看不到原文就查不出来，不该被归进「网络不好」里收走。
bool isOffline(Object error) =>
    error is DioException &&
    (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout);

/// 连接在半路断了：连上了，请求发出去了，响应还没读完，连接就没了。
///
/// 安卓上的原话是 `HttpException: Software caused connection abort`（ECONNABORTED），
/// 2026-12-01 内测同学在课程查询里撞上。常见的起因是手机这一侧：切网络（Wi-Fi 与
/// 移动数据互换）、应用退到后台时系统收走了连接、或者复用了一条服务端已经关掉的
/// 空闲连接。它和 [isOffline] 不同：网多半是通的，立刻再发一次通常就好。
///
/// 只认这几种原话，认不出的不算。**是否重发由调用方决定**：只有不改动任何东西的
/// 查询才能放心重发，提交一类的请求重发可能会做两遍。
bool isConnectionDropped(Object error) {
  if (error is! DioException) return false;
  if (error.type != DioExceptionType.unknown &&
      error.type != DioExceptionType.connectionError) {
    return false;
  }
  final cause = error.error;
  if (cause is! HttpException && cause is! SocketException) return false;
  final code = cause is SocketException ? cause.osError?.errorCode : null;
  final text = '$cause'.toLowerCase();
  return text.contains('connection abort') ||
      text.contains('connection reset') ||
      text.contains('connection closed before full header') ||
      text.contains('connection closed while receiving data') ||
      text.contains('broken pipe') ||
      // ECONNABORTED、ECONNRESET、EPIPE：Linux/安卓与 macOS/iOS 各一套编号。
      const {103, 53, 104, 54, 32}.contains(code);
}

/// 连不上的具体原因，一个短语：域名解析失败、连接超时、对方拒绝连接……认不出的给
/// 底层的原话。只对 [isOffline] 认的错误有意义。
String connectFailure(Object error) {
  if (error is! DioException) return '$error';
  if (error.type == DioExceptionType.connectionTimeout) return '连接超时';
  final cause = error.error;
  final text = [error.message, if (cause is SocketException) ...[cause.message, cause.osError?.message], '$cause']
      .whereType<String>()
      .join(' ')
      .toLowerCase();
  final code = cause is SocketException ? cause.osError?.errorCode : null;
  if (text.contains('failed host lookup') || text.contains('no address associated')) return '域名解析失败';
  if (text.contains('timed out')) return '连接超时';
  if (text.contains('connection refused') || code == 111 || code == 61) return '对方拒绝连接';
  if (text.contains('network is unreachable') || code == 101 || code == 51) return '网络不可达';
  if (text.contains('connection reset') || code == 104 || code == 54) return '连接被重置';
  if (text.contains('closed before full header')) return '连接被提前关闭';
  if (text.contains('connection abort') || code == 103 || code == 53) return '连接中断';
  return (cause is SocketException ? cause.message : error.message) ?? '$cause';
}

/// 从 [page] 去 [target] 时该带的来源页，照浏览器的默认规则：同一个网站给完整地址，去别的
/// 网站只给网站名，从 https 去 http 不给。
String? refererFor(Uri? page, Uri target) {
  if (page == null || !page.isScheme('http') && !page.isScheme('https')) return null;
  if (page.isScheme('https') && !target.isScheme('https')) return null;
  return page.origin == target.origin ? '${page.removeFragment()}' : '${page.origin}/';
}

class RucHttp {
  RucHttp({
    required this.jar,
    required String userAgent,
    HttpClientAdapter? adapter,
  }) : _dio = Dio(
          BaseOptions(
            // 见 _follow 中关于逐跳跟随的说明。
            followRedirects: false,
            // 3xx 与 4xx 都是需要读取的信息而非异常；5xx 才是真的出错。
            validateStatus: (status) => status != null && status < 500,
            headers: {
              'User-Agent': userAgent,
              'Accept-Language': 'zh-CN,zh;q=0.9',
            },
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
          ),
        ) {
    _dio.interceptors
      ..add(RequestLogInterceptor(requestLog))
      ..add(CookieManager(ScopedCookieJar(jar, _gated)));
    if (adapter != null) _dio.httpClientAdapter = adapter;
  }

  /// 与浏览器一致（Chrome 也是 20）。学务中心冷启动时的登录链要走十二三跳：
  /// 自家 SSO、自家 OAuth、CAS 的 OAuth、回调、再回首页。
  static const _maxHops = 20;

  final CookieJar jar;
  final Dio _dio;

  /// 被 WebVPN 拦下过的主机：只有它们的请求带网关的凭证，见 [ScopedCookieJar]。
  final _gated = <String>{};

  /// 关闭底层连接池（后台 Isolate 退出时调用）。
  void close({bool force = false}) => _dio.close(force: force);

  /// 请求一个受保护的接口。
  ///
  /// 两类失败被明确区分：**凭据失效**抛出 [SessionExpired]，需要用户重新登录；
  /// **模块未初始化**则重放一次引导地址后自行重试，用户无感。若引导之后仍未初始
  /// 化，说明引导地址已不适用，直接抛出而不是反复重试。
  Future<Response<dynamic>> fetch(
    Uri url,
    RemoteSystem system, {
    Map<String, String> headers = const {},
    List<String>? hops,
  }) =>
      _settle(
        system,
        url,
        () => _follow(url, headers: headers, hops: hops, closed: system.closedNotice),
        headers: headers,
        hops: hops,
      );

  /// 请求一个受保护的接口，参数以表单编码放在请求体里。
  ///
  /// 金智那套系统的取数接口全是这个形状。与 [postJson] 的两处差别都不是风格问题：
  ///
  /// - **要处理模块初始化**（首次调用回 403，先访问模块页面再重试），与 [fetch]
  ///   共用同一套。
  /// - **未登录时它回的是 302 跳认证方**，不是 401。POST 不跟随重定向，但这里不能
  ///   就此认定会话失效，见 [_postFormOnce]。
  Future<Response<dynamic>> postForm(
    Uri url,
    Map<String, String> fields,
    RemoteSystem system, {
    Map<String, String> headers = const {},
  }) =>
      _settle(system, url, () async {
        final (terminal, response) = await _postFormOnce(url, fields, headers);
        if (!_redirects(response)) return (terminal, response);

        // **跳转不等于没登录，多半只是这个子系统还没有自己的会话。**持票访问任何
        // 系统都会途经认证方，而子系统的会话正是在那一串 302 里被签发的：GET 跟随
        // 重定向，顺手就把会话领了回来；POST 不跟随，于是每次都停在认证方的登录页。
        //
        // 少了下面这一步，一个只发 POST 的模块永远建不起自己的会话，界面上显示
        // 「需要重新登录」，而用户其实一直是登录着的——点一下登录之后能好，靠的是
        // 登录页那个 GET 探针替它把会话领了回来。2026-09-05 真机踩到。
        //
        // 沿着链条走的是 GET，不是把表单重发给认证方；链条走完再把这个 POST 原样
        // 发一次。真的没登录，第二次仍会停在登录页，由判据在外层认定失效。
        await _follow(terminal, headers: headers, closed: system.closedNotice);
        return _postFormOnce(url, fields, headers);
      });

  /// 发一次表单，不跟随跳转、不套用任何系统的判据，把跳去的地址（没跳就是 [url]）与响应
  /// 交出来。账号自成一套的系统（OBE）用它登录，登没登录由那边自己判断。
  Future<(Uri, Response<dynamic>)> submitForm(
    Uri url,
    Map<String, String> fields, {
    Map<String, String> headers = const {},
  }) =>
      _postFormOnce(url, fields, headers);

  /// 同 [submitForm]，响应体写进 [savePath]。不检查写进去的是不是文件：跳转、出错的网页
  /// 也会写，由调用方看状态与内容类型，不是文件就删掉。
  Future<(Uri, Response<dynamic>)> submitDownload(Uri url, Map<String, String> fields, String savePath) async {
    final response = await _throughGateway(() => _dio.downloadUri(
          url,
          savePath,
          data: fields,
          options: Options(
            method: 'POST',
            contentType: Headers.formUrlEncodedContentType,
            headers: {'Referer': '${url.origin}/'},
          ),
        ));
    final location = response.headers.value('location');
    return (location == null ? url : url.resolve(location), response);
  }

  /// 多部分表单 POST（上传文件）。会话与跳转的处理与 [postForm] 相同。
  ///
  /// 请求体由 [body] 现造：dio 的 [FormData] 发过一次就不能再发，而跳转之后要
  /// 原样重发一次。
  Future<Response<dynamic>> postMultipart(
    Uri url,
    FormData Function() body,
    RemoteSystem system, {
    Map<String, String> headers = const {},
  }) =>
      _settle(system, url, () async {
        Future<(Uri, Response<dynamic>)> once() async {
          final response = await _throughGateway(() => _dio.postUri<dynamic>(
                url,
                data: body(),
                options: Options(headers: {'Referer': '${url.origin}/', ...headers}),
              ));
          final location = response.headers.value('location');
          return (location == null ? url : url.resolve(location), response);
        }

        final (terminal, response) = await once();
        if (!_redirects(response)) return (terminal, response);
        // 与 [postForm] 同理：先沿 GET 把子系统的会话领回来，再重发。
        await _follow(terminal, headers: headers, closed: system.closedNotice);
        return once();
      });

  static bool _redirects(Response<dynamic> response) {
    final status = response.statusCode!;
    return status >= 300 && status < 400;
  }

  /// 发一次表单 POST，并把 `Location` 解析成链条终点交给判据。
  ///
  /// 终点必须算出来：不算的话，会话真的失效时表现为「返回了一段 HTML 却解析不出
  /// 数据」，看起来像接口变了。
  Future<(Uri, Response<dynamic>)> _postFormOnce(
    Uri url,
    Map<String, String> fields,
    Map<String, String> headers,
  ) async {
    final response = await _throughGateway(() => _dio.postUri<dynamic>(
      url,
      data: fields,
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        // 不加 X-Requested-With，理由见 _follow。金智的接口不带它照样返回数据，
        // 实测与浏览器发的那一份逐字节相同。
        headers: {'Referer': '${url.origin}/', ...headers},
      ),
    ));
    final location = response.headers.value('location');
    return (location == null ? url : url.resolve(location), response);
  }

  /// 把一次请求交给系统自己的判据：先判凭据，再判模块要不要初始化。
  ///
  /// 两类失败被明确区分：**凭据失效**抛出 [SessionExpired]，需要用户重新登录；
  /// **模块未初始化**则重放一次引导地址后自行重试，用户无感。若引导之后仍未初始
  /// 化，说明引导地址已不适用，直接抛出而不是反复重试。
  Future<Response<dynamic>> _settle(
    RemoteSystem system,
    Uri url,
    Future<(Uri, Response<dynamic>)> Function() send, {
    Map<String, String> headers = const {},
    List<String>? hops,
  }) async {
    final (terminal, response) = await send();

    if (system.isUnauthenticated(terminal, response)) {
      throw sessionExpiredAt(system, url, terminal, response);
    }

    final needsBootstrap = system.needsBootstrap;
    final bootstrap = system.bootstrap;
    if (needsBootstrap == null ||
        bootstrap == null ||
        !needsBootstrap(terminal, response)) {
      return response;
    }

    await _follow(bootstrap, headers: headers, hops: hops);
    final (retryTerminal, retryResponse) = await send();

    if (system.isUnauthenticated(retryTerminal, retryResponse)) {
      throw sessionExpiredAt(system, url, retryTerminal, retryResponse);
    }
    if (needsBootstrap(retryTerminal, retryResponse)) {
      throw StateError('初始化 ${system.id.name} 模块后 $url 仍报未初始化，'
          '引导地址 $bootstrap 可能已不适用');
    }
    return retryResponse;
  }

  /// 发一个只关心成败、不关心响应体的 POST。
  ///
  /// 非 2xx 直接抛出：这个方法只用在有副作用的调用上（如标记已读），失败了必须
  /// 让调用方知道，不能当作没发生。
  Future<void> post(Uri url, {Map<String, String> headers = const {}}) async {
    final response = await _throughGateway(
        () => _dio.postUri<dynamic>(url, options: Options(headers: headers)));
    final status = response.statusCode!;
    if (status < 200 || status >= 300) {
      throw StateError('POST $url 返回 $status');
    }
  }

  /// 同 [post]，但是 GET。也只用在有副作用的调用上。
  Future<void> ping(Uri url, {Map<String, String> headers = const {}}) async {
    final response = await _throughGateway(
        () => _dio.getUri<dynamic>(url, options: Options(headers: headers)));
    final status = response.statusCode!;
    if (status < 200 || status >= 300) {
      throw StateError('GET $url 返回 $status');
    }
  }

  /// 请求一个受保护的接口，参数放在 JSON 体里。
  ///
  /// 与 [fetch] 的差别不止是动词：这里**不跟随重定向**。空间预约的接口在未鉴权
  /// 时直接回 401，不跳登录页，没有链条可跟；而 POST 遇上 302 该不该重发本来
  /// 就没有一致的答案，与其定一个用不上的规矩，不如在需要时再说。
  ///
  /// 也不处理模块初始化：那是金智那套系统的毛病，这条路上的系统没有。
  Future<Response<dynamic>> postJson(
    Uri url,
    Object body,
    RemoteSystem system, {
    Map<String, String> headers = const {},
  }) async {
    final response = await _throughGateway(() => _dio.postUri<dynamic>(
          url,
          data: body,
          // 写明是 JSON。dio 只对 Map 等几种自动加这个头，请求体是字符串数组（人大通
          // 的取消预约）时一个头都不加，服务端回 415 不支持的媒体类型。
          options: Options(
            contentType: Headers.jsonContentType,
            headers: {'Referer': '${url.origin}/', ...headers},
          ),
        ));

    if (system.isUnauthenticated(url, response)) {
      throw sessionExpiredAt(system, url, url, response);
    }

    // 门户这类系统未登录时对 POST 也回 302，一路跳到 CAS 登录页。POST 本身不重发，
    // 但要顺着跳转看清终点落在哪里，才能按系统的判据认出「没登录」；否则调用方拿到
    // 的是一个 302 的空响应，只能报成格式错误。终点不是登录页就是没见过的情况，抛出。
    final status = response.statusCode ?? 0;
    final location = response.headers.value('location');
    if (status >= 300 && status < 400 && location != null) {
      final (terminal, landed) =
          await trace(url.resolve(location), closed: system.closedNotice);
      if (system.isUnauthenticated(terminal, landed)) {
        throw sessionExpiredAt(system, url, terminal, landed);
      }
      throw StateError('POST $url 被重定向到 $terminal，不是登录页');
    }
    return response;
  }

  /// 把一个文件下载到本地路径。
  ///
  /// 必须自己检查状态码与内容类型：本客户端的 `validateStatus` 放行 4xx（3xx 与
  /// 4xx 都是要读取的信息），而 dio 的下载会把错误页原样写进目标文件——不检查的
  /// 话，用户点开的会是一个后缀为 .docx 的 HTML 登录页。
  ///
  /// [referer] 是点下载的那一页。有的网站不认没有来源页的下载；每一跳按浏览器的默认规则带，
  /// 见 [refererFor]。
  Future<void> download(Uri url, String savePath,
      {ProgressCallback? onProgress, Uri? referer}) async {
    var current = preferHttps(url);
    Response<dynamic>? response;
    for (var hop = 0; hop < _maxHops; hop++) {
      final (landed, res) = await _securely(
          current,
          (u) => _dio.downloadUri(u, savePath,
              onReceiveProgress: onProgress,
              options: Options(headers: {'Referer': ?refererFor(referer, u)})));
      current = landed;
      final status = res.statusCode!;
      if (status >= 300 && status < 400) {
        final location = res.headers.value('location');
        if (location != null) {
          current = preferHttps(_keepHttps(current, current.resolve(location)));
          continue;
        }
      }
      response = res;
      break;
    }
    if (response == null) {
      final partial = File(savePath);
      if (await partial.exists()) await partial.delete();
      throw StateError('下载 $url 重定向超过 $_maxHops 跳');
    }
    final status = response.statusCode!;
    final type = response.headers.value('content-type') ?? '';

    if (status == 200 && !type.contains('text/html')) return;

    final partial = File(savePath);
    if (await partial.exists()) await partial.delete();
    throw StateError('下载 $url 失败：HTTP $status，Content-Type $type');
  }

  /// 走一遍某个地址的重定向链，返回终点地址与响应。
  ///
  /// 与 [fetch] 的区别是不套用任何系统的判据，只把链条走完、把终点交出来。调试
  /// 页用它逐跳看流程；换令牌的握手也用它——那里要的正是链条终点的地址本身，
  /// 一次性票据就挂在上面。
  ///
  /// [responseType] 给 [ResponseType.bytes] 时终点的响应体原样是字节：取附件、自己判
  /// 断编码的网页用。
  Future<(Uri, Response<dynamic>)> trace(
    Uri url, {
    Map<String, String> headers = const {},
    List<String>? hops,
    ResponseType? responseType,
    String? Function(Uri target)? closed,
  }) =>
      _follow(url, headers: headers, hops: hops, responseType: responseType, closed: closed);

  /// 逐跳跟随重定向，返回链条终点的地址与响应。
  ///
  /// 必须自己跟随，不能用 dio 的 `followRedirects`：那个开关把重定向交给
  /// dart:io 的 HttpClient 在内部完成，中间跳转不经过 dio 的拦截器，跳转响应上的
  /// Set-Cookie 因此不会进入 Cookie 罐。而单点登录流程恰恰就是由一串携带
  /// Set-Cookie 的 302 组成的——各子系统的会话正是在这些跳转里被签发的。
  ///
  /// [gated] 为 false 时不处理 WebVPN 网关的拦截，只给登录网关本身用，见
  /// [_signInGateway]。
  Future<(Uri, Response<dynamic>)> _follow(
    Uri url, {
    Map<String, String> headers = const {},
    List<String>? hops,
    bool gated = true,
    ResponseType? responseType,
    String? Function(Uri target)? closed,
  }) async {
    // 系统说「现在不办理」的那一页不去请求：它会接着跳回自己，见
    // [RemoteSystem.closedNotice]。起点也要查，postForm 拿 POST 的跳转目标当起点。
    void stopIfClosed(Uri target) {
      final notice = closed?.call(target);
      if (notice != null) throw SystemClosed(notice, target);
    }

    stopIfClosed(url);
    var current = preferHttps(url);
    // 首个请求的来源页取目标站点自身的根地址；其后每一跳都以上一跳的地址为来源，
    // 与浏览器的行为一致。
    var referer = '${url.origin}/';

    // **同一站点同一时刻只走一条跳转链。**链条途中签发的会话 Cookie 与 OAuth 的
    // state 都只有一份，几条链并行就互相覆盖：学务中心冷启动时活动页同时发出三个
    // 请求，只有一个走到了终点，另外两个停在 CAS 的 callbackAuthorize（2026-11-29
    // 实测），拿回的不是数据，界面上报格式错误；第二次进去会话已经有了，所以好了。
    Completer<void>? chain;
    try {
      for (var hop = 0; hop < _maxHops; hop++) {
        final hopReferer = referer;
        Future<Response<dynamic>> send(Uri at) => _dio.getUri<dynamic>(
              at,
              // 只补 Referer 与调用方给的凭据头。**不要在这里加 X-Requested-With**：
              // 实测同一个未登录请求，不带该头返回 302 跳认证方，带上则返回 401 且不
              // 跳转。整个换票流程依赖跟随那个 302，统一附加会直接废掉登录链路。
              options: Options(headers: {'Referer': hopReferer, ...headers}, responseType: responseType),
            );
        final (landed, response) =
            gated ? await _securely(current, send) : (current, await send(current));
        current = landed;
        final status = response.statusCode!;
        hops?.add('$status  $current');

        if (status < 300 || status >= 400) return (current, response);

        if (hop == 0 && gated) {
          final running = _chains[url.origin];
          if (running != null) {
            // 别人正在替这个站点领会话。等它领完，这个请求多半直接就能拿到数据；
            // 仍要跳转就从头再来，那时轮到自己走。
            await running;
            return await _follow(url,
                headers: headers, hops: hops, gated: gated, responseType: responseType, closed: closed);
          }
          chain = Completer<void>();
          _chains[url.origin] = chain.future;
        }

        final location = response.headers.value('location');
        if (location == null) {
          throw StateError('$current 返回 $status，但响应里没有 Location 头');
        }
        referer = current.toString();
        current = preferHttps(_keepHttps(current, current.resolve(location)));
        stopIfClosed(current);
      }

      throw StateError('$url 的重定向超过 $_maxHops 跳，疑似循环');
    } finally {
      if (chain != null) {
        unawaited(_chains.remove(url.origin));
        chain.complete();
      }
    }
  }

  /// 各站点正在走的跳转链，见 [_follow]。
  final _chains = <String, Future<void>>{};

  /// 正在进行的网关登录。并发的请求同时被拦时共用这一次，不各登一遍。
  Future<void>? _gatewaySignIn;

  /// 发一个请求；被 WebVPN 网关拦下时先登录网关，再把同一个请求重发一次。
  ///
  /// 只在校外发生：校内来源网关一律放行（见 [WebVpn]）。拦截表现为 302 跳到网关
  /// 的登录页，**必须在各系统自己的判据之前处理**：否则微人大在校外的链条停在网关
  /// 登录页，看起来既不是它的登录页也不是业务页，会被当成没见过的情况报错。
  ///
  /// [send] 每次现造请求：多部分表单的请求体发过一次就不能再发。
  ///
  /// 网关的凭证平时不带（见 [ScopedCookieJar]），所以校外第一次访问被拦的站点总会走到
  /// 这里：罐子里有凭证就先带上重发，不行再登录网关。之后这台主机的请求直接带。
  ///
  /// 登录后只重发一次。登录成功了却还被拦，说明凭据没有生效（Cookie 没存进罐子，或者网关
  /// 换了凭据的形式），直接抛出，不反复登录。
  Future<Response<T>> _throughGateway<T>(
      Future<Response<T>> Function() send) async {
    final response = await send();
    if (!_stoppedByGateway(response)) return response;

    final at = response.requestOptions.uri;
    if (at.scheme != 'https') throw OffCampusBlocked(at);
    if (_gated.add(at.host.toLowerCase()) && await _hasGatewayCredentials()) {
      final again = await send();
      if (!_stoppedByGateway(again)) return again;
    }

    await (_gatewaySignIn ??=
        _signInGateway().whenComplete(() => _gatewaySignIn = null));

    final retried = await send();
    if (_stoppedByGateway(retried)) {
      throw StateError('已登录 WebVPN，${retried.requestOptions.uri} 仍被网关拦到登录页');
    }
    return retried;
  }

  Future<bool> _hasGatewayCredentials() async {
    final names = {for (final c in await jar.loadForRequest(WebVpn.signIn)) c.name};
    return names.containsAll(WebVpn.cookieNames);
  }

  /// 读 [url]，返回实际读的地址与响应。http 的地址被 WebVPN 拦下时换成 https 再读：凭证不走
  /// 明文。https 也连不上就抛 [OffCampusBlocked]。
  Future<(Uri, Response<T>)> _securely<T>(
      Uri url, Future<Response<T>> Function(Uri at) send) async {
    try {
      return (url, await _throughGateway(() => send(url)));
    } on OffCampusBlocked {
      final secure = toHttps(url);
      try {
        return (secure, await _throughGateway(() => send(secure)));
      } on DioException catch (e) {
        if (e.response != null) rethrow;
        throw OffCampusBlocked(url);
      }
    }
  }

  /// 用 Cookie 罐里的 CAS 会话登录 WebVPN 网关。迷你应用的 fetch 被网关拦下时用。
  Future<void> signInGateway() =>
      _gatewaySignIn ??= _signInGateway().whenComplete(() => _gatewaySignIn = null);

  static bool _stoppedByGateway(Response<dynamic> response) {
    final location = response.headers.value('location');
    return _redirects(response) &&
        location != null &&
        WebVpn.isLoginPage(response.requestOptions.uri.resolve(location));
  }

  /// 用 Cookie 罐里的 CAS 会话登录网关。
  ///
  /// 链条停在 CAS 登录页是 CAS 本身没登录，或者要求二次身份验证（校外实测），抛
  /// [SessionExpired] 或 [SecondFactorRequired] 交给界面唤起登录；
  /// 停在门户以外的别处则是网关的登录流程变了，抛出并写明停在哪里。
  Future<void> _signInGateway() async {
    final (terminal, response) = await _follow(WebVpn.signIn, gated: false);
    if (WebVpn.isPortal(terminal)) return;
    if (webvpnSystem.isUnauthenticated(terminal, response)) {
      throw sessionExpiredAt(webvpnSystem, WebVpn.signIn, terminal, response);
    }
    throw StateError('WebVPN 登录停在 $terminal（HTTP ${response.statusCode}），'
        '没有进入网关门户——网关的登录流程可能变了');
  }

  /// 同一个站点把自己从 https 跳到 http 时，照浏览器的做法换回 https。
  ///
  /// 学务中心（xwzx）登录后会跳到 `http://xwzx.ruc.edu.cn/campus`，而它的会话
  /// Cookie 都带 `Secure`，明文请求里不发送。服务端于是当作没登录，再走一遍登录，
  /// 回来又跳到 http，如此循环（2026-11-29 真机踩到）。浏览器在这一跳上自己把
  /// http 升级成 https（Chrome 的 HTTPS 升级，网络面板里是一个 307），所以网页
  /// 不出问题。只升级同一主机的降级：本来就只走 http 的站点不受影响。
  static Uri _keepHttps(Uri from, Uri to) =>
      from.scheme == 'https' && to.scheme == 'http' && to.host == from.host
          ? to.replace(scheme: 'https', port: to.hasPort && to.port != 80 ? to.port : null)
          : to;
}

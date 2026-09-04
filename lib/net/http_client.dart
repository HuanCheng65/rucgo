import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../auth/topology.dart';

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
    _dio.interceptors.add(CookieManager(jar));
    if (adapter != null) _dio.httpClientAdapter = adapter;
  }

  static const _maxHops = 10;

  final CookieJar jar;
  final Dio _dio;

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
        () => _follow(url, headers: headers, hops: hops),
        headers: headers,
        hops: hops,
      );

  /// 请求一个受保护的接口，参数以表单编码放在请求体里。
  ///
  /// 金智那套系统的取数接口全是这个形状。与 [postJson] 的两处差别都不是风格问题：
  ///
  /// - **要处理模块初始化**（首次调用回 403，先访问模块页面再重试），与 [fetch]
  ///   共用同一套。
  /// - **未登录时它回的是 302 跳认证方**，不是 401。这里不跟随那一跳——POST 遇上
  ///   302 该不该重发本来就没有一致的答案——但要把 `Location` 解析出来当作链条终
  ///   点交给判据。不这么做，会话过期会表现为「返回了一段 HTML 却解析不出课表」。
  Future<Response<dynamic>> postForm(
    Uri url,
    Map<String, String> fields,
    RemoteSystem system, {
    Map<String, String> headers = const {},
  }) =>
      _settle(system, url, () async {
        final response = await _dio.postUri<dynamic>(
          url,
          data: fields,
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            // 不加 X-Requested-With，理由见 _follow。金智的接口不带它照样返回
            // 数据，实测与浏览器发的那一份逐字节相同。
            headers: {'Referer': '${url.origin}/', ...headers},
          ),
        );
        final location = response.headers.value('location');
        return (location == null ? url : url.resolve(location), response);
      });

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
      throw SessionExpired(system, url, terminal, response);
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
      throw SessionExpired(system, url, retryTerminal, retryResponse);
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
  Future<void> post(Uri url) async {
    final response = await _dio.postUri<dynamic>(url);
    final status = response.statusCode!;
    if (status < 200 || status >= 300) {
      throw StateError('POST $url 返回 $status');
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
    final response = await _dio.postUri<dynamic>(
      url,
      data: body,
      options: Options(headers: {'Referer': '${url.origin}/', ...headers}),
    );

    if (system.isUnauthenticated(url, response)) {
      throw SessionExpired(system, url, url, response);
    }
    return response;
  }

  /// 把一个文件下载到本地路径。
  ///
  /// 必须自己检查状态码与内容类型：本客户端的 `validateStatus` 放行 4xx（3xx 与
  /// 4xx 都是要读取的信息），而 dio 的下载会把错误页原样写进目标文件——不检查的
  /// 话，用户点开的会是一个后缀为 .docx 的 HTML 登录页。
  Future<void> download(Uri url, String savePath) async {
    final response = await _dio.downloadUri(url, savePath);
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
  Future<(Uri, Response<dynamic>)> trace(
    Uri url, {
    Map<String, String> headers = const {},
    List<String>? hops,
  }) =>
      _follow(url, headers: headers, hops: hops);

  /// 逐跳跟随重定向，返回链条终点的地址与响应。
  ///
  /// 必须自己跟随，不能用 dio 的 `followRedirects`：那个开关把重定向交给
  /// dart:io 的 HttpClient 在内部完成，中间跳转不经过 dio 的拦截器，跳转响应上的
  /// Set-Cookie 因此不会进入 Cookie 罐。而单点登录流程恰恰就是由一串携带
  /// Set-Cookie 的 302 组成的——各子系统的会话正是在这些跳转里被签发的。
  Future<(Uri, Response<dynamic>)> _follow(
    Uri url, {
    Map<String, String> headers = const {},
    List<String>? hops,
  }) async {
    var current = url;
    // 首个请求的来源页取目标站点自身的根地址；其后每一跳都以上一跳的地址为来源，
    // 与浏览器的行为一致。
    var referer = '${url.origin}/';

    for (var hop = 0; hop < _maxHops; hop++) {
      final response = await _dio.getUri<dynamic>(
        current,
        // 只补 Referer 与调用方给的凭据头。**不要在这里加 X-Requested-With**：
        // 实测同一个未登录请求，不带该头返回 302 跳认证方，带上则返回 401 且不
        // 跳转。整个换票流程依赖跟随那个 302，统一附加会直接废掉登录链路。
        options: Options(headers: {'Referer': referer, ...headers}),
      );
      final status = response.statusCode!;
      hops?.add('$status  $current');

      if (status < 300 || status >= 400) return (current, response);

      final location = response.headers.value('location');
      if (location == null) {
        throw StateError('$current 返回 $status，但响应里没有 Location 头');
      }
      referer = current.toString();
      current = current.resolve(location);
    }

    throw StateError('$url 的重定向超过 $_maxHops 跳，疑似循环');
  }
}

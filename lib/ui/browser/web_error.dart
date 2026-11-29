/// 主页面没能加载出来的原因。
///
/// 只分用户能据以行动的几种：没网要检查网络，网站不应答要等一等，域名解析不了要
/// 看地址或换到校园网，证书不对要警惕。其余的归 [other]，错误代码照原样显示。
enum WebErrorKind { offline, timeout, notFound, insecure, other }

class WebError {
  const WebError(this.kind, this.code);

  /// 从 WebView 报的错误描述（Chromium 的 `net::ERR_*`）归类。
  factory WebError.fromDescription(String description) {
    final code = RegExp(r'ERR_[A-Z_]+').stringMatch(description) ?? description;
    final kind = switch (code) {
      'ERR_INTERNET_DISCONNECTED' ||
      'ERR_NETWORK_CHANGED' => WebErrorKind.offline,
      'ERR_NAME_NOT_RESOLVED' ||
      'ERR_NAME_RESOLUTION_FAILED' => WebErrorKind.notFound,
      'ERR_CONNECTION_TIMED_OUT' ||
      'ERR_TIMED_OUT' ||
      'ERR_CONNECTION_REFUSED' ||
      'ERR_CONNECTION_RESET' ||
      'ERR_CONNECTION_CLOSED' ||
      'ERR_ADDRESS_UNREACHABLE' => WebErrorKind.timeout,
      _ when code.startsWith('ERR_CERT_') || code.startsWith('ERR_SSL_') =>
        WebErrorKind.insecure,
      _ => WebErrorKind.other,
    };
    return WebError(kind, code);
  }

  final WebErrorKind kind;

  /// 原样显示在错误页底部，便于向学校报修时说清楚。
  final String code;
}

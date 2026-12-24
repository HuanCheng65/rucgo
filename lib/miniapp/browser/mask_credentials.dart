/// 把登录凭证从交给模型的文字里遮掉。
///
/// 写应用时模型要看学校网页发了哪些请求、带了哪些请求头，不需要知道凭证的值：装到手机上的
/// 应用自己登录、自己换。名字照留，只遮值。
library;

const hiddenCredential = '（不显示）';

final _credentialName = RegExp(r'auth|token|session|secret|ticket|openid|api-?key', caseSensitive: false);

/// 这个请求头带的是不是登录凭证。
bool isCredentialHeader(String name) => _credentialName.hasMatch(name);

/// 请求头的值：留下 `Bearer` 这样的前缀，写应用时要照着写。
String maskHeader(String value) => switch (RegExp(r'^(Bearer|Basic|Token)\s', caseSensitive: false).firstMatch(value)) {
      final m? => '${m[1]} $hiddenCredential',
      null => hiddenCredential,
    };

/// 短于这个长度的不当凭证找：`1`、`zh-CN` 这样的 Cookie 值到处都是。
const _minLength = 12;

/// 浏览器发过的请求里带着的凭证：各个 Cookie 的值、凭证请求头的值。
Set<String> credentialValues(Iterable<Map<String, String>> requestHeaders) {
  final out = <String>{};
  void add(String value) {
    final v = value.trim();
    if (v.length >= _minLength) out.add(v);
  }

  for (final headers in requestHeaders) {
    for (final MapEntry(:key, :value) in headers.entries) {
      if (key.toLowerCase() == 'cookie') {
        for (final pair in value.split(';')) {
          final at = pair.indexOf('=');
          if (at > 0) add(pair.substring(at + 1));
        }
      } else if (isCredentialHeader(key)) {
        add(value.replaceFirst(RegExp(r'^(Bearer|Basic|Token)\s+', caseSensitive: false), ''));
      }
    }
  }
  return out;
}

const _names = r'[\w\-]*(?:token|ticket|openid|session_?id)';

final _jwt = RegExp(r'\beyJ[\w\-]{8,}\.[\w\-]{8,}\.[\w\-]*');
final _casTicket = RegExp(r'\b(?:ST|TGT|PT|PGT)-\d+-[\w.\-]+');
final _query = RegExp('([?&]$_names=)[^&#\\s"\'<>]+', caseSensitive: false);

/// JSON 里的 `"token":"…"`，也认转义过的（`\"token\":\"…\"`）。
final _json = RegExp('(\\\\?"$_names\\\\?"\\s*:\\s*\\\\?")[^"\\\\]{8,}', caseSensitive: false);

/// 遮掉 [text] 里的凭证：[known] 是已知的值（见 [credentialValues]），其余按样子认。
String maskCredentials(String text, {Set<String> known = const {}}) {
  var out = text;
  // 长的先换：短的可能是长的一部分。
  for (final value in known.toList()..sort((a, b) => b.length.compareTo(a.length))) {
    out = out.replaceAll(value, hiddenCredential);
  }
  return out
      .replaceAll(_jwt, hiddenCredential)
      .replaceAll(_casTicket, hiddenCredential)
      .replaceAllMapped(_query, (m) => '${m[1]}$hiddenCredential')
      .replaceAllMapped(_json, (m) => '${m[1]}$hiddenCredential');
}

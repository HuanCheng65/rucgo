import 'dart:convert';
import 'dart:io';

import 'session_cipher.dart';
import 'topology.dart';

/// 从 WebView 本地存储里读到的凭据，留一份在原生这边。
///
/// **为什么要留。**本科教务的凭据只能靠一个无头 WebView 打开教务、等单页应用把它
/// 写进本地存储再读出来，一次要好几秒，中途页面还在跳转，是整条链路里最容易卡住的
/// 一步。以前凭据只记在内存里，每次冷启动、每次进程被系统收走，第一个教务请求都要
/// 再走一遍。凭据本身能用十二小时，与它配对的 `SESSION` Cookie 早已落盘在 Cookie
/// 罐里，把凭据也落盘，绝大多数请求就根本不必碰 WebView。后台取数也因此用得上。
///
/// 与 Cookie 罐同一个目录、同一种保护：在应用私有目录里加密存放，凭据的分量与 Cookie 相当。
abstract interface class TokenVault {
  Future<String?> read(SystemId system);
  Future<void> write(SystemId system, String token);
  Future<void> remove(SystemId system);
  Future<void> clear();
}

/// 只记在内存里。测试与没有落盘需求的场合用。
class MemoryTokenVault implements TokenVault {
  final _tokens = <SystemId, String>{};

  @override
  Future<String?> read(SystemId system) async => _tokens[system];

  @override
  Future<void> write(SystemId system, String token) async => _tokens[system] = token;

  @override
  Future<void> remove(SystemId system) async => _tokens.remove(system);

  @override
  Future<void> clear() async => _tokens.clear();
}

/// 存成一个加密的 JSON 文件，见 [SessionCipher]。读不懂就当没有：大不了再去 WebView 里
/// 读一次。
class FileTokenVault implements TokenVault {
  FileTokenVault(File file, {this._cipher = SessionCipher.shared})
      : _file = SealedFile(file);

  final SealedFile _file;
  final Future<SessionCipher?> Function() _cipher;

  /// 取不到密钥时只记在这里，不落盘。
  Map<String, String> _memory = {};

  /// 串行读写：并发 write/remove 不会互相覆盖。
  Future<void> _tail = Future<void>.value();

  Future<T> _serial<T>(Future<T> Function() job) {
    final next = _tail.then((_) => job());
    _tail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<Map<String, String>> _load() async {
    final cipher = await _cipher();
    if (cipher == null) return {..._memory};
    try {
      final decoded = jsonDecode(_file.read(cipher) ?? '{}');
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is String) '${entry.key}': entry.value as String,
      };
    } on Object {
      return {};
    }
  }

  Future<void> _save(Map<String, String> tokens) async {
    _memory = {};
    if (tokens.isEmpty) return _file.delete();
    final cipher = await _cipher();
    if (cipher == null) {
      _memory = tokens;
    } else {
      _file.write(cipher, jsonEncode(tokens));
    }
  }

  @override
  Future<String?> read(SystemId system) => _serial(() async => (await _load())[system.name]);

  @override
  Future<void> write(SystemId system, String token) => _serial(() async {
        final tokens = await _load();
        if (tokens[system.name] == token) return;
        await _save({...tokens, system.name: token});
      });

  @override
  Future<void> remove(SystemId system) => _serial(() async {
        final tokens = await _load();
        if (tokens.remove(system.name) == null) return;
        await _save(tokens);
      });

  @override
  Future<void> clear() => _serial(() => _save({}));
}

/// JWT 是否已经过期（或再过 [margin] 就过期）。
///
/// 读不出 `exp` 的一律当作没过期：这只是省一次注定失败的请求，判断不了就交给服务端。
bool jwtExpired(String token, {DateTime? now, Duration margin = const Duration(seconds: 30)}) {
  final parts = token.split('.');
  if (parts.length != 3) return false;
  try {
    final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    final exp = payload is Map ? payload['exp'] : null;
    if (exp is! num) return false;
    final expiry = DateTime.fromMillisecondsSinceEpoch((exp * 1000).round());
    return !expiry.isAfter((now ?? DateTime.now()).add(margin));
  } on Object {
    return false;
  }
}

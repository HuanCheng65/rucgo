import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

import '../background/isolate_lock.dart';

/// 登录状态落盘时的加密：ChaCha20-Poly1305，256 位密钥由系统的安全存储（安卓
/// Keystore）保管。
///
/// 原生这边存登录状态的有三处：Cookie 罐、教务凭据（[TokenVault]）、迷你应用各自的
/// Cookie 罐，都用同一把密钥。系统 WebView 自己的 Cookie 库不归 App 管，加密不了。
///
/// 用它而不用 AES-GCM：两者强度相当，pointycastle 的 GCM 慢十几倍（2026-12-24 编译后实测
/// 8 KB 要 10 毫秒，这个 0.7 毫秒），而每次收到 Cookie 都要写，会卡住界面。
///
/// 密钥不要求指纹或解锁：后台取数时没有人在旁边。所以它防的是文件被拷走，防不住
/// 已经取得 Root 权限、能以本 App 的身份运行的程序。
class SessionCipher {
  SessionCipher(Uint8List key) : _key = KeyParameter(key);

  final KeyParameter _key;
  static final _random = Random.secure();

  /// 密文文件的开头。没有它的是以前版本留下的明文。
  static const _mark = [0x52, 0x47, 0x53, 0x01];
  static const _nonceLength = 12;

  static bool isSealed(List<int> bytes) {
    if (bytes.length < _mark.length) return false;
    for (var i = 0; i < _mark.length; i++) {
      if (bytes[i] != _mark[i]) return false;
    }
    return true;
  }

  static Uint8List randomBytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

  Uint8List seal(String text) {
    final nonce = randomBytes(_nonceLength);
    final sealed = _run(true, nonce, utf8.encode(text));
    return (BytesBuilder(copy: false)
          ..add(_mark)
          ..add(nonce)
          ..add(sealed))
        .takeBytes();
  }

  /// 解开 [seal] 的结果。密钥对不上或内容被改过时返回空。
  String? open(Uint8List bytes) {
    const start = _nonceLength + 4;
    if (!isSealed(bytes) || bytes.length < start) return null;
    try {
      final nonce = Uint8List.sublistView(bytes, _mark.length, start);
      return utf8.decode(_run(false, nonce, Uint8List.sublistView(bytes, start)));
    } on ArgumentError {
      // 校验码对不上，或短得放不下校验码。
      return null;
    } on FormatException {
      return null;
    }
  }

  /// 不能用 `process()`：pointycastle 这个算法的 `process()` 漏了最后一步，既不处理末尾的
  /// 数据，也不写、不核对校验码。
  Uint8List _run(bool encrypt, Uint8List nonce, Uint8List input) {
    final aead = ChaCha20Poly1305(ChaCha7539Engine(), Poly1305())
      ..init(encrypt, AEADParameters(_key, 128, nonce, Uint8List(0)));
    final out = Uint8List(aead.getOutputSize(input.length));
    final written = aead.processBytes(input, 0, input.length, out, 0);
    aead.doFinal(out, written);
    return out;
  }

  static const _name = 'session.key';
  static const _storage = FlutterSecureStorage();
  static Future<SessionCipher?>? _shared;

  /// 本机这把密钥，第一次用时生成。安全存储读写不了时为空：登录状态这一次只留在
  /// 内存里，**不退回明文**，也不动已有的文件；下次打开 App 再试。
  static Future<SessionCipher?> shared() => _shared ??= load().then((cipher) {
        if (cipher == null) _shared = null;
        return cipher;
      });

  static Future<SessionCipher?> load({Duration timeout = const Duration(seconds: 8)}) async {
    try {
      return await _load().timeout(timeout);
    } on Object catch (error) {
      developer.log('取不到登录状态的密钥，这一次不落盘：${error.runtimeType}', name: 'session');
      return null;
    }
  }

  static Future<SessionCipher> _load() async {
    final saved = _decode(await _storage.read(key: _name));
    if (saved != null) return SessionCipher(saved);
    // 界面、分享窗口、后台可能同时第一次用到：先拿锁再看一遍，只生成一把。
    return withIsolateLock('rucgo.lock.session_key', () async {
      final other = _decode(await _storage.read(key: _name));
      if (other != null) return SessionCipher(other);
      final key = randomBytes(32);
      await _storage.write(key: _name, value: base64Encode(key));
      // 读回来核对：没存住的密钥加密出来的文件，下次就打不开了。
      final kept = _decode(await _storage.read(key: _name));
      if (kept == null || base64Encode(kept) != base64Encode(key)) throw StateError('密钥没有存住');
      return SessionCipher(key);
    }, poll: const Duration(milliseconds: 50));
  }

  static Uint8List? _decode(String? value) {
    if (value == null) return null;
    try {
      final key = base64Decode(value);
      return key.length == 32 ? key : null;
    } on FormatException {
      return null;
    }
  }
}

/// 一个存着登录状态的加密文件。
class SealedFile {
  SealedFile(this.file);

  final File file;

  /// 读出内容。以前版本留下的明文当场换成密文；打不开的（密钥没了、写坏了）删掉，
  /// 当作没登录过，由 WebView 里的登录状态补回来。
  ///
  /// 读到换成密文之间不能让出：中间若有别处写入，会被这里的旧内容盖掉。
  String? read(SessionCipher cipher) {
    if (!file.existsSync()) return null;
    final bytes = file.readAsBytesSync();
    if (SessionCipher.isSealed(bytes)) {
      final text = cipher.open(bytes);
      if (text == null) delete();
      return text;
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      delete();
      return null;
    }
    write(cipher, text);
    return text;
  }

  /// 先写临时文件再改名：写到一半被系统收走，留下的也是完整的旧文件。
  void write(SessionCipher cipher, String text) {
    file.parent.createSync(recursive: true);
    final suffix = base64Url.encode(SessionCipher.randomBytes(6));
    final temp = File('${file.path}.$suffix.tmp');
    try {
      temp.writeAsBytesSync(cipher.seal(text));
      temp.renameSync(file.path);
    } on Object {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }

  void delete() {
    if (file.existsSync()) file.deleteSync();
  }
}

/// Cookie 罐的加密存储，目录结构与 cookie_jar 自带的 [FileStorage] 相同，以前的文件接着用。
class SealedCookieStorage implements Storage {
  SealedCookieStorage(this.dir, {Future<SessionCipher?> Function() cipher = SessionCipher.shared})
      : _openCipher = cipher;

  final String dir;
  final Future<SessionCipher?> Function() _openCipher;
  SessionCipher? _cipher;
  late Directory _current;

  /// 没有密钥时存在这里。
  final _memory = <String, String>{};

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) async {
    _current = Directory('$dir/ie${ignoreExpires ? 1 : 0}_ps${persistSession ? 1 : 0}');
    final cipher = _cipher = await _openCipher();
    if (cipher == null || !_current.existsSync()) return;
    // 罐子按主机用到才读。以前留下的明文不等用到，打开时全部换成密文。
    for (final file in _current.listSync().whereType<File>()) {
      if (file.path.endsWith('.tmp')) continue;
      SealedFile(file).read(cipher);
    }
  }

  SealedFile _file(String key) => SealedFile(File('${_current.path}/$key'));

  @override
  Future<String?> read(String key) async {
    final cipher = _cipher;
    return cipher == null ? _memory[key] : _file(key).read(cipher);
  }

  @override
  Future<void> write(String key, String value) async {
    final cipher = _cipher;
    if (cipher == null) {
      _memory[key] = value;
    } else {
      _file(key).write(cipher, value);
    }
  }

  // 退出登录、换身份时有没有密钥都要把文件删掉。
  @override
  Future<void> delete(String key) async {
    _memory.remove(key);
    _file(key).delete();
  }

  @override
  Future<void> deleteAll(List<String> keys) async {
    _memory.clear();
    if (_current.existsSync()) _current.deleteSync(recursive: true);
  }
}

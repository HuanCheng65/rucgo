/// [MailClient] 的实现：收信走 IMAP，发信走 SMTP，都在 TLS 上（enough_mail）。
library;

import 'dart:async';
import 'dart:io';

import 'package:enough_mail/enough_mail.dart' as em;
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import 'mail_account.dart';
import 'mail_client.dart';
import 'mail_text.dart';

/// 超过这么大的邮件，读正文时只取开头一段：大的是附件，正文在最前面。
const _wholeLimit = 2 * 1024 * 1024;
const _headBytes = 1024 * 1024;

/// 一次取多少封的信封。
const _batch = 100;

class EnoughMailClient implements MailClient {
  EnoughMailClient({
    this.imapPort = 993,
    this.smtpPort = 465,
    this.onBadCertificate,
    this.idle = const Duration(seconds: 60),
    this.version = '',
  });

  final int imapPort;
  final int smtpPort;

  /// 只给测试连本机的自签名服务器用，应用里不给：证书不对就不连。
  final bool Function(X509Certificate)? onBadCertificate;

  /// 用完以后连接留多久：一次提问往往连着搜索、读几封，不必每次重新登录。
  final Duration idle;

  /// 应用版本，登录后报给服务器（网易的邮箱要求客户端报名字，不报就拒绝打开文件夹）。
  final String version;

  final _connections = <String, _Connection>{};

  /// 列过的信封，再列时不重取。键是 账号/文件夹/uidValidity/uid。
  final _summaries = <String, MailSummary>{};

  static const _timeout = Duration(seconds: 20);

  static String _sign(MailAccount a) => '${a.address}\n${a.code}\n${a.imapHost}';

  // -------------------------------------------------------------------------
  // 连接
  // -------------------------------------------------------------------------

  Future<em.ImapClient> _open(MailAccount account) async {
    final client = em.ImapClient(
      onBadCertificate: onBadCertificate,
      defaultWriteTimeout: _timeout,
      defaultResponseTimeout: const Duration(seconds: 45),
    );
    try {
      await client.connectToServer(account.imapHost, imapPort, timeout: _timeout);
    } on Object catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      throw MailUnreachable(account.imapHost, _reason(error));
    }
    try {
      await client.login(account.address, account.code);
    } on em.ImapException catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      final detail = _firstLine(error.message);
      // 服务器断开、超时也从这里出来：那不是授权码的问题。
      if (_dropped(detail)) throw MailUnreachable(account.imapHost, detail);
      throw MailAuthFailure(detail);
    } on Object catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      throw MailUnreachable(account.imapHost, _reason(error));
    }
    if (client.serverInfo.supportsId) {
      try {
        await client.id(clientId: em.Id(name: 'RUCGo', version: version.isEmpty ? null : version));
      } on Object catch (error) {
        debugPrint('邮箱服务器没有接受客户端名称：$error');
      }
    }
    return client;
  }

  /// 在 [account] 的连接上做 [work]。同一个邮箱的几件事排队做；连接断了重连一次再做。
  Future<T> _run<T>(MailAccount account, Future<T> Function(em.ImapClient client) work) {
    final sign = _sign(account);
    var connection = _connections[account.id];
    if (connection == null || connection.sign != sign) {
      connection?.close();
      connection = _connections[account.id] = _Connection(sign, idle);
    }
    return connection.run(() => _open(account), (client) async {
      try {
        return await work(client);
      } on em.ImapException catch (error) {
        final detail = _firstLine(error.message);
        if (_dropped(detail)) throw MailUnreachable(account.imapHost, detail);
        throw MailRefused(detail);
      } on SocketException catch (error) {
        throw MailUnreachable(account.imapHost, _reason(error));
      } on TimeoutException {
        throw MailUnreachable(account.imapHost);
      }
    });
  }

  /// 断开全部连接，应用退到后台时用。下次要用时再连。
  void disconnectAll() {
    for (final c in _connections.values) {
      c.close();
    }
    _connections.clear();
  }

  static bool _dropped(String message) =>
      message.isEmpty || RegExp('disconnect|timeout|timed out|connection|socket', caseSensitive: false).hasMatch(message);

  static String _firstLine(String? text) => (text ?? '').split('\n').first.trim();

  static String _reason(Object error) => switch (error) {
        SocketException(:final osError?) => osError.message,
        SocketException(:final message) => message,
        TimeoutException() => '',
        HandshakeException(:final message) => message,
        em.ImapException(:final message) => _firstLine(message),
        em.SmtpException(:final message) => _firstLine(message),
        _ => _firstLine('$error'),
      };

  // -------------------------------------------------------------------------
  // 收信
  // -------------------------------------------------------------------------

  @override
  Future<void> check(MailAccount account) async {
    // 收信走一遍打开收件箱：网易的邮箱登录成功以后才在这一步拒绝没开 IMAP 的账号。
    await _run(account, (client) => client.selectInbox());
    final smtp = await _smtp(account);
    unawaited(_quit(smtp));
  }

  @override
  Future<List<MailFolder>> folders(MailAccount account) => _run(account, (client) async {
        final boxes = await client.listMailboxes(recursive: true);
        final folders = [
          for (final b in boxes)
            if (!b.isNotSelectable) MailFolder(path: b.path, name: b.name),
        ];
        final inbox = folders.where((f) => f.isInbox);
        return [...inbox, for (final f in folders) if (!f.isInbox) f];
      });

  static final _imapDate = DateFormat('d-MMM-yyyy', 'en_US');

  static String _dates(DateTime? since, DateTime? until) => [
        if (since != null) 'SINCE ${_imapDate.format(since)}',
        if (until != null) 'BEFORE ${_imapDate.format(until)}',
      ].join(' ');

  @override
  Future<List<MailSummary>> list(MailAccount account, String folder, {DateTime? since, DateTime? until, int limit = 300}) =>
      _run(account, (client) async {
        final box = await client.selectMailboxByPath(folder);
        if (box.messagesExists == 0) return const [];
        final dates = _dates(since, until);
        final found = await client.uidSearchMessages(searchCriteria: dates.isEmpty ? 'ALL' : dates);
        return _fetch(client, account, folder, box, _latest(found, limit));
      });

  @override
  Future<List<MailSummary>> searchText(MailAccount account, String folder, String text,
          {DateTime? since, DateTime? until, int limit = 50}) =>
      _run(account, (client) async {
        final box = await client.selectMailboxByPath(folder);
        if (box.messagesExists == 0) return const [];
        final query = em.SearchQueryBuilder.from(text, em.SearchQueryType.body, since: since, before: until);
        final em.SearchImapResult found;
        try {
          found = await client.uidSearchMessagesWithQuery(query);
        } on em.ImapException catch (error) {
          if (_dropped(_firstLine(error.message))) rethrow;
          // 有的服务器不支持按中文搜正文：当作没有命中，调用方仍有按标题、发件人找到的。
          debugPrint('邮箱服务器不支持正文搜索：$error');
          return const [];
        }
        return _fetch(client, account, folder, box, _latest(found, limit));
      });

  static List<int> _latest(em.SearchImapResult result, int limit) {
    final ids = [...?result.matchingSequence?.toList()]..sort();
    return ids.length > limit ? ids.sublist(ids.length - limit) : ids;
  }

  Future<List<MailSummary>> _fetch(
      em.ImapClient client, MailAccount account, String folder, em.Mailbox box, List<int> uids) async {
    String key(int uid) => '${account.id}/$folder/${box.uidValidity}/$uid';
    final missing = [for (final u in uids) if (!_summaries.containsKey(key(u))) u];
    for (var i = 0; i < missing.length; i += _batch) {
      final part = missing.sublist(i, i + _batch > missing.length ? missing.length : i + _batch);
      final result = await client.uidFetchMessages(em.MessageSequence.fromIds(part, isUid: true), '(UID ENVELOPE FLAGS INTERNALDATE)');
      for (final m in result.messages) {
        final uid = m.uid;
        if (uid != null) _summaries[key(uid)] = _summary(account, folder, uid, m);
      }
    }
    return [for (final u in uids.reversed) ?_summaries[key(u)]]..sort((a, b) => b.date.compareTo(a.date));
  }

  static MailPerson? _person(em.MailAddress? a) =>
      a == null || a.email.isEmpty ? null : MailPerson(a.email, a.personalName?.trim() ?? '');

  static List<MailPerson> _people(List<em.MailAddress>? list) => [for (final a in list ?? const <em.MailAddress>[]) ?_person(a)];

  static MailSummary _summary(MailAccount account, String folder, int uid, em.MimeMessage m) {
    final e = m.envelope;
    final from = _people(e?.from ?? m.from).firstOrNull ?? const MailPerson('');
    final reply = _people(e?.replyTo ?? m.replyTo).firstOrNull;
    return MailSummary(
      account: account.id,
      folder: folder,
      uid: uid,
      subject: (e?.subject ?? m.decodeSubject() ?? '').trim(),
      from: from,
      // 没写日期、或写坏了的，用服务器收到的时刻。
      date: ((e?.date ?? m.decodeDate()) ?? em.DateCodec.decodeDate(m.internalDate) ?? DateTime.fromMillisecondsSinceEpoch(0)).toLocal(),
      to: _people(e?.to ?? m.to),
      cc: _people(e?.cc ?? m.cc),
      replyTo: reply == null || reply.same(from.address) ? null : reply,
      messageId: e?.messageId ?? m.getHeaderValue('message-id'),
      seen: m.isSeen,
    );
  }

  /// 附件的文件名。中文名有几种编码写法，`filename*=utf-8''…` 与分成几段的 `filename*0*=` 库里没有
  /// 认全，这里补上。
  static String? _fileName(em.ContentInfo info) {
    if (info.fileName case final String name when name.trim().isNotEmpty) return name.trim();
    for (final (key, params) in [
      ('filename', info.contentDisposition?.parameters),
      ('name', info.contentType?.parameters),
    ]) {
      if (params == null) continue;
      final all = {for (final e in params.entries) e.key.toLowerCase(): e.value};
      final parts = [
        ?all['$key*'],
        for (var i = 0; all['$key*$i*'] != null || all['$key*$i'] != null; i++) all['$key*$i*'] ?? all['$key*$i']!,
      ];
      if (parts.isEmpty) continue;
      final text = parts.join().replaceAll('"', '');
      final encoded = RegExp(r"^[^']*'[^']*'(.*)$").firstMatch(text)?[1] ?? text;
      try {
        return Uri.decodeComponent(encoded);
      } on Object {
        return encoded;
      }
    }
    return null;
  }

  static List<em.ContentInfo> _files(em.MimeMessage m) => [
        ...m.findContentInfo(),
        // 正文里没有引用到的行内文件（有的客户端把附件标成行内），有文件名才算。
        for (final i in m.findContentInfo(disposition: em.ContentDisposition.inline))
          if (i.cid == null && _fileName(i) != null) i,
      ];

  @override
  Future<MailMessage> read(MailAccount account, MailSummary mail) => _run(account, (client) async {
        await client.selectMailboxByPath(mail.folder);
        final head = (await client.uidFetchMessage(mail.uid, '(UID BODYSTRUCTURE RFC822.SIZE)')).messages.firstOrNull;
        if (head == null) throw const MailRefused('这封邮件已不在文件夹里');
        final whole = (head.size ?? 0) <= _wholeLimit;
        final body = (await client.uidFetchMessage(mail.uid, whole ? '(UID BODY.PEEK[])' : '(UID BODY.PEEK[]<0.$_headBytes>)'))
            .messages
            .firstOrNull;
        if (body == null) throw const MailRefused('这封邮件已不在文件夹里');
        final plain = body.decodeTextPlainPart();
        final rich = body.decodeTextHtmlPart();
        final text = plain != null && plain.trim().isNotEmpty ? tidyText(plain) : (rich == null ? '' : htmlToText(rich));
        return MailMessage(
          summary: mail,
          text: text,
          attachments: [
            for (final (i, f) in _files(head).indexed)
              MailAttachment(index: i, name: _fileName(f) ?? '附件 ${i + 1}', size: _decodedSize(head, f)),
          ],
          references: [
            for (final m in RegExp('<[^<>]+>').allMatches(body.getHeaderValue('references') ?? '')) m[0]!,
          ],
        );
      });

  /// 附件的大小。服务器给的是编码后的字节数，base64 的要折算回来。
  static int? _decodedSize(em.MimeMessage message, em.ContentInfo info) {
    if (info.size case final int size) return size;
    final body = message.body?.getChildPart(info.fetchId);
    final size = body?.size;
    if (size == null) return null;
    return body?.encoding?.toLowerCase() == 'base64' ? size * 57 ~/ 78 : size;
  }

  @override
  Future<Uint8List> download(MailAccount account, MailSummary mail, MailAttachment attachment) =>
      _run(account, (client) async {
        await client.selectMailboxByPath(mail.folder);
        final message = (await client.uidFetchMessage(mail.uid, '(UID BODY.PEEK[])', responseTimeout: const Duration(minutes: 5)))
            .messages
            .firstOrNull;
        if (message == null) throw const MailRefused('这封邮件已不在文件夹里');
        final info = _files(message).elementAtOrNull(attachment.index);
        final bytes = info == null ? null : message.getPart(info.fetchId)?.decodeContentBinary();
        if (bytes == null) throw const MailRefused('服务器没有返回这个附件');
        return bytes;
      });

  // -------------------------------------------------------------------------
  // 发信
  // -------------------------------------------------------------------------

  Future<em.SmtpClient> _smtp(MailAccount account) async {
    // 报给服务器的主机名：只写域名，不带手机的信息。
    final client = em.SmtpClient(account.address.split('@').last, onBadCertificate: onBadCertificate);
    try {
      await client.connectToServer(account.smtpHost, smtpPort, timeout: _timeout);
      await client.ehlo().timeout(_timeout);
    } on Object catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      throw MailUnreachable(account.smtpHost, _reason(error));
    }
    try {
      final login = !client.serverInfo.supportsAuth(em.AuthMechanism.plain) && client.serverInfo.supportsAuth(em.AuthMechanism.login);
      await client
          .authenticate(account.address, account.code, login ? em.AuthMechanism.login : em.AuthMechanism.plain)
          .timeout(_timeout);
    } on em.SmtpException catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      final detail = _firstLine(error.message);
      if (_dropped(detail)) throw MailUnreachable(account.smtpHost, detail);
      throw MailAuthFailure(detail);
    } on Object catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      throw MailUnreachable(account.smtpHost, _reason(error));
    }
    return client;
  }

  static Future<void> _quit(em.SmtpClient client) async {
    try {
      await client.quit().timeout(const Duration(seconds: 5));
    } on Object {
      // 已经发完，道别失败不影响结果。
      await client.disconnect().catchError((_) {});
    }
  }

  static em.MailAddress _address(MailPerson p) => em.MailAddress(p.name.isEmpty ? null : p.name, p.address);

  static Future<em.MimeMessage> _build(OutgoingMail mail) async {
    final text = mail.text.replaceAll('\n', '\r\n');
    const base64 = em.TransferEncoding.base64;
    final em.MessageBuilder builder;
    if (mail.files.isEmpty) {
      builder = em.MessageBuilder(text: text, transferEncoding: base64, characterSet: em.CharacterSet.utf8);
    } else {
      builder = em.MessageBuilder.prepareMultipartMixedMessage()..addTextPlain(text, transferEncoding: base64);
    }
    builder
      ..from = [_address(mail.from)]
      ..to = [for (final p in mail.to) _address(p)]
      ..cc = [for (final p in mail.cc) _address(p)]
      ..subject = mail.subject
      ..subjectEncoding = em.HeaderEncoding.B;
    if (mail.inReplyTo case final String id) {
      builder
        ..setHeader('In-Reply-To', id)
        ..setHeader('References', [...mail.references, if (!mail.references.contains(id)) id].join(' '));
    }
    for (final f in mail.files) {
      builder.addBinary(await File(f.path).readAsBytes(), em.MediaType.guessFromFileName(f.name), filename: f.name);
    }
    return builder.buildMimeMessage();
  }

  @override
  Future<void> send(MailAccount account, OutgoingMail mail) async {
    final message = await _build(mail);
    final client = await _smtp(account);
    try {
      await client
          .sendMessage(
            message,
            from: _address(mail.from),
            recipients: [for (final p in [...mail.to, ...mail.cc]) _address(p)],
          )
          .timeout(const Duration(minutes: 5));
    } on em.SmtpException catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      final detail = _firstLine(error.message);
      if (_dropped(detail)) throw MailUnreachable(account.smtpHost, detail);
      throw MailRefused(detail);
    } on Object catch (error) {
      unawaited(client.disconnect().catchError((_) {}));
      throw MailUnreachable(account.smtpHost, _reason(error));
    }
    unawaited(_quit(client));
    unawaited(_keepSent(account, message).catchError((Object error) {
      debugPrint('发出的邮件没有存进已发送：$error');
    }));
  }

  /// 发出的邮件存进「已发送」。多数服务器会自己存一份：先等一会儿，按 Message-ID 查不到才补，
  /// 免得出现两份。
  Future<void> _keepSent(MailAccount account, em.MimeMessage message) async {
    final id = message.getHeaderValue('message-id');
    if (id == null) return;
    await Future<void>.delayed(const Duration(seconds: 3));
    await _run(account, (client) async {
      final sent = (await client.listMailboxes(recursive: true)).where((b) => b.isSent).firstOrNull;
      if (sent == null) return;
      await client.selectMailbox(sent);
      final found = await client.uidSearchMessages(searchCriteria: 'HEADER Message-ID "$id"');
      if (found.matchingSequence?.isNotEmpty ?? false) return;
      await client.appendMessage(message, flags: [em.MessageFlags.seen], targetMailbox: sent);
    });
  }
}

/// 一个邮箱的收信连接：几件事排队做，闲下来 [idle] 之后断开。
class _Connection {
  _Connection(this.sign, this.idle);

  final String sign;
  final Duration idle;

  em.ImapClient? _client;
  Future<void> _tail = Future.value();
  Timer? _timer;
  bool _closed = false;

  Future<T> run<T>(Future<em.ImapClient> Function() open, Future<T> Function(em.ImapClient) work) {
    final done = Completer<T>();
    _tail = _tail.then((_) async {
      _timer?.cancel();
      try {
        final reused = _client;
        if (reused != null) {
          try {
            done.complete(await work(reused));
            return;
          } on MailUnreachable {
            // 闲着的时候被服务器断开了：重连一次。
            _drop();
          }
        }
        done.complete(await work(_client = await open()));
      } on Object catch (error, stack) {
        if (error is MailUnreachable) _drop();
        done.completeError(error, stack);
      } finally {
        if (_closed) {
          _drop();
        } else if (_client != null) {
          _timer = Timer(idle, _drop);
        }
      }
    });
    return done.future;
  }

  void _drop() {
    _timer?.cancel();
    final client = _client;
    _client = null;
    if (client != null) unawaited(client.disconnect().catchError((_) {}));
  }

  /// 不再用了。正在做的那件做完再断。
  void close() {
    _closed = true;
    _tail = _tail.whenComplete(_drop);
  }
}

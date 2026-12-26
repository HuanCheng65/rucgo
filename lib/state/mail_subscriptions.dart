/// 订阅：按发件方归在一起，退订。
library;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mailbox.dart';
import '../net/traffic.dart';
import 'assistant.dart' show assistantClockProvider;
import 'mail.dart';
import 'mailbox.dart';

/// 一个发件方发到一个邮箱的订阅。同一家发到两个邮箱要分别退订，是两行。
@immutable
class MailSender {
  const MailSender({required this.threads, required this.left});

  /// 新的在前，至少一段。
  final List<MailThread> threads;

  /// 已经退订了。
  final bool left;

  MailSummary get latest => threads.first.latest;
  MailPerson get person => latest.from;
  String get key => keyOf(latest);
  bool get unread => threads.any((t) => t.unread);

  /// 用最近一封给的办法：旧的那几封里的地址可能已经失效。
  MailUnsubscribe? get unsubscribe => latest.unsubscribe;

  static String keyOf(MailSummary mail) => '${mail.account} ${mail.from.address.toLowerCase()}';
}

/// 退订以后，对方可能还有几封已经排上的。过了这些天还在发，就是没退掉，重新给「退订」。
const _grace = Duration(days: 10);

/// 收件箱里的订阅，按发件方分，最近来信的在前。参数是只看哪个邮箱。
final mailSendersProvider = Provider.family<List<MailSender>, String?>((ref, account) {
  final view = ref.watch(mailViewProvider(MailPlace(account: account)));
  final prefs = ref.watch(mailPrefsProvider);
  final by = <String, List<MailThread>>{};
  for (final t in view.threads) {
    if (prefs.subscribed(t.latest)) by.putIfAbsent(MailSender.keyOf(t.latest), () => []).add(t);
  }
  return [
    for (final MapEntry(:key, value: threads) in by.entries)
      MailSender(
        threads: threads,
        left: switch (prefs.left[key]) {
          final at? => threads.first.latest.date.isBefore(at.add(_grace)),
          null => false,
        },
      ),
  ];
}, name: 'mailSenders');

/// 退订没成。
class UnsubscribeFailure implements Exception {
  const UnsubscribeFailure([this.status]);

  /// 对方服务器返回的状态码，连不上时为空。
  final int? status;
}

/// 向退订地址发一键退订的请求（RFC 8058）。不带 Cookie；跳去别处的不跟，那多半是要人在网页上点。
final unsubscribePostProvider = Provider<Future<void> Function(Uri link)>(
  (ref) => (link) async {
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(seconds: 20)))
      ..httpClientAdapter = MeteredAdapter(TrafficUse.web);
    try {
      final response = await dio.postUri<void>(
        link,
        data: 'List-Unsubscribe=One-Click',
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.stream,
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) throw UnsubscribeFailure(status);
    } on DioException {
      throw const UnsubscribeFailure();
    } finally {
      dio.close(force: true);
    }
  },
  name: 'unsubscribePost',
);

/// 怎么退：能一键退的先一键，再是发邮件，最后才是网页。
enum UnsubscribeWay {
  post,
  mail,
  web;

  static UnsubscribeWay of(MailUnsubscribe u) => u.oneClick ? post : (u.mail != null ? mail : web);
}

final mailSubscriptionsProvider = Provider<MailSubscriptions>(MailSubscriptions.new, name: 'mailSubscriptions');

class MailSubscriptions {
  MailSubscriptions(this._ref);

  final Ref _ref;

  /// 退订 [mail] 的发件方，网页那种不归这里。没成抛 [UnsubscribeFailure] 或 [MailFailure]。
  Future<void> leave(MailSummary mail) async {
    final u = mail.unsubscribe!;
    switch (UnsubscribeWay.of(u)) {
      case UnsubscribeWay.post:
        await _ref.read(unsubscribePostProvider)(u.link!);
      case UnsubscribeWay.mail:
        await _send(mail, u.mail!);
      case UnsubscribeWay.web:
        throw StateError('要在网页上退订');
    }
    final now = _ref.read(assistantClockProvider)();
    _ref.read(mailPrefsProvider.notifier).change((p) => p.copyWith(left: {...p.left, MailSender.keyOf(mail): now}));
  }

  /// 主题与正文照对方规定的写，没规定的写 unsubscribe。只发给那一个地址：地址里另外带的抄送不理。
  Future<void> _send(MailSummary mail, Uri to) async {
    final desk = _ref.read(mailDeskProvider);
    final account = desk.account(mail.account);
    if (account == null) throw const MailRefused('这个邮箱已经移除');
    final query = {for (final e in _query(to).entries) e.key.toLowerCase(): e.value};
    String word(String name) => switch (query[name]?.trim()) { final v? when v.isNotEmpty => v, _ => 'unsubscribe' };
    await desk.send(
      account,
      OutgoingMail(
        from: MailPerson(account.address),
        to: [MailPerson(unsubscribeAddress(to))],
        subject: word('subject').replaceAll(RegExp(r'[\r\n]+'), ' '),
        text: word('body'),
      ),
    );
  }

  /// `mailto:` 里的加号就是加号，不是空格，不能用 [Uri.queryParameters]。
  static Map<String, String> _query(Uri uri) => {
        for (final part in uri.query.split('&'))
          if (part.indexOf('=') case final i when i > 0)
            part.substring(0, i): Uri.decodeComponent(part.substring(i + 1)),
      };

  /// 不算订阅：这个发件人的邮件回到收件箱里。[on] 为假是反悔。
  void keep(MailPerson person, {bool on = true}) {
    final address = person.address.toLowerCase();
    _ref.read(mailPrefsProvider.notifier).change(
          (p) => p.copyWith(kept: [for (final a in p.kept) if (a != address) a, if (on) address]),
        );
  }
}

/// `mailto:` 里的收件地址，写了几个的只取第一个。
String unsubscribeAddress(Uri mail) => Uri.decodeComponent(mail.path).split(',').first.trim();

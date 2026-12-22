/// 收发邮件的接口与数据。实现见 `enough_mail_client.dart`，测试里换成假的。
library;

import 'package:flutter/foundation.dart';

import 'mail_account.dart';

/// 列表里的一封邮件：信封上的内容，没有正文。
@immutable
class MailSummary {
  const MailSummary({
    required this.account,
    required this.folder,
    required this.uid,
    required this.subject,
    required this.from,
    required this.date,
    this.to = const [],
    this.cc = const [],
    this.replyTo,
    this.messageId,
    this.seen = true,
  });

  factory MailSummary.fromJson(Map<String, dynamic> json) => MailSummary(
        account: json['account'] as String,
        folder: json['folder'] as String,
        uid: json['uid'] as int,
        subject: json['subject'] as String,
        from: MailPerson.fromJson(json['from'] as Map<String, dynamic>),
        date: DateTime.parse(json['date'] as String),
        replyTo: switch (json['replyTo']) {
          final Map<String, dynamic> p => MailPerson.fromJson(p),
          _ => null,
        },
        messageId: json['messageId'] as String?,
      );

  /// [MailAccount.id]。
  final String account;

  /// 所在文件夹的路径，与 [uid] 一起认出一封邮件。
  final String folder;
  final int uid;
  final String subject;
  final MailPerson from;

  /// 发出的时刻，本地时间。
  final DateTime date;
  final List<MailPerson> to;
  final List<MailPerson> cc;

  /// 发件人指定的回复地址，与发件人不同时才有。
  final MailPerson? replyTo;

  /// 邮件头里的 Message-ID，回复时用它接上原来的往来。
  final String? messageId;
  final bool seen;

  /// 认出一封邮件的键。
  String get key => '$account/$folder/$uid';

  Map<String, Object?> toJson() => {
        'account': account,
        'folder': folder,
        'uid': uid,
        'subject': subject,
        'from': from.toJson(),
        'date': date.toIso8601String(),
        'replyTo': ?replyTo?.toJson(),
        'messageId': ?messageId,
      };
}

/// 邮件里的一个附件。[index] 是它在这封邮件里的次序。
@immutable
class MailAttachment {
  const MailAttachment({required this.index, required this.name, this.size});

  final int index;
  final String name;

  /// 字节数，服务器没给为空。
  final int? size;
}

/// 读出来的一封邮件。
@immutable
class MailMessage {
  const MailMessage({required this.summary, required this.text, this.attachments = const [], this.references = const []});

  final MailSummary summary;

  /// 正文，纯文字，一行一段。
  final String text;
  final List<MailAttachment> attachments;

  /// 往来里更早各封的 Message-ID，回复时带上。
  final List<String> references;
}

/// 要发出去的附件：手机上的一个文件。
@immutable
class OutgoingFile {
  const OutgoingFile({required this.path, required this.name, required this.size});

  final String path;
  final String name;
  final int size;
}

/// 要发出去的一封邮件。
@immutable
class OutgoingMail {
  const OutgoingMail({
    required this.from,
    required this.to,
    required this.subject,
    required this.text,
    this.cc = const [],
    this.files = const [],
    this.inReplyTo,
    this.references = const [],
  });

  final MailPerson from;
  final List<MailPerson> to;
  final List<MailPerson> cc;
  final String subject;
  final String text;
  final List<OutgoingFile> files;

  /// 回复的那封的 Message-ID，新邮件为空。
  final String? inReplyTo;
  final List<String> references;
}

/// 收发邮件没做成。
sealed class MailFailure implements Exception {
  const MailFailure();
}

/// 服务器不接受授权码。
class MailAuthFailure extends MailFailure {
  const MailAuthFailure([this.detail = '']);

  /// 服务器的原话。
  final String detail;

  @override
  String toString() => detail.isEmpty ? '授权码不正确' : detail;
}

/// 连不上服务器。
class MailUnreachable extends MailFailure {
  const MailUnreachable(this.host, [this.detail = '']);

  final String host;
  final String detail;

  @override
  String toString() => detail.isEmpty ? host : '$host：$detail';
}

/// 连上了，但服务器没有照办。
class MailRefused extends MailFailure {
  const MailRefused(this.detail);

  /// 服务器的原话。
  final String detail;

  @override
  String toString() => detail;
}

/// 收发邮件。没做成时抛 [MailFailure]。
abstract interface class MailClient {
  /// 收信与发信两个服务器都登录一次，确认地址与授权码能用。
  Future<void> check(MailAccount account);

  /// 能打开的文件夹，收件箱在最前。
  Future<List<MailFolder>> folders(MailAccount account);

  /// [folder] 里的邮件，新的在前，至多 [limit] 封。[since]、[until]（不含）按收到的日期算。
  Future<List<MailSummary>> list(MailAccount account, String folder, {DateTime? since, DateTime? until, int limit});

  /// 让服务器在正文里找 [text]，给出命中的邮件，新的在前。服务器不支持时为空。
  Future<List<MailSummary>> searchText(MailAccount account, String folder, String text,
      {DateTime? since, DateTime? until, int limit});

  Future<MailMessage> read(MailAccount account, MailSummary mail);

  Future<Uint8List> download(MailAccount account, MailSummary mail, MailAttachment attachment);

  Future<void> send(MailAccount account, OutgoingMail mail);
}

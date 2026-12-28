/// 收发邮件的接口与数据。实现见 `enough_mail_client.dart`，测试里换成假的。
library;

import 'package:flutter/foundation.dart';

import 'mail_account.dart';

/// 怎么退订（邮件头的 List-Unsubscribe 与 List-Unsubscribe-Post，RFC 2369、8058）。
class MailUnsubscribe {
  const MailUnsubscribe({this.link, this.oneClick = false, this.mail});

  factory MailUnsubscribe.fromJson(Map<String, dynamic> json) => MailUnsubscribe(
        link: switch (json['link']) { final String u => Uri.tryParse(u), _ => null },
        oneClick: json['oneClick'] == true,
        mail: switch (json['mail']) { final String u => Uri.tryParse(u), _ => null },
      );

  /// 从邮件头读，一条能用的地址都没有时为空。
  static MailUnsubscribe? parse(String? header, String? post) {
    if (header == null) return null;
    Uri? link;
    Uri? mail;
    for (final m in RegExp('<([^<>]+)>').allMatches(header)) {
      // 长地址在邮件头里会折行。
      final uri = Uri.tryParse(m[1]!.replaceAll(RegExp(r'\s'), ''));
      if (uri == null) continue;
      if (uri.isScheme('mailto') && uri.path.contains('@')) mail ??= uri;
      if (uri.host.isEmpty) continue;
      // 有的同时给了 http 与 https 两条，用加密的。
      if (uri.isScheme('https') && !(link?.isScheme('https') ?? false)) link = uri;
      if (uri.isScheme('http')) link ??= uri;
    }
    if (link == null && mail == null) return null;
    return MailUnsubscribe(
      link: link,
      oneClick: (link?.isScheme('https') ?? false) &&
          (post ?? '').replaceAll(RegExp(r'\s'), '').toLowerCase() == 'list-unsubscribe=one-click',
      mail: mail,
    );
  }

  /// 退订的网页。[oneClick] 时向它发一个请求就退了，不用打开。
  final Uri? link;
  final bool oneClick;

  /// 收退订邮件的地址，`mailto:`，可能带着规定的主题与正文。
  final Uri? mail;

  Map<String, dynamic> toJson() => {
        'link': ?link?.toString(),
        if (oneClick) 'oneClick': true,
        'mail': ?mail?.toString(),
      };
}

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
    this.references = const [],
    this.seen = true,
    this.flagged = false,
    this.answered = false,
    this.hasFiles = false,
    this.unsubscribe,
    this.preview = '',
  });

  factory MailSummary.fromJson(Map<String, dynamic> json) => MailSummary(
        account: json['account'] as String,
        folder: json['folder'] as String,
        uid: json['uid'] as int,
        subject: json['subject'] as String,
        from: MailPerson.fromJson(json['from'] as Map<String, dynamic>),
        date: DateTime.parse(json['date'] as String),
        to: _people(json['to']),
        cc: _people(json['cc']),
        replyTo: switch (json['replyTo']) {
          final Map<String, dynamic> p => MailPerson.fromJson(p),
          _ => null,
        },
        messageId: json['messageId'] as String?,
        references: (json['references'] as List?)?.cast<String>() ?? const [],
        // 早先存下的没有写这一项，读过的才会被存。
        seen: json['unseen'] != true,
        flagged: json['flagged'] == true,
        answered: json['answered'] == true,
        hasFiles: json['files'] == true,
        unsubscribe: switch (json['unsubscribe']) {
          final Map<String, dynamic> u => MailUnsubscribe.fromJson(u),
          _ => null,
        },
        preview: json['preview'] as String? ?? '',
      );

  static List<MailPerson> _people(Object? json) => switch (json) {
        final List<dynamic> all => [for (final p in all) MailPerson.fromJson(p as Map<String, dynamic>)],
        _ => const [],
      };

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

  /// 往来里更早各封的 Message-ID，靠它把同一段往来合到一起。只有 [MailClient.browse] 给。
  final List<String> references;
  final bool seen;

  /// 用户加了星标。
  final bool flagged;

  /// 用户回复过这一封。
  final bool answered;

  // 下面几项只有 [MailClient.browse] 给。

  final bool hasFiles;

  /// 发件方给的退订办法，写在邮件头里。没有的不是订阅。
  final MailUnsubscribe? unsubscribe;

  /// 是不是订阅。只认能退订的：邮件列表、标着群发的，也可能是课程通知。
  bool get bulk => unsubscribe != null;

  /// 正文开头的一小段，一行。
  final String preview;

  /// 认出一封邮件的键。
  String get key => '$account/$folder/$uid';

  MailSummary copyWith({bool? seen, bool? flagged, bool? answered, String? preview}) => MailSummary(
        account: account,
        folder: folder,
        uid: uid,
        subject: subject,
        from: from,
        date: date,
        to: to,
        cc: cc,
        replyTo: replyTo,
        messageId: messageId,
        references: references,
        seen: seen ?? this.seen,
        flagged: flagged ?? this.flagged,
        answered: answered ?? this.answered,
        hasFiles: hasFiles,
        unsubscribe: unsubscribe,
        preview: preview ?? this.preview,
      );

  Map<String, Object?> toJson() => {
        'account': account,
        'folder': folder,
        'uid': uid,
        'subject': subject,
        'from': from.toJson(),
        'date': date.toIso8601String(),
        if (to.isNotEmpty) 'to': [for (final p in to) p.toJson()],
        if (cc.isNotEmpty) 'cc': [for (final p in cc) p.toJson()],
        'replyTo': ?replyTo?.toJson(),
        'messageId': ?messageId,
        if (references.isNotEmpty) 'references': references,
        if (!seen) 'unseen': true,
        if (flagged) 'flagged': true,
        if (answered) 'answered': true,
        if (hasFiles) 'files': true,
        'unsubscribe': ?unsubscribe?.toJson(),
        if (preview.isNotEmpty) 'preview': preview,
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
  const MailMessage({
    required this.summary,
    required this.text,
    this.plain,
    this.html,
    this.bcc = const [],
    this.attachments = const [],
    this.references = const [],
  });

  final MailSummary summary;

  /// 正文，纯文字，一行一段。
  final String text;

  /// 发件人写的纯文字正文，空行与断行都在。没有纯文字版本的为空。
  final String? plain;

  /// 有版式的正文（图片、表格、颜色），行内图片已经换成 data 地址。纯文字就说得清的为空。
  final String? html;

  /// 密送。只有自己存的草稿里有。
  final List<MailPerson> bcc;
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
    this.bcc = const [],
    this.files = const [],
    this.inReplyTo,
    this.references = const [],
    this.messageId,
    this.html,
  });

  final MailPerson from;
  final List<MailPerson> to;
  final List<MailPerson> cc;

  /// 密送：照样送到，但不写在邮件里。
  final List<MailPerson> bcc;
  final String subject;
  final String text;

  /// 有版式的一份，与 [text] 一起发，收件人那边挑能显示的。只有转发有版式的信时给。
  final String? html;
  final List<OutgoingFile> files;

  /// 回复的那封的 Message-ID，新邮件为空。
  final String? inReplyTo;
  final List<String> references;

  /// 这封自己的 Message-ID，不给就现生成一个。草稿用固定的，存第二次时认得出上一份。
  final String? messageId;
}

/// 翻一个文件夹得到的一段，新的在前。
typedef MailSlice = ({List<MailSummary> mails, bool more});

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

  /// 用户自己翻 [folder]：比 [list] 多给开头一段正文、有没有附件、是不是订阅，标记总是最新
  /// 的。
  ///
  /// 给了的条件由服务器同时满足：[flagged] 加了星标的，[unseen] 没读过的，[to] 收件人里有这个地址
  /// 的，[since] 从这一天起收到的，[text] 标题、发件人、正文里有这些字的。有没有附件服务器不会查。
  Future<MailSlice> browse(MailAccount account, String folder,
      {int limit, bool flagged, bool unseen, String? to, DateTime? since, String? text});

  /// 改 [uids] 的标记，没给的不动。
  Future<void> mark(MailAccount account, String folder, List<int> uids, {bool? seen, bool? flagged, bool? answered});

  /// 移到 [target]，返回各封在那边的新编号；服务器没说的不在里面。
  Future<Map<int, int>> move(MailAccount account, String folder, List<int> uids, String target);

  /// [folder] 里编号为 [uids] 的几封，标记是最新的。已经不在的没有。
  Future<List<MailSummary>> pick(MailAccount account, String folder, List<int> uids);

  /// [folder] 里 Message-ID 为 [messageId] 的编号。
  Future<List<int>> locate(MailAccount account, String folder, String messageId);

  /// 建一个顶层文件夹 [name]，已经有同名的就是那一个。
  Future<MailFolder> createFolder(MailAccount account, String name);

  /// 从服务器上彻底删掉，找不回来。
  Future<void> erase(MailAccount account, String folder, List<int> uids);

  /// 把草稿存进 [folder]，换掉 [OutgoingMail.messageId] 相同的上一份。[mail] 为空时只删上一份。
  Future<void> keepDraft(MailAccount account, String folder, String messageId, OutgoingMail? mail);

  Future<MailMessage> read(MailAccount account, MailSummary mail);

  Future<Uint8List> download(MailAccount account, MailSummary mail, MailAttachment attachment);

  Future<void> send(MailAccount account, OutgoingMail mail);
}

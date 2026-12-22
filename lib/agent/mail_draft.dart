/// 一封起草中的邮件：Remi 与用户改的是同一份。
///
/// Remi 只能改内容（[revise]），发送只有用户按得到（[send]）：工具里没有发送这一步。按下以后
/// 等 [sendDelay] 秒才真正发出，这期间可以撤销。
library;

import 'dart:async';
import 'dart:convert' show HtmlEscape;
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;

import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_desk.dart';
import '../mail/mailbox.dart' show forwardSubject;
import 'actions.dart';

enum MailDraftState {
  /// 起草中，可以改、可以发。没发成也回到这里，原因在 [MailDraft.failure]。
  editing,

  /// 按了发送，倒数中，可以撤销。
  waiting,
  sending,
  sent,
}

/// 正文里的一段，[start] 到 [end]（不含）。
typedef MailMark = ({int start, int end});

class MailDraft extends CardAction {
  MailDraft({
    required this.id,
    required this.account,
    required this.to,
    required this.subject,
    required this._body,
    required this._deliver,
    this.cc = const [],
    this.bcc = const [],
    this.original,
    this.forward = false,
    this.signature = '',
    this.messageId,
    this.references = const [],
  });

  /// 按下发送后等几秒。
  static const sendDelay = 5;

  final String id;

  /// 从哪个邮箱发（[MailAccount.id]）。
  String account;
  List<MailPerson> to;
  List<MailPerson> cc;
  List<MailPerson> bcc;
  String subject;

  /// 回复或转发的那一封，新邮件为空。
  final MailMessage? original;

  /// 是转发：原信的内容接在正文后面一起发出。
  final bool forward;

  /// 接在正文后面的签名，不算正文：Remi 改写时碰不到，只有签名的也算没写。
  String signature;

  /// 固定的 Message-ID：存到邮箱草稿箱里的几次靠它认出是同一份。只在用户自己的邮箱里写的才有。
  final String? messageId;

  /// 从草稿箱里打开的没有 [original]，用它接上原来的往来。
  final List<String> references;
  final Future<void> Function(MailDraft draft) _deliver;

  final files = <OutgoingFile>[];

  String _body;

  /// 正文，一行一段。
  String get body => _body;

  /// Remi 上次改动的几处，标出来给用户看；用户自己动过就清掉。
  List<MailMark> marks = const [];

  /// Remi 上次改动之前的正文，能撤回那一次改动时才有。
  String? _before;
  bool get canUndo => _before != null;

  /// 每放一张卡加一：只有最新的那张画出整份草稿。
  int version = 0;

  /// 内容每变一次加一。
  int revision = 0;

  /// Remi 上次看到的是第几次的内容。对不上就是用户改过，要先把现在的正文给它看。
  int seen = 0;

  MailDraftState state = MailDraftState.editing;
  int remaining = 0;

  /// 上次没发成的原因。
  Object? failure;
  Timer? _timer;

  /// 改完了一次，由对话在收到卡片时接上：把草稿重记进对话记录。
  void Function()? onSettled;

  /// 离开写信页时调：这一次的改动定下来了。
  void settle() => onSettled?.call();

  bool get isEmpty => _body.trim().isEmpty;

  /// 什么都没填过，离开时不用留。
  bool get untouched => isEmpty && files.isEmpty && (original != null || (to.isEmpty && cc.isEmpty && subject.trim().isEmpty));

  /// 正文加签名。
  String get fullText => signature.trim().isEmpty ? _body : '${_body.trimRight()}\n\n${signature.trim()}';
  bool get editable => state == MailDraftState.editing;

  @override
  bool get busy => state == MailDraftState.sending;

  void _changed() {
    revision++;
    failure = null;
    notifyListeners();
  }

  void _load(MailDraftData data) {
    version = data.version;
    to = data.to;
    cc = data.cc;
    bcc = data.bcc;
    account = data.account;
    signature = data.signature;
    files
      ..clear()
      ..addAll(data.files);
    subject = data.subject;
    _body = data.body;
    if (data.sent) state = MailDraftState.sent;
  }

  /// 用户改了正文。
  void edit(String text) {
    if (!editable || text == _body) return;
    _body = text;
    marks = const [];
    _before = null;
    _changed();
  }

  void setSubject(String text) {
    if (!editable || text == subject) return;
    subject = text;
    _changed();
  }

  void setPeople({List<MailPerson>? to, List<MailPerson>? cc, List<MailPerson>? bcc}) {
    if (!editable ||
        (listEquals(to ?? this.to, this.to) && listEquals(cc ?? this.cc, this.cc) && listEquals(bcc ?? this.bcc, this.bcc))) {
      return;
    }
    this.to = to ?? this.to;
    this.cc = cc ?? this.cc;
    this.bcc = bcc ?? this.bcc;
    _changed();
  }

  /// 换一个邮箱发。
  void setAccount(String id) {
    if (!editable || id == account) return;
    account = id;
    _changed();
  }

  void setSignature(String text) {
    if (!editable || text == signature) return;
    signature = text;
    _changed();
  }

  /// Remi 改了正文：标出改动，留着改之前的，能撤回。从空白起草的不标，也没有可撤回的。
  void revise(String text, {List<MailMark>? changed}) {
    if (!editable) throw StateError('这封邮件已经发送，不能再改');
    if (text == _body) return;
    final before = _body;
    _body = text;
    final fresh = before.trim().isEmpty;
    marks = fresh ? const [] : (changed ?? changedSpans(before, text));
    _before = fresh ? null : before;
    _changed();
  }

  void undoRevision() {
    final before = _before;
    if (before == null || !editable) return;
    _body = before;
    _before = null;
    marks = const [];
    _changed();
  }

  void attach(OutgoingFile file) {
    if (!editable) return;
    files.add(file);
    _changed();
  }

  void detach(OutgoingFile file) {
    if (!editable) return;
    files.remove(file);
    _changed();
  }

  /// 正文提到了附件，但一个也没有加。
  bool get missesFile => files.isEmpty && RegExp('附件|附上|随信附|attach', caseSensitive: false).hasMatch(_body);

  /// 用户按了发送：开始倒数。
  void send() {
    // 转发可以不写正文。
    if (!editable || (isEmpty && !forward) || to.isEmpty) return;
    state = MailDraftState.waiting;
    remaining = sendDelay;
    failure = null;
    marks = const [];
    _before = null;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      remaining--;
      if (remaining > 0) {
        notifyListeners();
        return;
      }
      timer.cancel();
      unawaited(_send());
    });
    notifyListeners();
  }

  /// 倒数时撤销，回到起草。
  void cancelSend() {
    if (state != MailDraftState.waiting) return;
    _timer?.cancel();
    state = MailDraftState.editing;
    notifyListeners();
  }

  Future<void> _send() async {
    state = MailDraftState.sending;
    notifyListeners();
    try {
      await _deliver(this);
    } on Object catch (error) {
      failure = error;
      state = MailDraftState.editing;
      notifyListeners();
      return;
    }
    state = MailDraftState.sent;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.sendMail,
      modelNote: '用户在卡片上按「发送」发出了给 ${to.map((p) => p.label).join('、')} 的邮件「$subject」。',
      done: '用户自己发出了邮件「$subject」',
    ));
  }
}

/// 按句比较改动前后的正文，给出新正文里变了的几处。句子是人读改动的单位：只标几个字反而看不懂
/// 这句改成了什么。
List<MailMark> changedSpans(String before, String after) {
  List<String> cut(String text) => [for (final m in RegExp(r'[^。！？；!?;\n]*[。！？；!?;]+|[^。！？；!?;\n]+|\n').allMatches(text)) m[0]!];
  final a = cut(before);
  final b = cut(after);
  // 最长公共子序列：lengths[i][j] 是 a[i..] 与 b[j..] 的。
  final lengths = List.generate(a.length + 1, (_) => List.filled(b.length + 1, 0));
  for (var i = a.length - 1; i >= 0; i--) {
    for (var j = b.length - 1; j >= 0; j--) {
      lengths[i][j] = a[i] == b[j]
          ? lengths[i + 1][j + 1] + 1
          : (lengths[i + 1][j] >= lengths[i][j + 1] ? lengths[i + 1][j] : lengths[i][j + 1]);
    }
  }
  final marks = <MailMark>[];
  var at = 0;
  var i = 0;
  for (var j = 0; j < b.length; j++) {
    while (i < a.length && a[i] != b[j] && lengths[i + 1][j] >= lengths[i][j + 1]) {
      i++;
    }
    final end = at + b[j].length;
    if (i < a.length && a[i] == b[j]) {
      i++;
    } else if (b[j] != '\n') {
      if (marks.lastOrNull case final last? when last.end == at) {
        marks.last = (start: last.start, end: end);
      } else {
        marks.add((start: at, end: end));
      }
    }
    at = end;
  }
  return marks;
}

/// 一段对话（或写信页）里的几份草稿，按编号认。重开旧对话时，同一份草稿在几问里的卡片还原成
/// 同一个对象。
class MailDrafts {
  MailDrafts(this.desk);

  final MailDesk desk;
  final _drafts = <String, MailDraft>{};

  MailDraft? byId(String id) => _drafts[id];

  /// 新起一份，还没有正文。回复时收件人取对方指定的回复地址，主题接着原来的写。
  MailDraft create({
    required String account,
    MailMessage? original,
    List<MailPerson>? to,
    List<MailPerson> cc = const [],
    String? subject,
    String body = '',
    bool forward = false,
    String signature = '',
    String? messageId,
    List<MailPerson> bcc = const [],
    List<String> references = const [],
  }) {
    final reply = original?.summary;
    final draft = MailDraft(
      id: '${desk.now().microsecondsSinceEpoch}-${_drafts.length}',
      account: account,
      to: to ?? [if (reply != null && !forward) replyTarget(reply)],
      cc: cc,
      bcc: bcc,
      forward: forward,
      signature: signature,
      messageId: messageId,
      references: references,
      subject: subject ??
          switch (reply) {
            null => '',
            final r => forward ? forwardSubject(r.subject) : replySubject(r.subject),
          },
      body: body,
      original: original,
      deliver: _deliver,
    );
    return _drafts[draft.id] = draft;
  }

  /// 照存下的内容还原。同一份草稿存过几次的，取版本最新的那次。
  MailDraft restore(MailDraftData data) {
    final existing = _drafts[data.id];
    if (existing != null && existing.version >= data.version) return existing;
    if (existing != null) return existing.._load(data);
    return _drafts[data.id] = MailDraft(
      id: data.id,
      account: data.account,
      to: data.to,
      cc: data.cc,
      subject: data.subject,
      body: data.body,
      original: data.original,
      forward: data.forward,
      messageId: data.messageId,
      references: data.references,
      deliver: _deliver,
    ).._load(data);
  }

  Future<void> _deliver(MailDraft draft) async {
    final account = desk.account(draft.account);
    if (account == null) throw const MailRefused('这个邮箱已经移除');
    await desk.send(account, await compose(draft));
    // 在原信上记一笔「已回复」，别的客户端也看得到。记不上不算没发成。
    if (draft.original?.summary case final mail? when !draft.forward) {
      unawaited(desk
          .own(mail.account, (a, client) => client.mark(a, mail.folder, [mail.uid], answered: true))
          .onError<MailFailure>((_, _) {}));
    }
  }

  /// 这份草稿此刻发出去是什么样。
  Future<OutgoingMail> compose(MailDraft draft) async {
    String? name;
    try {
      name = await desk.userName?.call();
    } on Object {
      // 名字只是收件人看到的显示名，取不到就只写地址。
      name = null;
    }
    final original = draft.original;
    final forwarded = draft.forward ? original : null;
    return OutgoingMail(
      from: MailPerson(desk.account(draft.account)?.address ?? '', name ?? ''),
      to: draft.to,
      cc: draft.cc,
      bcc: draft.bcc,
      subject: draft.subject,
      text: forwarded == null ? draft.fullText : '${draft.fullText}\n\n${forwardHeader(forwarded.summary)}\n\n${forwarded.text}',
      html: switch (forwarded?.html) {
        final html? => forwardHtml(draft.fullText, forwarded!.summary, html),
        null => null,
      },
      files: [...draft.files],
      inReplyTo: draft.forward ? null : original?.summary.messageId,
      references: [...original?.references ?? draft.references],
      messageId: draft.messageId,
    );
  }
}

/// 转发时写在原信前面的几行。
String forwardHeader(MailSummary mail) => [
      '---------- 转发的邮件 ----------',
      '发件人：${mail.from}',
      '时间：${mail.date.year}年${mail.date.month}月${mail.date.day}日 ${'${mail.date.hour}'.padLeft(2, '0')}:${'${mail.date.minute}'.padLeft(2, '0')}',
      '主题：${mail.subject}',
      if (mail.to.isNotEmpty) '收件人：${mail.to.join('，')}',
    ].join('\n');

/// 转发有版式的信：用户写的在前，原信照原样接在后面。
String forwardHtml(String text, MailSummary mail, String html) {
  String lines(String s) => const HtmlEscape().convert(s).replaceAll('\n', '<br>');
  return '<div>${lines(text)}</div><br><div>${lines(forwardHeader(mail))}</div><br><div>$html</div>';
}

/// 回复发给谁：对方指定了回复地址的用它，名字照发件人的写。
MailPerson replyTarget(MailSummary mail) => switch (mail.replyTo) {
      final p? => MailPerson(p.address, p.name.isEmpty ? mail.from.name : p.name),
      null => mail.from,
    };

/// 回复的主题：已经带着「回复：」「Re:」的不再加。
String replySubject(String subject) =>
    RegExp(r'^\s*(re|回复|答复)\s*[:：]', caseSensitive: false).hasMatch(subject) ? subject : '回复：$subject';

/// 存进对话记录或本机的一份草稿。附件只记在手机上的哪里，文件没了就不带。
class MailDraftData {
  const MailDraftData({
    required this.id,
    required this.version,
    required this.account,
    required this.to,
    required this.cc,
    required this.subject,
    required this.body,
    required this.sent,
    this.original,
    this.bcc = const [],
    this.forward = false,
    this.signature = '',
    this.messageId,
    this.references = const [],
    this.files = const [],
  });

  factory MailDraftData.of(MailDraft draft, {int? version}) => MailDraftData(
        id: draft.id,
        version: version ?? draft.version,
        account: draft.account,
        to: draft.to,
        cc: draft.cc,
        subject: draft.subject,
        body: draft.body,
        sent: draft.state == MailDraftState.sent,
        original: draft.original,
        bcc: draft.bcc,
        forward: draft.forward,
        signature: draft.signature,
        messageId: draft.messageId,
        references: draft.references,
        files: [...draft.files],
      );

  factory MailDraftData.fromJson(Map<String, dynamic> json) {
    List<MailPerson> people(String key) => [for (final p in json[key] as List) MailPerson.fromJson(p as Map<String, dynamic>)];
    return MailDraftData(
      id: json['id'] as String,
      version: json['version'] as int,
      account: json['account'] as String,
      to: people('to'),
      cc: people('cc'),
      subject: json['subject'] as String,
      body: json['body'] as String,
      sent: json['sent'] as bool? ?? false,
      bcc: json['bcc'] == null ? const [] : people('bcc'),
      forward: json['forward'] as bool? ?? false,
      signature: json['signature'] as String? ?? '',
      messageId: json['messageId'] as String?,
      references: (json['references'] as List?)?.cast<String>() ?? const [],
      files: [
        for (final f in json['files'] as List? ?? const [])
          // 选文件时系统给的是临时的一份，可能已经被清掉。
          if (File((f as Map)['path'] as String).existsSync())
            OutgoingFile(path: f['path'] as String, name: f['name'] as String, size: f['size'] as int),
      ],
      original: switch (json['original']) {
        final Map<String, dynamic> o => MailMessage(
            summary: MailSummary.fromJson(o['mail'] as Map<String, dynamic>),
            text: o['text'] as String,
            html: o['html'] as String?,
            references: (o['references'] as List).cast<String>(),
          ),
        _ => null,
      },
    );
  }

  final String id;
  final int version;
  final String account;
  final List<MailPerson> to;
  final List<MailPerson> cc;
  final String subject;
  final String body;
  final bool sent;
  final MailMessage? original;
  final List<MailPerson> bcc;
  final bool forward;
  final String signature;
  final String? messageId;
  final List<String> references;
  final List<OutgoingFile> files;

  Map<String, Object?> toJson() => {
        'id': id,
        'version': version,
        'account': account,
        'to': [for (final p in to) p.toJson()],
        'cc': [for (final p in cc) p.toJson()],
        'subject': subject,
        'body': body,
        if (sent) 'sent': true,
        if (bcc.isNotEmpty) 'bcc': [for (final p in bcc) p.toJson()],
        if (forward) 'forward': true,
        if (signature.isNotEmpty) 'signature': signature,
        'messageId': ?messageId,
        if (references.isNotEmpty) 'references': references,
        if (files.isNotEmpty) 'files': [for (final f in files) {'path': f.path, 'name': f.name, 'size': f.size}],
        if (original case final MailMessage o)
          'original': {'mail': o.summary.toJson(), 'text': o.text, 'html': ?o.html, 'references': o.references},
      };
}

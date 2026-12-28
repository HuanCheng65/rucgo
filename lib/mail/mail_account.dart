/// 用户接进来的邮箱：地址、授权码、服务器，以及允许 Remi 查看的范围。
library;

import 'package:flutter/foundation.dart';

/// 哪一家的邮箱。决定默认名称、图标、服务器地址与去哪里取授权码。
enum MailKind {
  /// 学校邮箱，网易企业邮箱托管。
  ruc(domain: 'ruc.edu.cn', imapHost: 'imaphz.qiye.163.com', smtpHost: 'smtphz.qiye.163.com', console: 'https://mail.ruc.edu.cn'),
  qq(domain: 'qq.com', imapHost: 'imap.qq.com', smtpHost: 'smtp.qq.com', console: 'https://mail.qq.com'),
  netease163(domain: '163.com', imapHost: 'imap.163.com', smtpHost: 'smtp.163.com', console: 'https://mail.163.com'),

  /// 其他：地址与服务器都由用户填。
  other;

  const MailKind({this.domain, this.imapHost, this.smtpHost, this.console});

  /// 地址 @ 后面的部分，用户只填前半段；其他邮箱为空。
  final String? domain;
  final String? imapHost;
  final String? smtpHost;

  /// 网页版地址，在里面生成授权码。
  final String? console;
}

/// 几家常见邮箱的收发服务器，名字不是 imap.、smtp. 加域名的那些。地址都是各家写在帮助里的。
const _hostsByDomain = {
  'foxmail.com': (imap: 'imap.qq.com', smtp: 'smtp.qq.com'),
  'outlook.com': (imap: 'outlook.office365.com', smtp: 'smtp-mail.outlook.com'),
  'hotmail.com': (imap: 'outlook.office365.com', smtp: 'smtp-mail.outlook.com'),
  'icloud.com': (imap: 'imap.mail.me.com', smtp: 'smtp.mail.me.com'),
  'me.com': (imap: 'imap.mail.me.com', smtp: 'smtp.mail.me.com'),
  'yahoo.com': (imap: 'imap.mail.yahoo.com', smtp: 'smtp.mail.yahoo.com'),
};

/// [address] 多半用哪两个服务器，填地址时先替用户写上。域名还没填完为空。
///
/// 不在表里的按最常见的叫法猜（126.com、gmail.com 都是这样）；猜错了连接时会报连不上，用户再改。
({String imap, String smtp})? guessMailHosts(String address) {
  final domain = RegExp(r'^[^@\s]+@([^@\s]+\.[a-z]{2,})$').firstMatch(address.trim().toLowerCase())?.group(1);
  if (domain == null) return null;
  for (final k in MailKind.values) {
    if (k.domain == domain) return (imap: k.imapHost!, smtp: k.smtpHost!);
  }
  return _hostsByDomain[domain] ?? (imap: 'imap.$domain', smtp: 'smtp.$domain');
}

/// 允许 Remi 往前看多久的邮件。
enum MailRange {
  month,
  quarter,
  year,
  all;

  /// 最早看到哪一天；不限为空。
  DateTime? since(DateTime now) => switch (this) {
        month => DateTime(now.year, now.month - 1, now.day),
        quarter => DateTime(now.year, now.month - 3, now.day),
        year => DateTime(now.year - 1, now.month, now.day),
        all => null,
      };
}

/// 文件夹的用途。各家的叫法不同（「已发送」「Sent Messages」），按用途认才能几个邮箱放在一起看。
enum MailRole {
  inbox,
  drafts,
  sent,
  junk,
  trash,

  /// 用户自己建的、与没有固定用途的。
  other;

  /// 服务器没标用途时按名字猜。
  static MailRole guess(String path, String name) {
    if (path.toUpperCase() == 'INBOX') return inbox;
    final n = name.trim().toLowerCase();
    return switch (n) {
      '草稿' || '草稿箱' || 'drafts' || 'draft' => drafts,
      '已发送' || '已发送邮件' || '发件箱' || 'sent' || 'sent messages' || 'sent items' || 'sent mail' => sent,
      '垃圾邮件' || '垃圾箱' || 'junk' || 'junk e-mail' || 'spam' => junk,
      '已删除' || '已删除邮件' || 'trash' || 'deleted messages' || 'deleted items' => trash,
      _ => other,
    };
  }
}

/// 邮箱里的一个文件夹。[path] 是服务器上的完整路径，[name] 是显示名。
@immutable
class MailFolder {
  const MailFolder({required this.path, required this.name, this.role = MailRole.other});

  factory MailFolder.fromJson(Map<String, dynamic> json) => MailFolder(
        path: json['path'] as String,
        name: json['name'] as String,
        role: MailRole.values.asNameMap()[json['role']] ?? MailRole.guess(json['path'] as String, json['name'] as String),
      );

  static const inbox = MailFolder(path: 'INBOX', name: 'INBOX', role: MailRole.inbox);

  final String path;
  final String name;
  final MailRole role;

  bool get isInbox => path.toUpperCase() == 'INBOX';

  /// 放归档邮件的那个。各家叫法不同，按名字认。
  bool get isArchive =>
      role == MailRole.other && const {'归档', '已归档', '归档邮件', 'archive', 'archives'}.contains(name.trim().toLowerCase());

  Map<String, Object?> toJson() => {'path': path, 'name': name, if (role != MailRole.other) 'role': role.name};

  @override
  bool operator ==(Object other) => other is MailFolder && other.path == path;

  @override
  int get hashCode => path.hashCode;
}

/// 一个邮件地址，[name] 是显示名，没有为空字符串。
@immutable
class MailPerson {
  const MailPerson(this.address, [this.name = '']);

  factory MailPerson.fromJson(Map<String, dynamic> json) =>
      MailPerson(json['address'] as String, json['name'] as String? ?? '');

  final String address;
  final String name;

  /// 界面上叫什么：有名字写名字，没有写地址。
  String get label => name.isEmpty ? address : name;

  /// 是不是同一个人：只比地址，不分大小写。
  bool same(String other) => address.toLowerCase() == other.trim().toLowerCase();

  Map<String, Object?> toJson() => {'address': address, if (name.isNotEmpty) 'name': name};

  @override
  bool operator ==(Object other) => other is MailPerson && same(other.address);

  @override
  int get hashCode => address.toLowerCase().hashCode;

  @override
  String toString() => name.isEmpty ? address : '$name <$address>';
}

final _address = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

/// 把用户填的几个地址读成收件人，[known] 里有的保留名字。有一个不完整就为空。
List<MailPerson>? parseMailPeople(String text, List<MailPerson> known) {
  final people = <MailPerson>[];
  for (final part in text.split(RegExp(r'[\s,，;；、]+'))) {
    if (part.isEmpty) continue;
    if (!_address.hasMatch(part)) return null;
    final person = known.where((p) => p.same(part)).firstOrNull ?? MailPerson(part);
    if (!people.contains(person)) people.add(person);
  }
  return people;
}

/// 用户的一个邮箱。授权码是凭据，整份只放进安全存储。
@immutable
class MailAccount {
  const MailAccount({
    required this.id,
    required this.kind,
    required this.address,
    required this.code,
    required this.imapHost,
    required this.smtpHost,
    this.name = '',
    this.folders = const [MailFolder.inbox],
    this.range = MailRange.quarter,
    this.blocked = const [],
    this.remi = true,
    this.expired = false,
  });

  factory MailAccount.fromJson(Map<String, dynamic> json) => MailAccount(
        id: json['id'] as String,
        kind: MailKind.values.byName(json['kind'] as String),
        address: json['address'] as String,
        code: json['code'] as String,
        imapHost: json['imap'] as String,
        smtpHost: json['smtp'] as String,
        name: json['name'] as String? ?? '',
        folders: [for (final f in json['folders'] as List) MailFolder.fromJson(f as Map<String, dynamic>)],
        range: MailRange.values.byName(json['range'] as String),
        blocked: [for (final p in json['blocked'] as List) MailPerson.fromJson(p as Map<String, dynamic>)],
        remi: json['remi'] as bool? ?? true,
        expired: json['expired'] as bool? ?? false,
      );

  final String id;
  final MailKind kind;
  final String address;

  /// 客户端授权码（有的邮箱叫应用专用密码）。
  final String code;
  final String imapHost;
  final String smtpHost;

  /// 用户起的名称，没起为空：界面按 [kind] 给默认名。
  final String name;

  /// Remi 能不能查看这个邮箱。下面三项是能查看时的范围。
  final bool remi;

  /// Remi 能查看的文件夹。
  final List<MailFolder> folders;
  final MailRange range;

  /// Remi 不查看的发件人。
  final List<MailPerson> blocked;

  /// 服务器上次拒绝了授权码：要用户更新，更新前不再连接。
  final bool expired;

  bool blocks(MailPerson sender) => blocked.any((p) => p.same(sender.address));

  MailAccount copyWith({
    String? code,
    String? name,
    List<MailFolder>? folders,
    MailRange? range,
    List<MailPerson>? blocked,
    bool? remi,
    bool? expired,
  }) =>
      MailAccount(
        id: id,
        kind: kind,
        address: address,
        code: code ?? this.code,
        imapHost: imapHost,
        smtpHost: smtpHost,
        name: name ?? this.name,
        folders: folders ?? this.folders,
        range: range ?? this.range,
        blocked: blocked ?? this.blocked,
        remi: remi ?? this.remi,
        expired: expired ?? this.expired,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'address': address,
        'code': code,
        'imap': imapHost,
        'smtp': smtpHost,
        if (name.isNotEmpty) 'name': name,
        'folders': [for (final f in folders) f.toJson()],
        'range': range.name,
        'blocked': [for (final p in blocked) p.toJson()],
        if (!remi) 'remi': false,
        if (expired) 'expired': true,
      };
}

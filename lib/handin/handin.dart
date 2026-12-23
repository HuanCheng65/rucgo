/// 要交的材料：交哪些文件、怎么命名、发给谁、什么时候截止，以及交过几次。
///
/// 一门课的作业、不属于哪门课的报名表都是它。提交页照着要求画：要求里没提的就没有。
/// 待办与邮箱不知道有它，它依赖它们：截止的写法与待办共用，提交走邮箱的发送。
library;

import '../agenda/agenda.dart';
import '../mail/mail_account.dart' show MailPerson;
import '../mail/mail_client.dart' show OutgoingFile;

/// 要交的一个文件。
class HandinSlot {
  const HandinSlot({required this.name, this.formats = const [], this.rename});

  /// 叫什么：论文、讲稿、报名表。
  final String name;

  /// 收哪几种格式，大写的扩展名（PDF、DOCX）。没有要求是空的。
  final List<String> formats;

  /// 文件名怎么写，不带扩展名，要填的写在花括号里：`{班级}-{学号}-{姓名}`。没有要求为空，
  /// 照原来的名字交。
  final String? rename;

  bool accepts(HandinFile file) => formats.isEmpty || formats.contains(file.format);
}

/// 要求是什么，从原文里读出来的。
class HandinNeed {
  const HandinNeed({
    this.to = const [],
    this.cc = const [],
    this.slots = const [],
    this.subject,
    this.body,
    this.asks = const [],
  });

  final List<MailPerson> to;
  final List<MailPerson> cc;
  final List<HandinSlot> slots;

  /// 主题与正文，写法同 [HandinSlot.rename]。原文没有要求为空，由 [Handin] 拟一份。
  final String? subject;
  final String? body;

  /// 邮件里还要写明的信息，如手机号。
  final List<String> asks;
}

/// 选好的一个文件。
class HandinFile {
  const HandinFile({required this.path, required this.name, required this.size, this.rename});

  final String path;

  /// 选的时候叫什么。
  final String name;
  final int size;

  /// 用户自己改的名字，带扩展名。没改过为空，按要求命名。
  final String? rename;

  /// 大写的扩展名，没有扩展名是空的。
  String get format => extensionOf(name).toUpperCase();
}

/// 用户在提交页上填到哪里了。
class HandinFill {
  const HandinFill({
    this.values = const {},
    this.files = const {},
    this.extra = const [],
    this.to,
    this.cc,
    this.subject,
    this.body,
    this.account,
  });

  /// 要填的各项。
  final Map<String, String> values;

  /// 第几个文件选了哪个。
  final Map<int, HandinFile> files;

  /// 要求之外另加的。
  final List<HandinFile> extra;

  /// 下面几项没改过为空，照要求来。
  final List<MailPerson>? to;
  final List<MailPerson>? cc;
  final String? subject;
  final String? body;

  /// 从哪个邮箱发。没选过为空。
  final String? account;

  HandinFill copyWith({
    Map<String, String>? values,
    Map<int, HandinFile>? files,
    List<HandinFile>? extra,
    List<MailPerson>? to,
    List<MailPerson>? cc,
    String? subject,
    String? body,
    String? account,
  }) =>
      HandinFill(
        values: values ?? this.values,
        files: files ?? this.files,
        extra: extra ?? this.extra,
        to: to ?? this.to,
        cc: cc ?? this.cc,
        subject: subject ?? this.subject,
        body: body ?? this.body,
        account: account ?? this.account,
      );
}

/// 交过的一次。
class HandinRecord {
  const HandinRecord({
    required this.at,
    required this.account,
    required this.to,
    required this.subject,
    this.cc = const [],
    this.files = const [],
  });

  final DateTime at;
  final String account;
  final List<MailPerson> to;
  final List<MailPerson> cc;
  final String subject;
  final List<({String name, int size})> files;
}

/// 一件要交的，不可变。
class Handin {
  const Handin({
    required this.id,
    required this.title,
    required this.need,
    this.course,
    this.due,
    this.origin,
    this.fill = const HandinFill(),
    this.records = const [],
  });

  final String id;
  final String title;

  /// 哪门课的。报名表这类不属于哪门课，为空。
  final AgendaLink? course;
  final TodoDue? due;
  final HandinNeed need;

  /// 原文与它的来处。
  final TodoOrigin? origin;
  final HandinFill fill;

  /// 从早到晚。
  final List<HandinRecord> records;

  bool get done => records.isNotEmpty;

  Handin copyWith({TodoDue? Function()? due, HandinFill? fill, List<HandinRecord>? records}) => Handin(
        id: id,
        title: title,
        course: course,
        due: due == null ? this.due : due(),
        need: need,
        origin: origin,
        fill: fill ?? this.fill,
        records: records ?? this.records,
      );
}

/// 用户本人的学号与姓名，要求里的 `{学号}` `{姓名}` 用它填，不用问。
typedef HandinMe = ({String code, String name});

/// 一件要交的此刻拟成的样子：文件叫什么、邮件写什么、还差什么。
class HandinDraft {
  HandinDraft(this.handin, {required this.me, Map<String, String> remembered = const {}})
      : _values = {...remembered, ...handin.fill.values};

  final Handin handin;

  /// 取不到时为空，学号与姓名改由用户填。
  final HandinMe? me;
  final Map<String, String> _values;

  HandinNeed get _need => handin.need;
  HandinFill get _fill => handin.fill;

  /// 文件名统一有要求时，主题没说就跟文件名一样：老师多半按它归档。
  String get _subject =>
      _need.subject ??
      (_need.slots.length == 1 ? _need.slots.single.rename : null) ??
      [?handin.course?.title, handin.title, '{姓名}'].join(' ');

  String get _body {
    final asks = [for (final a in _need.asks) if (!(_need.body ?? '').contains('{$a}')) '$a：{$a}'];
    final text = _need.body ??
        '老师好：\n\n${switch (handin.course) {
          final c? => '附件是我的《${c.title}》${handin.title}，请查收。',
          null => '${handin.title}的材料见附件，请查收。',
        }}';
    return [
      text,
      if (asks.isNotEmpty) '\n${asks.join('\n')}',
      if (!text.contains('{姓名}')) '\n{姓名}',
    ].join('\n');
  }

  static final _blank = RegExp(r'\{([^{}]+)\}');

  static Iterable<String> _blanksIn(String? template) =>
      template == null ? const [] : [for (final m in _blank.allMatches(template)) m[1]!];

  Map<String, String> get _known => switch (me) {
        final me? => {'学号': me.code, '姓名': me.name},
        null => const {},
      };

  /// 要用户填的各项，依出现的次序。
  late final List<String> blanks = {
    for (final s in _need.slots) ..._blanksIn(s.rename),
    ..._blanksIn(_subject),
    ..._blanksIn(_body),
  }.where((b) => !_known.containsKey(b)).toList();

  /// 填了什么，没填是空的。
  String value(String blank) => _values[blank] ?? '';

  /// 填好花括号里的。还没填的写它的名字，看得出那里缺什么。
  String _write(String template) => template.replaceAllMapped(_blank, (m) {
        final text = (_known[m[1]!] ?? value(m[1]!)).trim();
        return text.isEmpty ? m[1]! : text;
      });

  String get subject => _fill.subject ?? _write(_subject);
  String get body => _fill.body ?? _write(_body);
  List<MailPerson> get to => _fill.to ?? _need.to;
  List<MailPerson> get cc => _fill.cc ?? _need.cc;

  /// 第 [i] 个文件交上去叫什么。扩展名总是照原来的：换个名字改不了格式。
  String nameOf(int i, HandinFile file) {
    if (file.rename case final name?) return name;
    final rule = _need.slots[i].rename;
    if (rule == null) return file.name;
    final ext = extensionOf(file.name);
    final name = safeFileName(_write(rule));
    return ext.isEmpty ? name : '$name.$ext';
  }

  /// 要交上去的，名字已经改好。
  List<OutgoingFile> get files => [
        for (final i in _fill.files.keys.toList()..sort())
          if (_fill.files[i] case final f?) OutgoingFile(path: f.path, name: nameOf(i, f), size: f.size),
        for (final f in _fill.extra) OutgoingFile(path: f.path, name: f.rename ?? f.name, size: f.size),
      ];

  /// 还没填、又用得上的几项。主题或正文自己改过的，里面的不再算。
  List<String> get missingValues {
    final used = {
      for (final s in _need.slots) ..._blanksIn(s.rename),
      if (_fill.subject == null) ..._blanksIn(_subject),
      if (_fill.body == null) ..._blanksIn(_body),
    };
    return [for (final b in blanks) if (used.contains(b) && value(b).trim().isEmpty) b];
  }

  /// 还没选的文件。
  List<HandinSlot> get missingFiles =>
      [for (final (i, s) in _need.slots.indexed) if (!_fill.files.containsKey(i)) s];

  bool get formatsOk => _need.slots.indexed.every((e) => switch (_fill.files[e.$1]) {
        final f? => e.$2.accepts(f),
        null => true,
      });

  bool get complete => to.isNotEmpty && missingValues.isEmpty && missingFiles.isEmpty;
}

/// 换一件事还是同样的内容，填过一次就记得。
const _personal = {'班级', '专业', '学院', '年级', '手机号', '手机', '电话', '联系电话', '联系方式'};

/// 从以前填过的里取 [handin] 用得上的：个人信息各处通用，组号只在同一门课里通用。
Map<String, String> rememberedFor(Handin handin, Iterable<Handin> all) => {
      for (final h in all)
        if (h.id != handin.id)
          for (final MapEntry(:key, :value) in h.fill.values.entries)
            if (value.trim().isNotEmpty &&
                (_personal.contains(key) || (key == '组号' && h.course != null && h.course == handin.course)))
              key: value,
    };

/// 扩展名，小写，不带点。没有为空。
String extensionOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 || i == name.length - 1 ? '' : name.substring(i + 1).toLowerCase();
}

/// 去掉文件名里不能有的字符。
String safeFileName(String name) => name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]+'), '-').trim();

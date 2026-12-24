/// 图书馆书目系统（opac.ruc.edu.cn，图星 libsp）的数据：书目、馆藏、在借与历史。
library;

import '../json.dart';

/// 检索的校区，编号是接口里的 campusId。
enum LibraryCampus {
  zhongguancun(1, '中关村校区'),
  tongzhou(2, '通州校区'),
  suzhou(3, '苏州校区');

  const LibraryCampus(this.id, this.prefix);

  final int id;

  /// 馆藏地开头写的校区，如「苏州校区-中文图书区」。
  final String prefix;
}

/// 一种书。
class LibraryBook {
  const LibraryBook({
    required this.recordId,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.publisher = '',
    this.year = '',
    this.isbn = '',
    this.pages = '',
    this.price = '',
    this.subject = '',
    this.classNo = '',
    this.summary,
    this.rawTitle = '',
  });

  /// 书目编号。
  final String recordId;
  final String title;

  /// 副题名、版次，没有就是空的。
  final String subtitle;
  final String author;
  final String publisher;
  final String year;
  final String isbn;
  final String pages;

  /// 定价，只有数字。
  final String price;
  final String subject;
  final String classNo;
  final String? summary;

  /// 书目里的原样，查目录要用它。
  final String rawTitle;

  /// 题名连同副题名：同名的书靠版次才分得开。
  String get fullTitle => subtitle.isEmpty ? title : '$title：$subtitle';

  /// ISBN 去掉横线，查豆瓣用。
  String get plainIsbn => isbn.replaceAll(RegExp('[^0-9Xx]'), '');

  @override
  bool operator ==(Object other) =>
      other is LibraryBook && other.recordId == recordId && other.title == title && other.isbn == isbn;

  @override
  int get hashCode => Object.hash(recordId, title, isbn);

  /// 检索结果里的一条。
  factory LibraryBook.fromSearch(Map<String, dynamic> row) {
    final raw = _text(row['title']);
    final (title, subtitle) = splitTitle(raw);
    return LibraryBook(
      recordId: _id(row['recordId'], '检索结果'),
      title: title,
      subtitle: subtitle,
      author: cleanAuthor(_text(row['author'])),
      publisher: _trimMarks(_text(row['publisher'])),
      // 丛书、多卷书写成「2007-」。
      year: RegExp(r'\d{4}').firstMatch(_text(row['publishYear']))?.group(0) ?? '',
      isbn: _text(row['isbn']),
      pages: _pages(_text(row['bookPage'])),
      price: _text(row['price']),
      subject: _text(row['subjectWord']),
      classNo: switch (row['chiClassNo']) { [final Object? first, ...] => _text(first), _ => '' },
      summary: usefulSummary(_text(row['adstract'])),
      rawTitle: raw,
    );
  }

  /// 书目详情，从在借的一本点进来时用：借阅记录里没有出版年、ISBN 这些。[known] 是借阅
  /// 记录里写着的。
  ///
  /// 详情是「说明：取值」的一列，取值里带网页链接的标记；中文书和外文书的说明写法不一样。
  factory LibraryBook.fromDetail(LibraryBook known, Map<String, dynamic> detail) {
    final fields = <String, String>{};
    for (final row in switch (detail['bean2List']) { final List<dynamic> rows => rows, _ => const <dynamic>[] }) {
      final json = asJsonObject(row);
      fields.putIfAbsent(_text(json['description']), () => _text(json['fieldVal']).replaceAll(RegExp('<[^>]*>'), ''));
    }
    String field(List<String> names) => names.map((n) => fields[n]).nonNulls.firstOrNull?.trim() ?? '';
    final issued = field(['出版发行项']);
    final isbnAndPrice = field(['ISBN及定价', 'ISBN']);
    return LibraryBook(
      recordId: known.recordId,
      title: known.title,
      subtitle: known.subtitle,
      author: known.author,
      publisher: known.publisher,
      year: RegExp(r'(?:19|20)\d{2}').allMatches(issued).lastOrNull?.group(0) ?? known.year,
      isbn: RegExp(r'[\d-]{9,16}[\dXx]').firstMatch(isbnAndPrice)?.group(0) ?? '',
      pages: _pages(field(['载体形态项']).split(RegExp('[:;：；]')).first),
      price: RegExp(r'CNY\s*([\d.]+)').firstMatch(isbnAndPrice)?.group(1) ?? '',
      subject: field(['学科主题', '论题主题']).split(RegExp('[,，]')).first.trim(),
      classNo: field(['中图法分类号']),
      summary: usefulSummary(field(['提要文摘附注', '摘要附注'])),
      rawTitle: known.rawTitle,
    );
  }
}

final _han = RegExp(r'[\u4e00-\u9fff]');

/// 把书目里的题名拆成题名与副题名。
///
/// 「置身事内:中国政府与经济发展」照冒号拆。冒号后跟着等号的是外文题名，后面紧接着才是
/// 副题名或版次，中间没有分隔：「刑法学:= Criminal law第7版」。外文题名不要，从第一个汉字
/// 起算；副题名后面还跟着外文副题名的，在句点那里截断。外文书的版次写在斜线后面。
(String title, String subtitle) splitTitle(String raw) {
  final text = raw.trim();
  final at = text.indexOf(RegExp('[:：]'));
  if (at < 0) {
    final edition = text.indexOf(' / ');
    if (edition < 0) return (_trimMarks(text), '');
    return (_trimMarks(text.substring(0, edition)), text.substring(edition + 3).replaceFirst(RegExp(r'\.$'), ''));
  }
  final title = _trimMarks(text.substring(0, at));
  var rest = text.substring(at + 1).trim();
  if (rest.startsWith('=')) {
    final han = _han.firstMatch(rest)?.start;
    if (han == null) return (title, '');
    rest = rest.substring(han);
    rest = rest.split(RegExp(r'\.(?=\s*[A-Za-z])')).first;
  }
  return (title, _trimMarks(rest));
}

String _trimMarks(String text) => text.replaceAll(RegExp(r'^[\s\[,，;；:：/]+|[\s\],，;；:：/]+$'), '');

/// 「425页」写成「425 页」。
String _pages(String raw) => _trimMarks(raw).replaceAllMapped(RegExp(r'(\d)\s*页'), (m) => '${m[1]} 页');

/// 责任者：几位之间用逗号，名字后面的「著」去掉，「译」「主编」留着。
String cleanAuthor(String raw) => [
      for (final part in raw.split(RegExp('[;；]')))
        if (part.trim() case final name when name.isNotEmpty) name.replaceAll(RegExp(r'(?<=.)著(?=\s*[,，]|$)'), ''),
    ].join('，').replaceAll(RegExp(r'[\s.]+$'), '');

/// 简介。书目里这一栏有时只写着「有书目和索引」「2015主编: 某某」，那不是简介。
String? usefulSummary(String raw) {
  final text = raw.trim();
  // 外文书的这一栏有时只剩一个字母。
  if (text.length < 8 || (text.length < 60 && RegExp('索引|书目|参考文献|主编[:：]|bibliograph', caseSensitive: false).hasMatch(text))) {
    return null;
  }
  return text;
}

/// 检索的一页。
class LibraryFound {
  const LibraryFound({required this.books, required this.next});

  final List<LibraryBook> books;

  /// 往后接着取第几页，没有了是 null。
  final int? next;
}

/// 一册书此刻怎么样。
enum CopyState {
  /// 在架、能借走。
  available,

  /// 在架，只能在馆里看（库本）。
  reference,

  /// 借出了，[LibraryCopy.due] 是应还日期。
  lent,

  /// 别的：在预约书架上、运送途中。照系统的原话写。
  other,
}

/// 馆藏里的一册。
class LibraryCopy {
  const LibraryCopy({
    required this.campus,
    required this.area,
    required this.shelf,
    required this.callNo,
    required this.state,
    this.barcode = '',
    this.due,
    this.status = '',
  });

  /// 哪个校区，如「中关村校区」。没写就是空的。
  final String campus;

  /// 馆藏地，如「中文图书区」。
  final String area;

  /// 架位，如「二层中文图书4区20排10架」。不是每个馆藏地都写。
  final String shelf;
  final String callNo;
  final String barcode;
  final CopyState state;
  final DateTime? due;

  /// 系统写的状态。
  final String status;

  /// 流通属性里「只能在馆里看」的编号（2026-12-24 抽查 460 册，库本、特藏都是它）。
  static const _referenceOnly = '5';

  factory LibraryCopy.fromJson(Map<String, dynamic> row) {
    final status = _text(row['processType']);
    final due = libraryDate(status);
    // 借走的有时把当前位置写成「已借出」，那时看它本来放在哪儿。
    final current = _text(row['curLocationName']);
    final place = current.isEmpty || current.endsWith('已借出') ? _text(row['locationName']) : current;
    final cut = place.indexOf('-');
    return LibraryCopy(
      campus: cut < 0 ? '' : place.substring(0, cut),
      area: place.substring(cut + 1),
      shelf: _text(row['shelfNo']),
      callNo: _text(row['callNo']),
      barcode: _text(row['barcode']),
      state: due != null
          ? CopyState.lent
          : status != '在架'
              ? CopyState.other
              : _text(row['circAttr']) == _referenceOnly
                  ? CopyState.reference
                  : CopyState.available,
      due: due,
      status: status,
    );
  }
}

/// 在借的一本，或借阅历史里的一条。
class LibraryLoan {
  const LibraryLoan({
    required this.loanId,
    required this.recordId,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.publisher = '',
    this.callNo = '',
    this.barcode = '',
    this.borrowed,
    this.due,
    this.returned,
    this.renewals = 0,
    this.rawTitle = '',
  });

  final String loanId;
  final String recordId;
  final String title;
  final String subtitle;
  final String author;
  final String publisher;
  final String callNo;
  final String barcode;

  /// 哪天借的、应还、还的，都只到天。
  final DateTime? borrowed;
  final DateTime? due;
  final DateTime? returned;

  /// 续借过几次。每本只能续借一次。
  final int renewals;
  final String rawTitle;

  bool get renewed => renewals > 0;

  /// 还有几天到期：当天是 0，逾期是负的。
  int daysLeft(DateTime now) =>
      DateTime.utc(due!.year, due!.month, due!.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;

  /// 还能续借：没续借过、没逾期。有没有人预约要提交了才知道。
  bool canRenew(DateTime now) => !renewed && due != null && daysLeft(now) >= 0;

  /// 今天续借的话延到哪天：从今天起重新算一个借期。借期是当初应还与借出之差（普通书 56 天，
  /// 新书 14 天）；没写借出日期就算不出。
  DateTime? renewedUntil(DateTime now) => switch ((borrowed, due)) {
        (final from?, final to?) when !renewed && to.isAfter(from) =>
          DateTime(now.year, now.month, now.day + (to.difference(from).inHours / 24).round()),
        _ => null,
      };

  LibraryBook get book => LibraryBook(
        recordId: recordId,
        title: title,
        subtitle: subtitle,
        author: author,
        publisher: publisher,
        rawTitle: rawTitle,
      );

  /// 键名取自网页前端（2026-12-24）：手上没有借着书的账号，还没对过真实的一条。
  factory LibraryLoan.fromJson(Map<String, dynamic> row) {
    final raw = _text(row['title']);
    final (title, subtitle) = splitTitle(raw);
    return LibraryLoan(
      loanId: _text(row['loanId']),
      recordId: _text(row['recordId']),
      title: title,
      subtitle: subtitle,
      author: cleanAuthor(_text(row['author'])),
      publisher: _trimMarks(_text(row['publisher'])),
      callNo: _text(row['callNo']),
      barcode: _text(row['barcode']),
      borrowed: libraryDate(row['loanDate'] ?? row['lendDate']),
      due: libraryDate(row['normReturnDate']),
      returned: libraryDate(row['returnDate']),
      renewals: int.tryParse(_text(row['renewTimes'])) ?? 0,
      rawTitle: raw,
    );
  }

  Map<String, Object?> toJson() => {
        'loanId': loanId,
        'recordId': recordId,
        'title': rawTitle,
        'author': author,
        'publisher': publisher,
        'callNo': callNo,
        'barcode': barcode,
        'loanDate': borrowed?.toIso8601String(),
        'normReturnDate': due?.toIso8601String(),
        'returnDate': returned?.toIso8601String(),
        'renewTimes': renewals,
      };
}

/// 在借的全部，应还早的在前。
class LibraryLoans {
  const LibraryLoans({required this.loans, required this.remaining});

  final List<LibraryLoan> loans;

  /// 还能借几本；接口没说就是 null。
  final int? remaining;
}

/// 借阅历史的一页。
class LibraryReturned {
  const LibraryReturned({required this.loans, required this.total});

  final List<LibraryLoan> loans;
  final int total;
}

/// 目录与另一份简介，来自书目系统接的外部书目库。多半的旧书没有。
class LibraryBookNotes {
  const LibraryBookNotes({this.contents = const [], this.summary});

  static const none = LibraryBookNotes();

  /// 目录，一行一条。
  final List<String> contents;
  final String? summary;

  factory LibraryBookNotes.fromJson(Map<String, dynamic> json) => LibraryBookNotes(
        contents: _contents(_text(json['catalogue'])),
        summary: usefulSummary(_text(json['metaDescription'])),
      );
}

/// 目录拆成一行一条。有的书整份写成一段，条目之间只隔一个空格、后面跟着页码：在章节号前面断开。
List<String> _contents(String raw) {
  final lines = [
    for (final line in raw.split(RegExp(r'\r?\n|<br\s*/?>')))
      if (line.replaceAll(RegExp(r'<[^>]*>|&nbsp;'), ' ').trim() case final text when text.isNotEmpty) text,
  ];
  if (lines.length != 1 || lines.single.length < 80) return lines;
  return [
    for (final item in lines.single.split(
        RegExp(r' +(?=第 ?[\d一二三四五六七八九十]+ ?[章节篇部]|\d+(?:[.．]\d+)+[^\d.．]|附录|参考文献|后记|索引)')))
      item.replaceFirst(RegExp(r' +\d+$'), ''),
  ];
}

/// 图书馆拒绝了这次操作，[reason] 是它给的原因。
class LibraryRefused implements Exception {
  LibraryRefused(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// 日期：文字里的「2027-03-10」（后面带不带时刻都行），或毫秒时间戳。没有就是 null。
DateTime? libraryDate(Object? value) {
  if (value is num) {
    final at = DateTime.fromMillisecondsSinceEpoch(value.toInt());
    return DateTime(at.year, at.month, at.day);
  }
  final m = RegExp(r'(\d{4})[-/](\d{1,2})[-/](\d{1,2})').firstMatch(_text(value));
  return m == null ? null : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

String _text(Object? value) => value == null ? '' : '$value'.trim();

String _id(Object? value, String where) => switch (_text(value)) {
      '' => throw FormatException('$where里没有书目编号'),
      final id => id,
    };

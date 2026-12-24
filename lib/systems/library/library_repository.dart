import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'library.dart';

/// 图书馆书目系统的接口，见 [librarySystem]。检索、馆藏、详情不用登录。
class LibraryRepository {
  LibraryRepository(this._sessions);

  final SessionManager _sessions;

  static const searchPageSize = 10;
  static const historyPageSize = 20;

  static Uri _url(String path) => Uri.parse('https://opac.ruc.edu.cn/find$path');

  /// 拆开外层：`{"success":…,"message":…,"data":…}`。没成功就把它的原话抛出来。
  static Object? _data(Object? body) {
    final json = asJsonObject(body);
    if (json['success'] != true) throw LibraryRefused('${json['message'] ?? json['errCode']}');
    return json['data'];
  }

  Future<Object?> _public(String path, Map<String, Object?> body) async =>
      _data((await _sessions.postPublic(librarySystem, _url(path), body)).data);

  Future<Object?> _mine(String path, Map<String, Object?> body) async =>
      _data((await _sessions.post(librarySystem, _url(path), body)).data);

  static List<Map<String, dynamic>> _rows(Object? list) =>
      [for (final row in list as List<dynamic>? ?? const []) asJsonObject(row)];

  /// 按书名、作者或 ISBN 检索图书，从第 [page] 页起。只有电子版的不列：没有馆藏可看。整页都
  /// 是电子版时接着往后翻，最多翻 [_skipPages] 页。
  Future<LibraryFound> search(String keyword, {LibraryCampus? campus, int page = 1}) async {
    for (final last = page + _skipPages;; page++) {
      final found = await _searchPage(keyword, campus, page);
      if (found.books.isNotEmpty || found.next == null || page == last) return found;
    }
  }

  static const _skipPages = 3;

  Future<LibraryFound> _searchPage(String keyword, LibraryCampus? campus, int page) async {
    final data = asJsonObject(await _public('/unify/search', {
      // 1 是图书；期刊、学位论文另有编号。
      'docCode': ['1'],
      'searchFieldContent': keyword,
      'searchField': 'keyWord',
      'matchMode': '2',
      'campusId': [if (campus != null) '${campus.id}'],
      'page': page,
      'rows': searchPageSize,
      'sortField': 'relevance',
      'sortClause': 'asc',
    }));
    return LibraryFound(
      books: [
        for (final row in _rows(data['searchResult']))
          if (row['physicalCount'] != 0) LibraryBook.fromSearch(row),
      ],
      next: page * searchPageSize < (data['numFound'] as num? ?? 0) ? page + 1 : null,
    );
  }

  /// 一种书的各册。
  Future<List<LibraryCopy>> copies(String recordId) async {
    final all = <LibraryCopy>[];
    for (var page = 1;; page++) {
      final data = await _public('/physical/groupitems', {
        'page': page,
        'rows': 100,
        'entrance': null,
        'recordId': recordId,
        'isUnify': true,
        'sortType': 0,
        'callNo': '',
      });
      // 一册也没有时 data 是 null。
      if (data == null) return all;
      final json = asJsonObject(data);
      final rows = _rows(json['list']);
      all.addAll(rows.map(LibraryCopy.fromJson));
      if (rows.isEmpty || all.length >= (json['totalCount'] as num? ?? 0)) return all;
    }
  }

  /// 从借阅记录点进来的一本，补上出版年、ISBN、简介。
  Future<LibraryBook> detail(LibraryBook known) async {
    final url = _url('/searchResultDetail/getDetail').replace(queryParameters: {'recordId': known.recordId});
    final data = _data((await _sessions.getPublic(librarySystem, url)).data);
    return data == null ? known : LibraryBook.fromDetail(known, asJsonObject(data));
  }

  /// 目录。书名与 ISBN 都对得上才查得到，而书名的写法两边不一致，所以依次试几种：书目里的
  /// 原样、去掉外文题名、只留题名。
  Future<LibraryBookNotes> notes(LibraryBook book) async {
    if (book.isbn.isEmpty) return LibraryBookNotes.none;
    final titles = {
      book.rawTitle,
      book.rawTitle.split(RegExp('[:：]=')).first.trim(),
      book.title,
    }..remove('');
    for (final title in titles) {
      final data = await _public('/searchResultDetail/getBookInfoFromCxCkb', {'title': title, 'isbn': book.isbn});
      if (data != null) return LibraryBookNotes.fromJson(asJsonObject(data));
    }
    return LibraryBookNotes.none;
  }

  Future<LibraryLoans> loans() async {
    const rows = 50;
    final all = <LibraryLoan>[];
    int? remaining;
    for (var page = 1;; page++) {
      final data = asJsonObject(await _mine('/loanInfo/loanList', libraryLoanQuery(page: page, rows: rows)));
      final list = _rows(data['searchResult']);
      all.addAll(list.map(LibraryLoan.fromJson));
      remaining = int.tryParse('${data['loanNum']}');
      if (list.isEmpty || all.length >= (data['numFound'] as num? ?? 0)) break;
    }
    // 没写应还日期的排在最后。
    final far = DateTime(9999);
    all.sort((a, b) => (a.due ?? far).compareTo(b.due ?? far));
    return LibraryLoans(loans: all, remaining: remaining);
  }

  /// 借阅历史，从近到远。
  ///
  /// **登录过期时它回的也是空列表**，与真的没借过一样。取到空的就再问一次在借：那个接口在
  /// 过期时会说不行，会话管理器随即换好令牌，这时再取一遍。
  Future<LibraryReturned> history({int page = 1}) async {
    Future<LibraryReturned> fetch() async {
      final data = asJsonObject(
          await _mine('/loanInfo/loanHistoryList', libraryLoanQuery(page: page, rows: historyPageSize)));
      return LibraryReturned(
        loans: [for (final row in _rows(data['searchResult'])) LibraryLoan.fromJson(row)],
        total: (data['numFound'] as num? ?? 0).toInt(),
      );
    }

    final first = await fetch();
    if (first.loans.isNotEmpty) return first;
    await _sessions.probe(librarySystem);
    return fetch();
  }

  /// 续借一本。没续成抛 [LibraryRefused]，带上图书馆给的原因。
  Future<void> renew(LibraryLoan loan) async {
    // 先确认令牌还能用：续借接口在令牌过期时怎么说还没见过，别把过期当成不能续借。
    await _sessions.probe(librarySystem);
    final data = await _mine('/lendbook/reNew', {'loanIds': [loan.loanId]});
    if (data == null) return;
    final json = asJsonObject(data);
    if ((json['fail'] as num? ?? 0) == 0) return;
    // `result` 的键是「条码 书名」，值是原因；续成的那几条值里带冒号，是时间。
    final reasons = switch (json['result']) {
      final Map<dynamic, dynamic> result => [for (final v in result.values) if (!'$v'.contains(':')) '$v'],
      _ => const <String>[],
    };
    throw LibraryRefused(reasons.join('；'));
  }
}

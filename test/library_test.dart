import 'dart:convert';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/systems/library/library.dart';
import 'package:rucgo/systems/library/library_repository.dart';
import 'package:rucgo/ui/library/library_book_page.dart' show shelvesOf;

final zh = lookupL10n(const Locale('zh'));

const _refused = {'success': false, 'message': '系统访问中断', 'errCode': 9999, 'data': null};

Map<String, Object?> _done(Object? data) => {'success': true, 'message': '操作成功', 'errCode': 0, 'data': data};

/// 图书馆的替身：令牌是 [live] 才算登录，与学校一样，过期时在借说不行、历史回空的。
class _Http implements RucHttp {
  _Http(this.answers);

  String live = 'eyJh.new.sig';

  /// 登录之后各接口回什么，键是路径的最后一段。
  final Map<String, Object? Function(Map<String, dynamic> body)> answers;
  final sent = <(String, Object)>[];

  static const _empty = {'numFound': 0, 'searchResult': <Object>[]};

  @override
  Future<Response<dynamic>> postJson(Uri url, Object body, RemoteSystem system,
      {Map<String, String> headers = const {}}) async {
    expect(headers['groupCode'], '800364', reason: '不带它一律回「系统访问中断」');
    final name = url.pathSegments.last;
    sent.add((name, body));
    final signedIn = headers['jwtOpacAuth'] == live;
    final Object data = switch (name) {
      'loanList' || 'reNew' when !signedIn => _refused,
      'loanHistoryList' when !signedIn => _done(_empty),
      _ => _done(answers[name]!(jsonDecode(jsonEncode(body)) as Map<String, dynamic>)),
    };
    final response = Response<dynamic>(requestOptions: RequestOptions(path: '$url'), statusCode: 200, data: data);
    if (system.isUnauthenticated(url, response)) throw SessionExpired(system, url, url);
    return response;
  }

  @override
  Future<(Uri, Response<dynamic>)> trace(Uri url,
          {Map<String, String> headers = const {},
          List<String>? hops,
          ResponseType? responseType,
          String? Function(Uri target)? closed}) async =>
      (url, Response<dynamic>(requestOptions: RequestOptions(path: '$url'), statusCode: 200, data: '<script></script>'));

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

class _Store implements SessionStore {
  @override
  Future<int> harvest(List<Uri> origins) async => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

(LibraryRepository, _Http, List<Uri> walks) _library(
  Map<String, Object? Function(Map<String, dynamic> body)> answers, {
  bool signedIn = true,
}) {
  final http = _Http(answers);
  final walks = <Uri>[];
  Future<Uri?> walk(Uri entry,
      {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
    walks.add(entry);
    if (!signedIn) return null;
    expect(intercept!(entry), isFalse);
    final landing = Uri.parse('https://opac.ruc.edu.cn/#/Home?jwt=${http.live}&jwtHeader=jwtOpacAuth');
    expect(intercept(landing), isTrue);
    return landing;
  }

  return (LibraryRepository(SessionManager(store: _Store(), http: http, walkWeb: walk)), http, walks);
}

Map<String, Object?> _loanRow(String id, {String title = '置身事内:中国政府与经济发展', String due = '2026-12-26'}) => {
      'loanId': id,
      'recordId': 1381629,
      'title': title,
      'author': '兰小欢著',
      'loanDate': '2026-12-12 10:20:30',
      'normReturnDate': '$due 23:59:59',
      'renewTimes': 0,
    };

LibraryLoan _loan(String title, DateTime due, {DateTime? borrowed, int renewals = 0}) => LibraryLoan(
    loanId: title, recordId: '1', title: title, borrowed: borrowed, due: due, renewals: renewals, rawTitle: title);

LibraryCopy _copy(String place, String status, {String shelf = '', String attr = '0', String? home}) =>
    LibraryCopy.fromJson({
      'curLocationName': place,
      'locationName': home ?? place,
      'shelfNo': shelf,
      'callNo': 'TP181/72',
      'processType': status,
      'circAttr': attr,
    });

void main() {
  group('书目', () {
    test('题名拆成题名与副题名，去掉夹着的外文题名', () {
      expect(splitTitle('置身事内:中国政府与经济发展'), ('置身事内', '中国政府与经济发展'));
      expect(splitTitle('机器学习'), ('机器学习', ''));
      expect(splitTitle('机器学习:= Machine learning'), ('机器学习', ''));
      expect(
        splitTitle('机器学习:= Machine learning软件工程方法与实现.software engineering method and implementation'),
        ('机器学习', '软件工程方法与实现'),
      );
      expect(splitTitle('Deep learning in time series analysis / First edition.'),
          ('Deep learning in time series analysis', 'First edition'));
    });

    test('责任者去掉末尾的「著」，「译」「主编」留着', () {
      expect(cleanAuthor('兰小欢著'), '兰小欢');
      expect(cleanAuthor('(美) 黄仁宇著; 王某译'), '(美) 黄仁宇，王某译');
      expect(cleanAuthor('周志华, 杨强主编'), '周志华, 杨强主编');
      expect(cleanAuthor('(英) 阿瑟·约翰逊著,杨春'), '(英) 阿瑟·约翰逊,杨春');
    });

    test('目录：一行一条；整份写成一段的在章节号前面断开', () {
      expect(LibraryBookNotes.fromJson({'catalogue': '第1章 绪论\n1．1 引言\n'}).contents, ['第1章 绪论', '1．1 引言']);
      expect(
        LibraryBookNotes.fromJson({
          'catalogue': '前言 第一部分　工程基础篇 第1章　机器学习软件工程方法 2 1.1　机器学习简述 2 1.1.1　机器学习与人工智能、深度学习等的关系 2 '
              '1.1.2　机器学习类别与范式 4 1.2　软件工程方法 13 参考文献 400',
        }).contents,
        [
          '前言', '第一部分　工程基础篇', '第1章　机器学习软件工程方法', '1.1　机器学习简述', '1.1.1　机器学习与人工智能、深度学习等的关系',
          '1.1.2　机器学习类别与范式', '1.2　软件工程方法', '参考文献', //
        ],
      );
    });

    test('检索结果', () {
      final book = LibraryBook.fromSearch({
        'recordId': 379791,
        'title': '机器学习及其应用',
        'author': '周志华, 杨强主编',
        'publisher': '清华大学出版社',
        'isbn': ' 978-7-302-16076-2',
        'publishYear': '2007-',
        'adstract': '2015主编: 高新波, 张军平',
        'subjectWord': '机器学习',
        'chiClassNo': ['TP181'],
        'price': '37.00',
      });
      expect(book.recordId, '379791');
      expect(book.year, '2007');
      expect(book.plainIsbn, '9787302160762');
      expect(book.classNo, 'TP181');
      expect(book.summary, isNull, reason: '那是各册的主编，不是简介');
    });

    test('从借阅记录点进来的，用详情补全', () {
      final book = LibraryBook.fromDetail(_loan('机器学习', DateTime(2027)).book, {
        'bean2List': [
          {'description': 'ISBN及定价', 'fieldVal': '978-7-302-42328-7 精装 CNY88.00'},
          {'description': '载体形态项', 'fieldVal': '425页:图;24cm'},
          {'description': '出版发行项', 'fieldVal': '北京:<a href="#">清华大学出版社</a>,2016'},
          {'description': '学科主题', 'fieldVal': '<a href="#">机器学习</a>'},
          {'description': '中图法分类号', 'fieldVal': 'TP181'},
        ],
      });
      expect((book.isbn, book.price, book.pages), ('978-7-302-42328-7', '88.00', '425 页'));
      expect((book.year, book.subject, book.classNo), ('2016', '机器学习', 'TP181'));
    });
  });

  group('馆藏', () {
    test('一册的状态', () {
      expect(_copy('中关村校区-中文图书区', '在架').state, CopyState.available);
      expect(_copy('中关村校区-中文库本区', '在架', attr: '5').state, CopyState.reference);
      final lent = _copy('中关村校区-已借出', '借出-应还日期:2027-03-10', home: '中关村校区-中文新书区');
      expect((lent.state, lent.due, lent.area), (CopyState.lent, DateTime(2027, 3, 10), '中文新书区'));
      expect(_copy('中关村校区-中文图书区', '上预约书架').state, CopyState.other);
    });

    test('有能借的馆藏地在前，同一架位能借的合成一行', () {
      final places = shelvesOf([
        _copy('中关村校区-中文库本区', '在架', attr: '5'),
        _copy('中关村校区-中文图书区', '借出-应还日期:2027-03-10', shelf: '10架'),
        _copy('中关村校区-中文图书区', '在架', shelf: '10架'),
        _copy('中关村校区-中文图书区', '在架', shelf: '10架'),
        _copy('中关村校区-中文图书区', '在架', shelf: '11架'),
      ]);
      expect([for (final p in places) p.name], ['中关村校区 中文图书区', '中关村校区 中文库本区']);
      expect([for (final s in places.first.shelves) (s.copy.shelf, s.copy.state, s.count)], [
        ('10架', CopyState.available, 2),
        ('11架', CopyState.available, 1),
        ('10架', CopyState.lent, 1),
      ]);
    });
  });

  group('接口', () {
    test('在借：登录从落地页取令牌，应还早的在前', () async {
      final (library, http, walks) = _library({
        'loanList': (_) => {
              'numFound': 2,
              'loanNum': 28,
              'searchResult': [_loanRow('b', due: '2027-01-20'), _loanRow('a')],
            },
      });
      final loans = await library.loans();
      expect([for (final l in loans.loans) l.loanId], ['a', 'b']);
      expect(loans.remaining, 28);
      expect(loans.loans.first.due, DateTime(2026, 12, 26));
      expect(walks, hasLength(1));

      await library.loans();
      expect(walks, hasLength(1), reason: '令牌还能用，不再走一遍');

      http.live = 'eyJh.later.sig';
      await library.loans();
      expect(walks, hasLength(2), reason: '过期了换一个');
    });

    test('没登录：说需要登录，检索照样能用', () async {
      final (library, _, _) = _library({
        'search': (_) => {'numFound': 0, 'searchResult': <Object>[]},
      }, signedIn: false);
      await expectLater(library.loans(), throwsA(isA<SessionExpired>()));
      expect((await library.search('机器学习')).books, isEmpty);
    });

    test('历史：过期时回的也是空的，换好令牌再取一遍', () async {
      final (library, http, _) = _library({
        'loanList': (_) => {'numFound': 0, 'searchResult': <Object>[]},
        'loanHistoryList': (_) => {
              'numFound': 1,
              'searchResult': [_loanRow('h')..['returnDate'] = '2026-12-20 08:00:00'],
            },
      });
      await library.loans();
      http.live = 'eyJh.later.sig';
      final history = await library.history();
      expect(history.loans.single.returned, DateTime(2026, 12, 20));
    });

    test('续借被拒：带上图书馆给的原因', () async {
      Object? reply = {
        'success': 0,
        'fail': 1,
        'result': {'0123 置身事内': '该书已被预约'},
      };
      final (library, http, _) = _library({
        'loanList': (_) => {'numFound': 0, 'searchResult': <Object>[]},
        'reNew': (_) => reply,
      });
      final loan = LibraryLoan.fromJson(_loanRow('77'));
      await expectLater(library.renew(loan), throwsA(isA<LibraryRefused>().having((e) => e.reason, '原因', '该书已被预约')));
      expect(jsonEncode(http.sent.last.$2), '{"loanIds":["77"]}');

      reply = {'success': 1, 'fail': 0, 'result': <String, Object>{}};
      await library.renew(loan);
    });

    test('检索：只有电子版的不列，整页都是时往后翻', () async {
      final (library, http, _) = _library({
        'search': (body) => {
              'numFound': 25,
              'searchResult': [
                {'recordId': body['page'], 'title': '书', 'physicalCount': body['page'] == 1 ? 0 : 2},
              ],
            },
      });
      final found = await library.search('书', campus: LibraryCampus.suzhou);
      expect([for (final b in found.books) b.recordId], ['2']);
      expect(found.next, 3);
      expect((http.sent.last.$2 as Map)['campusId'], ['3']);
    });
  });

  group('借阅', () {
    final now = DateTime(2026, 12, 25, 15);

    test('续借从当天起重新算一个借期', () {
      final loan = _loan('置身事内', DateTime(2026, 12, 26), borrowed: DateTime(2026, 12, 12));
      expect(loan.daysLeft(now), 1);
      expect(loan.renewedUntil(now), DateTime(2027, 1, 8));
      expect(loan.canRenew(now), isTrue);
      expect(_loan('a', DateTime(2026, 12, 24)).canRenew(now), isFalse, reason: '逾期了不能续');
      expect(_loan('a', DateTime(2026, 12, 30), renewals: 1).canRenew(now), isFalse, reason: '每本只有一次');
    });

    test('存进快照再读回来是一样的', () {
      final loans = LibraryLoans(loans: [LibraryLoan.fromJson(_loanRow('a'))], remaining: 29);
      final back = loansCodec.decode(jsonDecode(jsonEncode(loansCodec.encode(loans))));
      expect(back.remaining, 29);
      final (a, b) = (loans.loans.single, back.loans.single);
      expect((b.title, b.subtitle, b.due, b.borrowed, b.renewals), (a.title, a.subtitle, a.due, a.borrowed, a.renewals));
    });

    List<Reminder> plan(List<LibraryLoan> loans, {int days = 1, DateTime? at}) =>
        planLoans(l10n: zh, loans: loans, lead: Duration(days: days), now: at ?? DateTime(2026, 12, 20));

    test('提醒：前一天九点，写明能续到哪天', () {
      final r = plan([_loan('置身事内', DateTime(2026, 12, 26), borrowed: DateTime(2026, 12, 12))]).single;
      expect(r.at, DateTime(2026, 12, 25, 9));
      expect(r.title, '《置身事内》明天应还');
      expect(r.body, '可续借至 1月8日');
      expect(ReminderTarget.decode(r.payload), isA<OpenLibrary>());
      expect(ReminderKind.library.owns(r.id), isTrue);
    });

    test('提醒：续借过的请归还；同一天的几本合成一条；过了时刻的不排', () {
      final day = DateTime(2026, 12, 26);
      expect(plan([_loan('机器学习', day, renewals: 1)], days: 3).single.title, '《机器学习》3 天后应还');
      expect(plan([_loan('机器学习', day, renewals: 1)]).single.body, '请于 12月26日前归还');
      final both = plan([_loan('机器学习', day), _loan('乡土中国', day)]).single;
      expect((both.title, both.body), ('2 本图书明天应还', '机器学习、乡土中国'));
      expect(plan([_loan('机器学习', day)], at: DateTime(2026, 12, 25, 10)), isEmpty);
    });
  });

  test('各类提醒的编号段互不重叠', () {
    for (final kind in ReminderKind.values) {
      expect([for (final k in ReminderKind.values) if (k.owns(kind.idBase)) k], [kind]);
    }
  });
}

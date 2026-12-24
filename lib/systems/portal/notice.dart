/// 通知列表里的一条。
///
/// 服务端返回四十来个字段，绝大多数是发布流程的内部状态（审核人、退回标记、
/// 可见范围配置）。这里只留界面真正会用到的，多留一个字段就多一处将来要判断
/// 「这个还有没有人用」的地方。
class Notice {
  const Notice({
    required this.id,
    required this.articleId,
    required this.title,
    required this.org,
    required this.publishedAt,
    required this.pinned,
    required this.read,
    required this.external,
  });

  /// 用 `siteArticleId` 而非 `articleId`：详情接口与详情页认的都是前者。两者都
  /// 在返回里，取错了会得到打不开的链接。
  final int id;

  /// 标记已读要用的那个 id。站外的通知不取详情，只能从列表里拿它。
  final int articleId;

  final String title;

  /// 发布部门，如「财务处」。
  final String org;

  final DateTime publishedAt;

  /// 置顶。列表本身已按置顶在前、时间在后排好，这个字段只用于显示角标。
  final bool pinned;

  final bool read;

  /// 指向站外的通知。为空表示正文在门户自己这里，可以取详情接口原生渲染。
  final Uri? external;

  factory Notice.fromJson(Map<String, dynamic> json) {
    // `url` 非空表示这条通知指向站外，站内文章的这个字段是空串。
    final url = (json['url'] as String? ?? '').trim();

    return Notice(
      id: json['siteArticleId'] as int,
      articleId: json['articleId'] as int,
      // 实测有的标题带前导空格，直接显示会让列表左边缘参差不齐。
      title: (json['title'] as String).trim(),
      org: json['createOrgName'] as String,
      publishedAt: DateTime.parse(json['publishTime'] as String),
      pinned: json['topest'] == 1,
      read: json['read'] == 1,
      external: url.isEmpty ? null : Uri.parse(url),
    );
  }

  /// 本应用自己记下的写法（对话记录），与 [Notice.fromJson] 解析的门户回包不是一回事。
  Map<String, Object?> toRecord() => {
        'id': id,
        'articleId': articleId,
        'title': title,
        'org': org,
        'publishedAt': publishedAt.toIso8601String(),
        'pinned': pinned,
        'read': read,
        'external': ?external?.toString(),
      };

  /// 同一条，标成已读。
  Notice asRead() => read
      ? this
      : Notice(
          id: id,
          articleId: articleId,
          title: title,
          org: org,
          publishedAt: publishedAt,
          pinned: pinned,
          read: true,
          external: external,
        );

  factory Notice.fromRecord(Map<String, dynamic> j) => Notice(
        id: j['id'] as int,
        articleId: j['articleId'] as int,
        title: j['title'] as String,
        org: j['org'] as String,
        publishedAt: DateTime.parse(j['publishedAt'] as String),
        pinned: j['pinned'] as bool,
        read: j['read'] as bool,
        external: switch (j['external']) {
          final String url => Uri.parse(url),
          _ => null,
        },
      );
}

/// 一页通知，连同总条数——翻页要靠它判断还有没有下一页。
class NoticePage {
  const NoticePage({required this.items, required this.total});

  final List<Notice> items;
  final int total;

  /// [ids]（[Notice.id]）里的都标成已读。
  NoticePage withRead(Set<int> ids) => ids.isEmpty
      ? this
      : NoticePage(
          items: [for (final n in items) ids.contains(n.id) ? n.asRead() : n],
          total: total,
        );
}

/// 一个附件。
class NoticeAttachment {
  const NoticeAttachment({required this.name, required this.url});

  /// 服务端给的名字，如「附件1：2026年暑假值班表.docx」。只用于显示。
  final String name;

  /// 下载地址。
  ///
  /// 用 `visitUrl` 而不是 `url`：前者是带签名的下载入口，后者只是文件在服务器上
  /// 的路径。实测签名自足，不带会话也能下。
  final Uri url;

  factory NoticeAttachment.fromJson(Map<String, dynamic> json) =>
      NoticeAttachment(
        name: (json['name'] as String).trim(),
        url: Uri.parse('https://my.ruc.edu.cn')
            .resolve(json['visitUrl'] as String),
      );

  /// 扩展名（含点），取自显示名。存盘时要靠它，系统才知道用什么打开。
  String get extension {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot);
  }
}

/// 通知正文。
class NoticeDetail {
  const NoticeDetail({
    required this.id,
    required this.articleId,
    required this.title,
    required this.org,
    required this.publishedAt,
    required this.categories,
    required this.visitCount,
    required this.contentHtml,
    required this.attachments,
  });

  final int id;

  /// 标记已读要用的那个 id，与 [id] 不是一回事。
  final int articleId;

  final String title;
  final String org;
  final DateTime publishedAt;

  /// 分类名，如「公告」。通常只有一个。
  final List<String> categories;

  final int visitCount;

  /// 正文，是一段 HTML。
  ///
  /// 从 Word 里粘出来的：`class="MsoNormal"`、一堆 `mso-` 私有属性、字体写死成
  /// 黑体与仿宋、缩进用照 A4 页宽算的绝对 pt 值。原样渲染必然难看，显示时要用
  /// 自己的样式压过去。
  final String contentHtml;

  final List<NoticeAttachment> attachments;

  factory NoticeDetail.fromJson(Map<String, dynamic> json) => NoticeDetail(
        id: json['siteArticleId'] as int,
        articleId: json['articleId'] as int,
        title: (json['title'] as String).trim(),
        org: json['createOrgName'] as String,
        publishedAt: DateTime.parse(json['publishTime'] as String),
        categories: [
          for (final c in json['categories'] as List)
            (c as Map<String, dynamic>)['name'] as String,
        ],
        visitCount: json['visitCount'] as int,
        contentHtml: json['content'] as String,
        attachments: [
          for (final f in json['files'] as List)
            NoticeAttachment.fromJson(f as Map<String, dynamic>),
        ],
      );
}

// ---------------------------------------------------------------------------
// 筛选
// ---------------------------------------------------------------------------

class NoticeCategory {
  const NoticeCategory({required this.id, required this.name});

  final int id;
  final String name;
}

class NoticeOrg {
  const NoticeOrg({required this.id, required this.name});

  final int id;
  final String name;
}

/// 筛选面板需要的两份清单。
class NoticeFilters {
  const NoticeFilters({required this.categories, required this.orgs});

  /// 五个：公告、学术、交流、文体、任免。
  final List<NoticeCategory> categories;

  /// 一百四十多个发文部门。
  final List<NoticeOrg> orgs;
}

/// 一次查询的条件。
///
/// 参数名全是实测出来的，没有一个是猜的：`categoryIds`（分类）、`createOrgId`
/// （部门，注意不是 `orgId`）、`keyword`（关键字）、`publishBeginTime` /
/// `publishEndTime`（发布时间范围）、`readStatus`（0 未读、1 已读）。前三个是
/// 逐个试出来的，后三个来自门户列表页的前端代码——它把日期控件的值拼成
/// `<日期> 00:00` 与 `<日期> 23:59` 两个参数，只给日期不给时刻会漏掉结束当天
/// 下午发的那些。
///
/// 空条件一律不发。
class NoticeQuery {
  const NoticeQuery({
    this.category,
    this.org,
    this.keyword = '',
    this.from,
    this.to,
    this.unreadOnly = false,
  });

  final NoticeCategory? category;
  final NoticeOrg? org;
  final String keyword;

  /// 发布时间的起止，按自然日算，含首尾两天。
  final DateTime? from;
  final DateTime? to;

  final bool unreadOnly;

  bool get isEmpty =>
      category == null &&
      org == null &&
      keyword.isEmpty &&
      from == null &&
      to == null &&
      !unreadOnly;

  /// 顶栏那个筛选入口管的几项。分类不算在内——它在页面上就是一排胶囊，
  /// 一眼能看见选没选中，不需要再给一个提示点。
  bool get hasSheetFilters =>
      org != null || from != null || to != null || unreadOnly;

  Map<String, String> get params => {
        if (category != null) 'categoryIds': '${category!.id}',
        if (org != null) 'createOrgId': '${org!.id}',
        if (keyword.isNotEmpty) 'keyword': keyword,
        if (from != null) 'publishBeginTime': '${_ymd(from!)} 00:00',
        if (to != null) 'publishEndTime': '${_ymd(to!)} 23:59',
        if (unreadOnly) 'readStatus': '0',
      };

  /// 按发出去的参数判等：两份条件发出同样的请求，就是同一份列表。按页缓存的
  /// 列表拿它当键。
  @override
  bool operator ==(Object other) {
    if (other is! NoticeQuery) return false;
    final a = params, b = other.params;
    return a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
  }

  @override
  int get hashCode => Object.hashAllUnordered(
      params.entries.map((e) => Object.hash(e.key, e.value)));

  NoticeQuery withCategory(NoticeCategory? value) => _copy(category: () => value);

  NoticeQuery withOrg(NoticeOrg? value) => _copy(org: () => value);

  NoticeQuery withKeyword(String value) => _copy(keyword: value);

  NoticeQuery withRange({DateTime? from, DateTime? to}) =>
      _copy(from: () => from, to: () => to);

  NoticeQuery withUnreadOnly(bool value) => _copy(unreadOnly: value);

  /// 可空字段用「返回值的函数」而不是可空参数：否则传 null 到底是「清空」还是
  /// 「不改」分不开，而这两件事都要用得上。
  NoticeQuery _copy({
    NoticeCategory? Function()? category,
    NoticeOrg? Function()? org,
    String? keyword,
    DateTime? Function()? from,
    DateTime? Function()? to,
    bool? unreadOnly,
  }) =>
      NoticeQuery(
        category: category == null ? this.category : category(),
        org: org == null ? this.org : org(),
        keyword: keyword ?? this.keyword,
        from: from == null ? this.from : from(),
        to: to == null ? this.to : to(),
        unreadOnly: unreadOnly ?? this.unreadOnly,
      );
}

String _ymd(DateTime date) => '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

// ---------------------------------------------------------------------------
// 解析
// ---------------------------------------------------------------------------

/// 取出 `result`，顺带把「成功」这件事判严。
///
/// **成功是 `resultCode == 0`。**必须严格判断：漏掉 `_p` 参数时服务端返回的是
/// HTTP 200、`resultCode: 1`、`result: null`——一个看上去完全正常的空结果。在这
/// 里放行，界面上就是「今天没有通知」，而真正的原因是请求少了个参数。
Map<String, dynamic> _resultOf(Map<String, dynamic> body) {
  final code = body['resultCode'];
  if (code != 0) {
    throw FormatException(
        '通知接口返回 resultCode=$code（成功为 0），errorMsg=${body['errorMsg']}');
  }

  final result = body['result'];
  if (result is! Map<String, dynamic>) {
    throw FormatException('通知接口 resultCode=0，但 result 是 ${result.runtimeType}');
  }
  return result;
}

NoticePage parseNotices(Map<String, dynamic> body) {
  final result = _resultOf(body);

  final rows = result['data'];
  if (rows is! List) {
    throw FormatException('通知列表的 result.data 是 ${rows.runtimeType}，不是数组');
  }

  final total = result['total'];
  if (total is! int) {
    throw FormatException('通知列表的 result.total 是 ${total.runtimeType}，不是整数');
  }

  return NoticePage(
    items: [for (final row in rows) Notice.fromJson(row as Map<String, dynamic>)],
    total: total,
  );
}

NoticeDetail parseNoticeDetail(Map<String, dynamic> body) {
  final data = _resultOf(body)['data'];
  if (data is! Map<String, dynamic>) {
    throw FormatException('通知详情的 result.data 是 ${data.runtimeType}，不是对象');
  }
  return NoticeDetail.fromJson(data);
}

NoticeFilters parseNoticeFilters(Map<String, dynamic> body) {
  final data = _resultOf(body)['data'];
  if (data is! Map<String, dynamic>) {
    throw FormatException('筛选清单的 result.data 是 ${data.runtimeType}，不是对象');
  }

  final categories = data['categories'];
  final orgs = data['allOrgs'];
  if (categories is! List || orgs is! List) {
    throw FormatException('筛选清单缺 categories 或 allOrgs');
  }

  return NoticeFilters(
    categories: [
      for (final c in categories.cast<Map<String, dynamic>>())
        NoticeCategory(id: c['id'] as int, name: c['name'] as String),
    ],
    orgs: [
      for (final o in orgs.cast<Map<String, dynamic>>())
        NoticeOrg(id: o['orgId'] as int, name: o['orgName'] as String),
    ],
  );
}

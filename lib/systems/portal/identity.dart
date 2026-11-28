/// 培养层次。决定成绩去哪个系统查：本科在本科教务，研究生在研究生系统。
enum StudyLevel { undergraduate, graduate, other }

/// 统一身份认证下的一个身份。同一个人可以有好几个：在读的「学生」、毕业后留下的
/// 「校友」（本科学号）、教职工……门户右上角的下拉里列的就是这些。
class Identity {
  const Identity({
    required this.code,
    required this.name,
    required this.category,
    required this.alumni,
    required this.orgCode,
    required this.orgName,
    this.levelText,
  });

  factory Identity.fromJson(Map<String, dynamic> json) => Identity(
        code: json['code'] as String,
        name: json['name'] as String,
        category: json['category'] as String,
        alumni: json['alumni'] as bool,
        orgCode: json['orgCode'] as String,
        orgName: json['orgName'] as String,
        levelText: json['levelText'] as String?,
      );

  /// 学工号。
  final String code;
  final String name;

  /// 「学生」「校友」这类，服务端原话。
  final String category;
  final bool alumni;

  /// 主属组织。切换时要连同学工号一起交给服务端。
  final String orgCode;
  final String orgName;

  /// 培养层次的原话（「本科」「硕士」）。只有当过「当前身份」的才知道——门户只
  /// 告诉你现在这个身份是什么层次。
  final String? levelText;

  /// 实测研究生身份是「硕士」，校友（本科学号）是「本科」。博士没见过，按字面认；
  /// 认不出的不猜，归到 other，成绩页会直说查不了。还不知道的是 null。
  StudyLevel? get level => switch (levelText) {
        null => null,
        '本科' => StudyLevel.undergraduate,
        '硕士' || '博士' => StudyLevel.graduate,
        _ => StudyLevel.other,
      };

  Identity withLevel(String? text) => Identity(
        code: code,
        name: name,
        category: category,
        alumni: alumni,
        orgCode: orgCode,
        orgName: orgName,
        levelText: text,
      );

  Map<String, Object?> toJson() => {
        'code': code,
        'name': name,
        'category': category,
        'alumni': alumni,
        'orgCode': orgCode,
        'orgName': orgName,
        'levelText': levelText,
      };
}

/// 这个人名下的全部身份，以及现在登录的是哪一个。存在本机，见
/// `PortalRepository.account`。
class Account {
  const Account({required this.identities, required this.currentCode});

  factory Account.fromJson(Map<String, dynamic> json) => Account(
        identities: [
          for (final row in (json['identities'] as List).cast<Map<String, dynamic>>())
            Identity.fromJson(row),
        ],
        currentCode: json['current'] as String,
      );

  final List<Identity> identities;
  final String currentCode;

  Identity get current => identities.firstWhere((i) => i.code == currentCode,
      orElse: () => throw StateError('身份列表里没有当前学号 $currentCode'));

  Map<String, Object?> toJson() => {
        'identities': [for (final i in identities) i.toJson()],
        'current': currentCode,
      };
}

/// `cuc/v4/human/multi/get` 的返回，连同当前是哪一个（`onLine`）。
///
/// 一个身份挂在几个组织下时，取标着 `isMain` 的那个；都没标就取第一个——网页下拉
/// 里也是每个身份只列一行。
(List<Identity>, String) parseIdentities(Map<String, dynamic> body) {
  final accounts = body['multiAccounts'];
  if (accounts is! List) {
    throw FormatException('身份列表没有 multiAccounts：${accounts.runtimeType}');
  }
  String? current;
  final identities = [
    for (final a in accounts.cast<Map<String, dynamic>>())
      () {
        final orgs = (a['org'] as List).cast<Map<String, dynamic>>();
        if (orgs.isEmpty) throw FormatException('身份 ${a['category']} 没有所属组织');
        final org = orgs.firstWhere((o) => o['isMain'] == true,
            orElse: () => orgs.first);
        if (a['onLine'] == true) current = '${a['code']}';
        return Identity(
          code: '${a['code']}',
          name: '${a['name']}',
          category: '${a['category']}',
          alumni: a['isAlumni'] == true,
          orgCode: '${org['code']}',
          orgName: '${org['name']}',
        );
      }(),
  ];
  if (current == null) throw const FormatException('身份列表里没有标着在线的那一个');
  return (identities, current!);
}

/// 门户「我的数据」（`mydata.rst`）里的培养层次 `xlcc`。那个接口还给出生日期、
/// 民族这些，一概不读。
String parseStudyLevel(Map<String, dynamic> body) {
  final data = (body['result'] as Map?)?['data'];
  if (body['resultCode'] != 0 || data is! Map) {
    throw FormatException('「我的数据」返回 resultCode=${body['resultCode']}');
  }
  final level = data['xlcc'];
  if (level is! String || level.isEmpty) {
    throw FormatException('「我的数据」里没有培养层次 xlcc：$level');
  }
  return level;
}

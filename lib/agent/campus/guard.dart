/// 助手读网页时带着 App 共用的登录状态（Cookie 罐），所以要限住读什么：已有专门工具
/// 的业务系统不读，有副作用的链接不跟。
library;

/// 不读的业务系统：主机名 → 它是什么、这类信息该怎么查。这些系统都要登录，App 里已
/// 经有对应的工具或页面；带着用户的会话去翻它们的网页，既读不出比工具更准的数据，又
/// 可能碰到改数据的地方。
const blockedHosts = <String, String>{
  'my.ruc.edu.cn': '数智人大门户。通知用 campus_search，日程用 day_overview',
  'jw.ruc.edu.cn': '本科教务系统。课表、考试用 day_overview，成绩用 grades_search，评教用 evaluation_fill',
  'yjs2.ruc.edu.cn': '研究生教务系统。课表、考试用 day_overview，成绩用 grades_search，评教用 evaluation_fill',
  'xwzx.ruc.edu.cn': '学务中心',
  'v.ruc.edu.cn': '微人大',
  'm.ruc.edu.cn': '校园卡的登录入口。余额、电量用 card_overview',
  'smartcard.ruc.edu.cn': '校园卡系统。余额、电量用 card_overview',
  'cardview.ruc.edu.cn': '校园卡系统。余额、电量用 card_overview',
  'service.ruc.edu.cn': '网上办事大厅。事项用 hall_search，申请进度用 hall_status',
  'easybook.ruc.edu.cn': '空间预约系统。用 space_search、space_book',
  'jyc.ruc.edu.cn': '空间预约系统。用 space_search、space_book',
  'zwlib.ruc.edu.cn': '图书馆座位预约系统',
  'cgyy.ruc.edu.cn': '场馆预约系统',
  'guest.ruc.edu.cn': '访客预约系统',
  'career.ruc.edu.cn': '就业信息网的登录系统',
  'xljk.ruc.edu.cn': '心理健康服务平台',
  'xyywx.ruc.edu.cn': '校医院的挂号系统',
  'cas.ruc.edu.cn': '统一身份认证',
  'webvpn.ruc.edu.cn': 'WebVPN 网关',
};

/// 有副作用的链接：路径或查询里有退出、删除、提交、取消、确认、申请一类的词。
final _sideEffect = RegExp(
  r'logout|signout|log_out|sign_out|delete|remove|submit|cancel|confirm|apply|action=|(^|[/_.?&=-])del([/_.?&=-]|$)',
  caseSensitive: false,
);

/// [url] 不能读时的原因（写给模型），能读为空。
String? refusal(Uri url) {
  final host = url.host.toLowerCase();
  if (blockedHosts[host] case final String what) {
    return '$host 是$what，要登录的业务系统，助手不读它的网页。这类信息用对应的工具查；工具查不到的，在提到这一页的句末标上它的编号，用户点标注就能打开。';
  }
  return sideEffect(url);
}

/// [url] 看起来会改动什么时的原因（写给模型），否则为空。
String? sideEffect(Uri url) {
  final rest = '${url.path}?${url.query}';
  if (_sideEffect.hasMatch(rest)) {
    return '这个链接看起来会改动什么（退出登录、删除、提交、取消、确认、申请一类），助手不打开它。需要的话请用户自己去操作。';
  }
  return null;
}

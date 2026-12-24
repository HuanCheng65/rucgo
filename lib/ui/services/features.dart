import 'package:flutter/material.dart';

import '../agenda/todos_page.dart';
import '../../design/menu.dart';
import '../../l10n/l10n.dart';
import '../../plugins/kernel.dart';
import '../../plugins/points.dart';
import '../../systems/portal/identity.dart';
import '../activities/activities_page.dart';
import '../booking/booking_page.dart';
import '../booking/my_reservations_page.dart';
import '../canteen/canteen_page.dart';
import '../card/card_page.dart';
import '../card/electricity_page.dart';
import '../card/fee_sheets.dart';
import '../card/water_code_sheet.dart';
import '../courses/course_search_page.dart';
import '../courses/credit_progress_page.dart';
import '../courses/evaluation_page.dart';
import '../courses/exams_page.dart';
import '../courses/free_rooms_page.dart';
import '../courses/grades_page.dart';
import '../courses/my_courses_page.dart';
import '../courses/obe_pages.dart';
import '../finance/finance_pages.dart';
import '../handin/handin_page.dart';
import '../hall/hall_applications_page.dart';
import '../hall/hall_page.dart';
import '../hall/reserve_pages.dart';
import '../hospital/hospital_page.dart';
import '../mail/mailbox_page.dart';
import '../news/news_feed_page.dart';
import '../notices/notice_list_page.dart';
import '../repair/repair_page.dart';
import '../sports/sports_page.dart';
import '../timetable/timetable_page.dart';
import '../library/library_page.dart';
import '../visitor/visitor_page.dart';

/// 本应用自己做成原生的功能，一项一枚图标。
///
/// **这是功能的唯一登记处。**服务页上半「应用」按它排；「今天」页的磁贴也从这里
/// 挑——服务页是全集，今天页是挑出来常看的几个。新做好一个原生功能，在
/// [builtinFeatures] 里加一行，不用再找地方塞；用户装的应用各自往 [appFeatures] 里加。
///
/// 已在别处有入口的（电费、用水码在校园卡页，通知在「今天」页）这里也列：搜索时
/// 找得到、点了直接进，与支付宝「全部应用」的做法一样。各标签页本身（课表、校园卡）
/// 不列，底栏已经是它们的入口。
///
/// **分组回答同一个问题：这是校园里哪一块的事。**六组按用得多少排：学业、生活、
/// 场地、资讯、事务、财务。新功能先问它属于哪一块，就知道放哪组；不为凑满一行把
/// 别组的功能挪进来（财务组只有两个，那一行就空着一半）。组内按列表顺序排。
///
/// [mine] 是用户自己的应用，单独排在最上面，不算校园里的哪一块。
enum FeatureGroup { mine, study, life, spaces, news, affairs, finance }

class AppFeature {
  const AppFeature({
    required this.id,
    required this.group,
    required this.icon,
    required this.label,
    required this.open,
    this.openItem,
    this.studentOnly = false,
    this.pinnable = true,
    this.offBarOnly = false,
    this.menu,
    this.unfinished = false,
    this.faded = false,
    this.listed = true,
  });

  /// 认它用的名字。也是「今天」页上同一个功能那块磁贴的名字，见 [todayTiles]。
  final String id;

  final FeatureGroup group;
  final IconData icon;
  final String Function(L10n) label;

  /// 打开它。多数是推一页，用水码、网费是一张底部面板。
  final Future<void> Function(BuildContext) open;

  /// 直接打开其中一项，日程与待办里点某一项时用（`AgendaItem.openId`）。没有就只能打开功能。
  final Future<void> Function(BuildContext, String id)? openItem;

  /// 只有学生身份有（评教）。别的身份在服务页、搜索、磁贴库与助手里都看不到它。
  final bool studentOnly;

  /// 能不能在服务页长按固定到「今天」。为 true 的，[todayTiles] 里必须有同名的
  /// 磁贴，测试逐个查。没有磁贴的写 false，长按就不出菜单。
  final bool pinnable;

  /// 默认在底栏上的功能（课表、校园卡）：放在底栏上时服务页不再列，从底栏拿掉以后
  /// 服务页里才有它（设置 › 底栏）。
  final bool offBarOnly;

  /// 长按弹出的菜单（不能固定到「今天」的才用，如迷你应用的「管理」）。
  final List<List<RucMenuItem>> Function(BuildContext context)? menu;

  /// 还没做完（制作中的应用）：图标角上标一支笔。
  final bool unfinished;

  /// 停用了的迷你应用：图标和名字变淡。
  final bool faded;

  /// 列不列在服务页、搜索与助手里。要交的材料平时从待办进，不单独列。
  final bool listed;

  bool availableTo(StudyLevel? level) =>
      !studentOnly || level == StudyLevel.undergraduate || level == StudyLevel.graduate;
}

String _featureId(AppFeature feature) => feature.id;

/// 服务页的应用。读用 `AppEntries`（lib/ui/entries.dart）。
const appFeatures = ListMethod<void, AppFeature>(
  'app.features@1',
  id: _featureId,
  policy: ServicePolicy(provide: Trust.user, userIntercept: InterceptMode.none),
);

Future<void> _push(BuildContext context, Widget page) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => page));

final builtinFeatures = <AppFeature>[
  AppFeature(
    id: 'timetable',
    group: FeatureGroup.study,
    icon: Icons.calendar_view_week_rounded,
    label: (l10n) => l10n.tabTimetable,
    open: (context) => _push(context, AppPages.agenda(const TimetablePage())),
    pinnable: false,
    offBarOnly: true,
  ),
  AppFeature(
    id: 'todos',
    group: FeatureGroup.study,
    icon: Icons.check_circle_outline_rounded,
    label: (l10n) => l10n.todosTitle,
    open: (context) => _push(context, AppPages.todos(const TodosPage())),
  ),
  AppFeature(
    id: 'handin',
    group: FeatureGroup.study,
    icon: Icons.description_outlined,
    label: (l10n) => l10n.handinKind,
    open: (context) => _push(context, AppPages.todos(const TodosPage())),
    openItem: HandinPage.open,
    pinnable: false,
    listed: false,
  ),
  // 不在服务页列出：待办里的一项作业点开时用。
  AppFeature(
    id: 'obe',
    group: FeatureGroup.study,
    icon: Icons.description_outlined,
    label: (l10n) => l10n.obeName,
    open: (context) => _push(context, AppPages.myCourses(const MyCoursesPage())),
    openItem: ObeHomeworkPage.open,
    studentOnly: true,
    pinnable: false,
    listed: false,
  ),
  AppFeature(
    id: 'grades',
    group: FeatureGroup.study,
    icon: Icons.grading_rounded,
    label: (l10n) => l10n.gradesTitle,
    open: (context) => _push(context, AppPages.grades(const GradesPage())),
  ),
  AppFeature(
    id: 'exams',
    group: FeatureGroup.study,
    icon: Icons.edit_calendar_rounded,
    label: (l10n) => l10n.examsTitle,
    open: (context) => _push(context, AppPages.exams(const ExamsPage())),
  ),
  AppFeature(
    id: 'library',
    group: FeatureGroup.study,
    icon: Icons.local_library_rounded,
    label: (l10n) => l10n.libraryTitle,
    open: (context) => _push(context, AppPages.library(const LibraryPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'evaluation',
    group: FeatureGroup.study,
    icon: Icons.rate_review_rounded,
    label: (l10n) => l10n.evaluationTitle,
    open: (context) => _push(context, AppPages.evaluation(const EvaluationPage())),
    studentOnly: true,
  ),
  AppFeature(
    id: 'courseSearch',
    group: FeatureGroup.study,
    icon: Icons.manage_search_rounded,
    label: (l10n) => l10n.featureCourseSearch,
    open: (context) => _push(context, AppPages.courseSearch(const CourseSearchPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'freeRooms',
    group: FeatureGroup.study,
    icon: Icons.meeting_room_rounded,
    label: (l10n) => l10n.freeRoomsTitle,
    open: (context) => _push(context, AppPages.freeRooms(const FreeRoomsPage())),
  ),
  AppFeature(
    id: 'creditProgress',
    group: FeatureGroup.study,
    icon: Icons.donut_large_rounded,
    label: (l10n) => l10n.featureCreditProgress,
    open: (context) => _push(context, AppPages.creditProgress(const CreditProgressPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'myCourses',
    group: FeatureGroup.study,
    icon: Icons.menu_book_rounded,
    label: (l10n) => l10n.myCoursesTitle,
    open: (context) => _push(context, AppPages.myCourses(const MyCoursesPage())),
    studentOnly: true,
    pinnable: false,
  ),
  AppFeature(
    id: 'card',
    group: FeatureGroup.life,
    icon: Icons.credit_card_rounded,
    label: (l10n) => l10n.tabCard,
    open: (context) => _push(context, AppPages.card(const CardPage(active: true))),
    pinnable: false,
    offBarOnly: true,
  ),
  AppFeature(
    id: 'power',
    group: FeatureGroup.life,
    icon: Icons.bolt_rounded,
    label: (l10n) => l10n.featureElectricity,
    open: (context) => _push(context, AppPages.power(const ElectricityPage())),
  ),
  AppFeature(
    id: 'netFee',
    group: FeatureGroup.life,
    icon: Icons.wifi_rounded,
    label: (l10n) => l10n.netFeeTitle,
    open: NetFeeSheet.open,
    pinnable: false,
  ),
  AppFeature(
    id: 'waterCode',
    group: FeatureGroup.life,
    icon: Icons.water_drop_rounded,
    label: (l10n) => l10n.cardWaterCode,
    open: WaterCodeSheet.open,
  ),
  AppFeature(
    id: 'repair',
    group: FeatureGroup.life,
    icon: Icons.build_rounded,
    label: (l10n) => l10n.repairTitle,
    open: (context) => _push(context, AppPages.repair(const RepairPage())),
    openItem: RepairPage.openTicket,
  ),
  AppFeature(
    id: 'hospital',
    group: FeatureGroup.life,
    icon: Icons.local_hospital_rounded,
    label: (l10n) => l10n.hospitalTitle,
    open: (context) => _push(context, AppPages.hospital(const HospitalPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'canteen',
    group: FeatureGroup.life,
    icon: Icons.restaurant_rounded,
    label: (l10n) => l10n.canteenTitle,
    open: (context) => _push(context, AppPages.canteen(const CanteenPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'booking',
    group: FeatureGroup.spaces,
    icon: Icons.event_seat_rounded,
    label: (l10n) => l10n.featureBooking,
    open: (context) => _push(context, AppPages.booking(const BookingPage())),
  ),
  // 成长空间是学生社区里的研讨室、活动室等，在办事大厅的预约模块里，与「预约空间」
  // 背后的几套系统不是一处，单列一个入口。大厅标识 3 取自办事大厅里指向它的那项事项
  // （「中关村校区学生社区成长空间预约」）的链接。
  AppFeature(
    id: 'communitySpace',
    group: FeatureGroup.spaces,
    icon: Icons.groups_rounded,
    label: (l10n) => l10n.featureCommunitySpace,
    open: (context) => _push(context, AppPages.reserveHall.of(ReserveHallPage(hallId: 3, title: L10n.of(context).featureCommunitySpace), data: 3)),
    pinnable: false,
  ),
  AppFeature(
    id: 'sports',
    group: FeatureGroup.spaces,
    icon: Icons.fitness_center_rounded,
    label: (l10n) => l10n.sportsTitle,
    open: (context) => _push(context, AppPages.sports(const SportsPage())),
  ),
  AppFeature(
    id: 'reservations',
    group: FeatureGroup.spaces,
    icon: Icons.event_note_rounded,
    label: (l10n) => l10n.bookingMine,
    open: (context) => _push(context, AppPages.reservations(const MyReservationsPage())),
  ),
  AppFeature(
    id: 'mail',
    group: FeatureGroup.news,
    icon: Icons.mail_outline_rounded,
    label: (l10n) => l10n.mailFeature,
    open: (context) => _push(context, AppPages.mail(const MailboxPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'notices',
    group: FeatureGroup.news,
    icon: Icons.campaign_rounded,
    label: (l10n) => l10n.cardNotices,
    open: (context) => _push(context, AppPages.notices(const NoticeListPage())),
  ),
  AppFeature(
    id: 'news',
    group: FeatureGroup.news,
    icon: Icons.newspaper_rounded,
    label: (l10n) => l10n.newsTitle,
    open: (context) => _push(context, AppPages.news(const NewsFeedPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'activities',
    group: FeatureGroup.news,
    icon: Icons.local_activity_rounded,
    label: (l10n) => l10n.featureActivities,
    open: (context) => _push(context, AppPages.activities(const ActivitiesPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'hall',
    group: FeatureGroup.affairs,
    icon: Icons.account_balance_rounded,
    label: (l10n) => l10n.featureHall,
    open: (context) => _push(context, AppPages.hall(const HallPage())),
  ),
  AppFeature(
    id: 'applications',
    group: FeatureGroup.affairs,
    icon: Icons.assignment_rounded,
    label: (l10n) => l10n.hallApplications,
    open: (context) => _push(context, AppPages.applications(const HallApplicationsPage())),
  ),
  AppFeature(
    id: 'visitor',
    group: FeatureGroup.affairs,
    icon: Icons.badge_rounded,
    label: (l10n) => l10n.visitorTitle,
    open: (context) => _push(context, AppPages.visitor(const VisitorPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'fees',
    group: FeatureGroup.finance,
    icon: Icons.receipt_long_rounded,
    label: (l10n) => l10n.feesTitle,
    open: (context) => _push(context, AppPages.fees(const FeesPage())),
    pinnable: false,
  ),
  AppFeature(
    id: 'income',
    group: FeatureGroup.finance,
    icon: Icons.payments_rounded,
    label: (l10n) => l10n.incomeTitle,
    open: (context) => _push(context, AppPages.income(const IncomePage())),
    pinnable: false,
  ),
];

String featureGroupLabel(L10n l10n, FeatureGroup group) => switch (group) {
      FeatureGroup.mine => '我的',
      FeatureGroup.study => l10n.featureGroupStudy,
      FeatureGroup.life => l10n.featureGroupLife,
      FeatureGroup.spaces => l10n.featureGroupSpaces,
      FeatureGroup.news => l10n.featureGroupNews,
      FeatureGroup.affairs => l10n.featureGroupAffairs,
      FeatureGroup.finance => l10n.featureGroupFinance,
    };

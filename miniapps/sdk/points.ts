// 由 lib/plugins/plugin_types.dart 生成，不要手改。改了 Dart 那边以后重新生成：
//   UPDATE_TYPES=1 flutter test test/plugins/plugin_types_test.dart

/** 课表上的一节课（课表周网格上的一块、按天看的一行）。color 是这门课的颜色，用在 <Box bg={lesson.color}>，里面的字自动用配套的字色。 */
export interface Lesson {
  /** 课程名 */
  name: string;
  /** 教室，没有时是空的 */
  room: string;
  /** 老师，几位之间用顿号隔开 */
  teachers: string;
  /** 星期几，1 是星期一 */
  weekday: number;
  /** 从第几节 */
  fromPeriod: number;
  /** 到第几节 */
  toPeriod: number;
  /** 是哪门课，同 timetable() 与 data.timetable@1 里课的 id，每周都一样；课表里没有这门课时没有 */
  course?: string;
  /** 课程代码 */
  code?: string;
  /** 哪一天的课，YYYY-MM-DD；认一节课用 course + date + fromPeriod */
  date?: string;
  /** 第几周 */
  week?: number;
  color?: "course0" | "course1" | "course2" | "course3" | "course4" | "course5" | "course6" | "course7" | "course8" | "course9" | "course10" | "course11" | "course12" | "course13" | "course14" | "course15" | "course16" | "course17" | "course18" | "course19";
}

/** Remi 组提示时的输入。features 是开着的功能（名字对说明）。 */
export interface PromptInput {
  /** 此刻，ISO 时间 */
  now: string;
  features: Record<string, string>;
}

/** Remi 提示里的一段。 */
export interface PromptSection {
  /** 这一段的编号，同一编号只出现一次 */
  id: string;
  text: string;
}

/** 一门课每周的一次上课。 */
export interface CourseMeeting {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 星期几，1 是星期一 */
  weekday: number;
  /** 从第几节 */
  fromPeriod: number;
  /** 到第几节 */
  toPeriod: number;
  /** HH:mm。由节次算出，改它不起作用，改节次 */
  start?: string;
  end?: string;
  room: string;
  weeks: number[];
}

/** 课表里的一门课。 */
export interface TimetableCourse {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  code?: string;
  name: string;
  /** 班级名，带班号 */
  className?: string;
  teachers?: string;
  campus?: string;
  meetings: CourseMeeting[];
}

/** 一个学期的课表。 */
export interface TimetableData {
  term: {
    code: string;
    name: string;
  };
  /** 第一周的星期一，YYYY-MM-DD；推不出时没有 */
  firstMonday?: string;
  /** 这学期几周 */
  weeks: number;
  courses: TimetableCourse[];
}

/** 一条日程。 */
export interface ScheduleItem {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 哪一天，YYYY-MM-DD */
  date: string;
  title: string;
  location?: string;
  note?: string;
  /** 「课表」「校历」，自己加的写什么都行 */
  category?: string;
  /** 本地时间，YYYY-MM-DDTHH:mm:ss */
  start: string;
  end: string;
  allDay?: boolean;
}

/** 校园卡余额与状态。 */
export interface CardAccountData {
  /** 余额，单位分 */
  balance: number;
  status: string;
  validUntil: string;
  lastTradeAt?: string;
}

/** 一笔校园卡流水。 */
export interface TradeItem {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 本地时间，YYYY-MM-DDTHH:mm:ss */
  at: string;
  merchant: string;
  kind?: string;
  /** 单位分，支出为负 */
  amount: number;
}

/** 宿舍与剩余电量。 */
export interface DormData {
  /** 没绑宿舍时没有。改它不起作用 */
  building?: string;
  room?: string;
  /** 剩余电量，取不到时没有 */
  kwh?: number;
  pricePerKwh?: number;
}

/** 一门课的成绩。 */
export interface GradeItem {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 学期名 */
  term: string;
  course: string;
  category?: string;
  credits: number;
  /** 学校给的原文，可能是「优秀」「通过」 */
  score: string;
  gradePoint?: number;
  teacher?: string;
}

/** 一件没做完的待办。 */
export interface AgendaTodo {
  id: string;
  /** 做什么、什么事，简短的一句 */
  title: string;
  /** 从哪里来：personal 是用户自己添加的，handin 与 obe 是要交的作业，evaluation 是评教，fees 是欠费，repair 是退回的报修，exams、bookings 是学校的，app:编号 是迷你应用的 */
  source: string;
  /** 截止：YYYY-MM-DD，有钟点的写 YYYY-MM-DDTHH:mm */
  due?: string;
  about: string[];
  /** 是重复的一件里的一次 */
  repeats: boolean;
  /** 已经完成；没完成的不带 */
  done?: boolean;
}

/** 一条日程。 */
export interface AgendaEvent {
  id: string;
  /** 做什么、什么事，简短的一句 */
  title: string;
  /** 从哪里来：personal 是用户自己添加的，handin 与 obe 是要交的作业，evaluation 是评教，fees 是欠费，repair 是退回的报修，exams、bookings 是学校的，app:编号 是迷你应用的 */
  source: string;
  kind: "course" | "exam" | "booking" | "activity" | "visitor" | "calendar" | "other";
  /** YYYY-MM-DDTHH:mm:ss 本地时间；全天的是 YYYY-MM-DD */
  start: string;
  /** 同 start；全天的是最后一天（含） */
  end: string;
  allDay: boolean;
  /** 地点 */
  place?: string;
}

/** 应用列进待办的一件事。 */
export interface GivenTodo {
  /** 应用自己的编号，同一件事每次给同一个 */
  id: string;
  /** 做什么、什么事，简短的一句 */
  title: string;
  /** 截止：YYYY-MM-DD，有钟点的写 YYYY-MM-DDTHH:mm */
  due?: string;
}

/** 应用列进日程的一件事。 */
export interface GivenEvent {
  /** 应用自己的编号，同一件事每次给同一个 */
  id: string;
  /** 做什么、什么事，简短的一句 */
  title: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间；全天的是 YYYY-MM-DD */
  start: string;
  /** 不写按一小时算；全天的写最后一天（含） */
  end?: string;
  allDay?: boolean;
  /** 地点 */
  place?: string;
}

/** 点开的一门课；从某一节课点开的带着那一节。 */
export interface CourseDetail {
  /** 课程名 */
  name: string;
  /** 课的编号，同 timetable() 里课的 id；课表里没有这门课时没有 */
  course?: string;
  /** 课程代码 */
  code?: string;
  /** 班级名，带班号 */
  className?: string;
  /** 老师，几位之间用顿号隔开 */
  teachers: string;
  /** 这一节的教室；从课程清单点开时没有 */
  room?: string;
  /** 点开的是哪一天的课，YYYY-MM-DD；从课程清单点开时没有 */
  date?: string;
  /** 那一天是第几周 */
  week?: number;
  /** 星期几，1 是星期一 */
  weekday?: number;
  /** 从第几节 */
  fromPeriod?: number;
  /** 到第几节 */
  toPeriod?: number;
}

/** 一条学校通知。 */
export interface ListedNotice {
  /** 同 notices.search 的 id */
  id: number;
  title: string;
  /** 发布部门 */
  org: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  publishedAt: string;
  pinned: boolean;
  /** 用户看过 */
  read: boolean;
}

/** 一个校园活动。 */
export interface ActivityItem {
  /** 同 activities.list 的 id */
  id: number;
  name: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  begin: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  end: string;
  /** 没有时是空的 */
  location: string;
}

/** 图书馆、教室等的一条预约，同 bookings.list。 */
export interface BookingItem {
  id: string;
  room: string;
  /** YYYY-MM-DD */
  date: string;
  /** HH:mm */
  from: string;
  /** HH:mm */
  to: string;
  /** 还没用掉、没取消 */
  active: boolean;
  /** 学校给的原话 */
  status: string;
  /** 签到状态，学校给的原话 */
  sign: string;
}

/** 成长空间的一条预约，同 spaces.mine。 */
export interface CommunityBooking {
  id: number;
  /** 房间编号 */
  room: number;
  name: string;
  address: string;
  periods: {
    date: string;
    start: string;
    end: string;
  }[];
  /** 时段，学校给的原话 */
  text: string;
  /** 学校给的原话 */
  status: string;
  cancellable: boolean;
}

/** 办事大厅的一条申请，同 hall.applications。 */
export interface ApplicationItem {
  id: number;
  name: string;
  /** 还在办 */
  ongoing: boolean;
  /** 学校给的原话 */
  status: string;
  /** 当前环节 */
  node?: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  created: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  finished?: string;
  /** 还能撤回 */
  revocable: boolean;
}

/** 一单报修，同 repair.list。 */
export interface RepairItem {
  id: string;
  kind: "network" | "card" | "billing";
  formNo: string;
  state: "processing" | "done" | "returned" | "canceled";
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  created: string;
}

/** 一条访客预约，不含访客电话。 */
export interface VisitorItem {
  id: string;
  /** 访客姓名 */
  name: string;
  purpose: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  start: string;
  /** YYYY-MM-DDTHH:mm:ss 本地时间 */
  end: string;
  /** pending、valid、arrived、expired 等 */
  status: string;
  campus: string;
  gates: string;
}

/** 约的或取消的是哪一处空间、哪几段时间。 */
export interface SpaceAction {
  kind: "room" | "community";
  /** 房间名，不知道时为空 */
  place: string;
  periods: {
    /** YYYY-MM-DD */
    date: string;
    /** HH:mm */
    start: string;
    end: string;
  }[];
  /** 几人用，含本人 */
  people?: number;
}

/** App 里能包住的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */
export interface WrapPoints {
  /** 课表周网格上的一块课。地方小，加的东西要放得下。 */
  'timetable.block@1': Lesson;
  /** 按天看课表时的一节课。 */
  'timetable.lesson@1': Lesson;
  /** 底栏右边 Remi 圆钮里的样子，38 见方。点按、长按录音由 App 管。 */
  'remi.button@1': {
    /** 正在录音 */
    listening: boolean;
  };
  /** 校园卡页横滑第一张：余额。高度固定。 */
  'card.balance@1': CardAccountData;
  /** 校园卡页横滑第二张：宿舍电量。高度固定。 */
  'card.power@1': DormData;
  /** 一笔校园卡流水，校园卡页与流水页共用。 */
  'card.trade@1': TradeItem;
  /** 成绩页的一门课。点开看其余信息由 App 管。 */
  'grades.course@1': GradeItem;
  /** 考试安排页的一场考试。 */
  'exams.exam@1': {
    course: string;
    /** 学校给的原文，如「2026-01-12(08:00-10:00)」 */
    time: string;
    /** 星期几，1 是星期一 */
    weekday: number;
    /** 还没分配考场时没有 */
    room?: string;
    seat?: string;
    /** 和别的考试撞了 */
    conflict: boolean;
  };
  /** 日程页周网格上，课以外的一块（考试、预约、自己添加的日程）。地方小，外面加的东西要放得下。 */
  'agenda.block@1': AgendaEvent;
  /** 按天看日程时，课以外的一条（考试、预约、自己添加的日程、全天的）。 */
  'agenda.event@1': AgendaEvent;
  /** 一件待办，待办页、日程页与各处详情里共用。 */
  'agenda.todo@1': AgendaTodo;
  /** 学校通知列表里的一条。 */
  'notices.item@1': ListedNotice;
  /** 活动列表里的一张卡。 */
  'activities.item@1': ActivityItem;
  /** 「我的预约」里的一条（图书馆、教室等）。 */
  'bookings.item@1': BookingItem;
  /** 成长空间预约记录里的一条。 */
  'spaces.item@1': CommunityBooking;
  /** 「我的申请」里的一条。 */
  'hall.application@1': ApplicationItem;
  /** 报修页的一单。没办完的是高度固定的卡片，加的东西要放得下。 */
  'repair.ticket@1': RepairItem;
  /** 访客预约里的一条。 */
  'visitor.booking@1': VisitorItem;
  /** 今天页。 */
  'page.today@1': null;
  /** 服务页。 */
  'page.services@1': null;
  /** 日程页：课程、考试、预约与自己添加的日程。 */
  'page.timetable@1': null;
  /** 待办页。 */
  'page.todos@1': null;
  /** 我的课程页。 */
  'page.myCourses@1': null;
  /** 邮件页（收件箱）。 */
  'page.mail@1': null;
  /** 成绩页。 */
  'page.grades@1': null;
  /** 考试安排页。 */
  'page.exams@1': null;
  /** 评教页。 */
  'page.evaluation@1': null;
  /** 全校开课查询页。 */
  'page.courseSearch@1': null;
  /** 空教室页。 */
  'page.freeRooms@1': null;
  /** 学分进度页。 */
  'page.creditProgress@1': null;
  /** 校园卡页。 */
  'page.card@1': null;
  /** 付款码页。 */
  'page.paycode@1': null;
  /** 校园卡流水页。 */
  'page.trades@1': null;
  /** 校园卡账单页。 */
  'page.bill@1': null;
  /** 宿舍电费页。 */
  'page.power@1': null;
  /** 报修页。 */
  'page.repair@1': null;
  /** 食堂人流页。 */
  'page.canteen@1': null;
  /** 空间预约页。 */
  'page.booking@1': null;
  /** 体育场馆页。 */
  'page.sports@1': null;
  /** 我的预约页。 */
  'page.reservations@1': null;
  /** 学校通知页。 */
  'page.notices@1': null;
  /** 新闻页。 */
  'page.news@1': null;
  /** 活动页。 */
  'page.activities@1': null;
  /** 办事大厅页。 */
  'page.hall@1': null;
  /** 我的申请页。 */
  'page.applications@1': null;
  /** 访客预约页。 */
  'page.visitor@1': null;
  /** 缴费页。 */
  'page.fees@1': null;
  /** 收入发放页。 */
  'page.income@1': null;
  /** 办事大厅里一处预约大厅的房间列表（成长空间等）。 */
  'page.spaces.hall@1': {
    /** 大厅编号，成长空间是 3 */
    hall: number;
  };
  /** 预约大厅里一间房的预约页。 */
  'page.spaces.room@1': {
    /** 房间编号 */
    room: number;
  };
  /** 办事大厅一个事项的申请表。 */
  'page.hall.apply@1': {
    /** 事项编号，同 hall.matters.search 的 id */
    matter: number;
  };
  /** Remi 的对话页。 */
  'page.remi@1': {
    /** 用户正看着这一页 */
    active: boolean;
    /** 自动任务的编号；主对话没有 */
    task?: string;
  };
}

/** App 里能用 fill 往里放东西的空位：名字对交给你的数据。 */
export interface Slots {
  /** Remi 设置里的一个空位：放这个应用自己的一组设置。 */
  'remi.settings@1': null;
  /** 底栏上方的一个空位（Remi 页没有），放一小条要用户看见的东西，没有就返回 null。会盖住页面内容，用完收起。 */
  'shell.above-bar@1': {
    /** 当前那一格：today、services、card 等 */
    tab: string;
  };
  /** 课表上的一节课（周网格、按天看都有）的标题后面：一个 Badge、图标或几个字。 */
  'timetable.lesson.after-title@1': Lesson;
  /** 课表上的一节课（周网格、按天看都有）里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'timetable.lesson.below-info@1': Lesson;
  /** 课表上的一节课（周网格、按天看都有）的右上角：一个小图标或一两个字。 */
  'timetable.lesson.top-right@1': Lesson;
  /** 课以外的一条日程（周网格、按天看都有）的标题后面：一个 Badge、图标或几个字。 */
  'agenda.event.after-title@1': AgendaEvent;
  /** 课以外的一条日程（周网格、按天看都有）里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'agenda.event.below-info@1': AgendaEvent;
  /** 课以外的一条日程（周网格、按天看都有）的右上角：一个小图标或一两个字。 */
  'agenda.event.top-right@1': AgendaEvent;
  /** 一件待办的标题后面：一个 Badge、图标或几个字。 */
  'agenda.todo.after-title@1': AgendaTodo;
  /** 一件待办里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'agenda.todo.below-info@1': AgendaTodo;
  /** 一条学校通知的标题后面：一个 Badge、图标或几个字。 */
  'notices.item.after-title@1': ListedNotice;
  /** 一条学校通知里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'notices.item.below-info@1': ListedNotice;
  /** 一张活动卡的标题后面：一个 Badge、图标或几个字。 */
  'activities.item.after-title@1': ActivityItem;
  /** 一张活动卡里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'activities.item.below-info@1': ActivityItem;
  /** 「我的预约」里的一条的标题后面：一个 Badge、图标或几个字。 */
  'bookings.item.after-title@1': BookingItem;
  /** 「我的预约」里的一条里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'bookings.item.below-info@1': BookingItem;
  /** 成长空间预约记录里的一条的标题后面：一个 Badge、图标或几个字。 */
  'spaces.item.after-title@1': CommunityBooking;
  /** 成长空间预约记录里的一条里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'spaces.item.below-info@1': CommunityBooking;
  /** 「我的申请」里的一条的标题后面：一个 Badge、图标或几个字。 */
  'hall.application.after-title@1': ApplicationItem;
  /** 「我的申请」里的一条里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'hall.application.below-info@1': ApplicationItem;
  /** 报修页的一单的标题后面：一个 Badge、图标或几个字。 */
  'repair.ticket.after-title@1': RepairItem;
  /** 报修页的一单里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'repair.ticket.below-info@1': RepairItem;
  /** 一条访客预约的标题后面：一个 Badge、图标或几个字。 */
  'visitor.booking.after-title@1': VisitorItem;
  /** 一条访客预约里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'visitor.booking.below-info@1': VisitorItem;
  /** 一笔校园卡流水的标题后面：一个 Badge、图标或几个字。 */
  'card.trade.after-title@1': TradeItem;
  /** 一笔校园卡流水里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'card.trade.below-info@1': TradeItem;
  /** 成绩页的一门课的标题后面：一个 Badge、图标或几个字。 */
  'grades.course.after-title@1': GradeItem;
  /** 成绩页的一门课里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'grades.course.below-info@1': GradeItem;
  /** 考试安排页的一场考试的标题后面：一个 Badge、图标或几个字。 */
  'exams.exam.after-title@1': {
    course: string;
    /** 学校给的原文，如「2026-01-12(08:00-10:00)」 */
    time: string;
    /** 星期几，1 是星期一 */
    weekday: number;
    /** 还没分配考场时没有 */
    room?: string;
    seat?: string;
    /** 和别的考试撞了 */
    conflict: boolean;
  };
  /** 考试安排页的一场考试里面，接在原来的说明下面：一两行字、几个 Badge。 */
  'exams.exam.below-info@1': {
    course: string;
    /** 学校给的原文，如「2026-01-12(08:00-10:00)」 */
    time: string;
    /** 星期几，1 是星期一 */
    weekday: number;
    /** 还没分配考场时没有 */
    room?: string;
    seat?: string;
    /** 和别的考试撞了 */
    conflict: boolean;
  };
  /** 课程详情里的空位：点课表上的一节课、课程清单里的一门课都会打开。 */
  'timetable.course.detail@1': CourseDetail;
  /** 日程详情里的空位（考试、预约、自己添加的日程；课的见 timetable.course.detail@1）。 */
  'agenda.event.detail@1': AgendaEvent;
  /** 待办详情里的空位。只有用户自己的待办有详情，学校系统与应用列的点开是对应的页面。 */
  'agenda.todo.detail@1': AgendaTodo;
  /** 成绩页点开一门课，展开的那几行下面的空位。 */
  'grades.course.detail@1': GradeItem;
  /** 一条学校通知的正文页，固定在底部的空位，不跟着正文滚，放一两行或一个按钮。全文用 notices.get。 */
  'notices.detail@1': {
    id: number;
    title: string;
    /** 发布部门 */
    org: string;
    publishedAt: string;
  };
  /** 活动详情页里的空位，在时间地点下面。 */
  'activities.detail@1': ActivityItem;
  /** 一条申请的详情页里的空位，在处理记录上面。 */
  'hall.application.detail@1': ApplicationItem;
  /** 一单报修的详情页里的空位，在进度下面。 */
  'repair.ticket.detail@1': RepairItem;
  /** 访客预约详情里的空位。 */
  'visitor.booking.detail@1': VisitorItem;
}

/** <Original /> 上能改的字段，只改这一处显示的；没列的组件只能整个变淡。 */
export interface Edits {
  'timetable.block@1': 'name' | 'room' | 'color';
  'timetable.lesson@1': 'name' | 'room' | 'teachers' | 'color';
  'card.trade@1': 'merchant';
  'grades.course@1': 'course' | 'score';
  'exams.exam@1': 'course' | 'time' | 'room';
  'agenda.block@1': 'title' | 'place';
  'agenda.event@1': 'title' | 'place';
  'agenda.todo@1': 'title';
  'notices.item@1': 'title' | 'org';
  'activities.item@1': 'name' | 'location';
  'bookings.item@1': 'room' | 'status';
  'spaces.item@1': 'name' | 'text' | 'status';
  'hall.application@1': 'name' | 'status';
  'repair.ticket@1': never;
  'visitor.booking@1': 'name' | 'purpose';
}

export const SLOTS = new Set<string>(["remi.settings@1","shell.above-bar@1","timetable.lesson.after-title@1","timetable.lesson.below-info@1","timetable.lesson.top-right@1","agenda.event.after-title@1","agenda.event.below-info@1","agenda.event.top-right@1","agenda.todo.after-title@1","agenda.todo.below-info@1","notices.item.after-title@1","notices.item.below-info@1","activities.item.after-title@1","activities.item.below-info@1","bookings.item.after-title@1","bookings.item.below-info@1","spaces.item.after-title@1","spaces.item.below-info@1","hall.application.after-title@1","hall.application.below-info@1","repair.ticket.after-title@1","repair.ticket.below-info@1","visitor.booking.after-title@1","visitor.booking.below-info@1","card.trade.after-title@1","card.trade.below-info@1","grades.course.after-title@1","grades.course.below-info@1","exams.exam.after-title@1","exams.exam.below-info@1","timetable.course.detail@1","agenda.event.detail@1","agenda.todo.detail@1","grades.course.detail@1","notices.detail@1","activities.detail@1","hall.application.detail@1","repair.ticket.detail@1","visitor.booking.detail@1"]);

/** 能在前后插一手的 App 服务：名字对 [参数, 结果]。 */
export interface Services {
  /** Remi 每个会话的系统提示与工具（工具只给名字，可以删、排序，不能加）。 */
  'agent.prompt.session@1': [PromptInput, {
    system: PromptSection[];
    tools: string[];
    turn: PromptSection[];
  }];
  /** Remi 每一问附在用户话后面的几段（时间、刚到的消息之类）。 */
  'agent.prompt.turn@1': [PromptInput, PromptSection[]];
  /** 某个学期的课表。改了它，课表页、日程、上课提醒、小组件、系统日历、Remi 一起变。 */
  'data.timetable@1': [{
    /** 学期代码 */
    term: string;
  }, TimetableData];
  /** 一段日子的日程：课、校历、个人日程。课已经跟着 data.timetable@1 改过，调课改那边。 */
  'data.schedule@1': [{
    /** YYYY-MM-DD */
    from: string;
    /** YYYY-MM-DD，含当天 */
    to: string;
  }, ScheduleItem[]];
  /** 校园卡余额与状态。 */
  'data.card.account@1': [{
  }, CardAccountData];
  /** 校园卡某个月的流水。 */
  'data.card.trades@1': [{
    /** YYYY-MM */
    month: string;
    only: "all" | "spending" | "topUp" | "subsidy" | "transfer";
  }, TradeItem[]];
  /** 宿舍的剩余电量。 */
  'data.card.dorm@1': [{
  }, DormData];
  /** 全部成绩。 */
  'data.grades@1': [{
  }, GradeItem[]];
  /** 没做完的待办。改了它，待办页、日程页、磁贴、Remi 看到的一起变；存着的不变，提醒与桌面小组件照原来的。 */
  'agenda.todos@1': [{
  }, AgendaTodo[]];
  /** 一段日子里课以外的日程：考试、预约、自己添加的。课在 data.timetable@1、data.schedule@1 里改。 */
  'agenda.events@1': [{
    /** YYYY-MM-DD */
    from: string;
    /** YYYY-MM-DD，含当天 */
    to: string;
  }, AgendaEvent[]];
}

/** 能用 provide 往里加自己几项的列表：名字对 [参数, 一项]。 */
export interface Lists {
  'agenda.todos@1': [{
  }, GivenTodo];
  'agenda.events@1': [{
    /** YYYY-MM-DD */
    from: string;
    /** YYYY-MM-DD，含当天 */
    to: string;
  }, GivenEvent];
}

/** 会改学校系统的操作：名字对 [办什么, 办完的结果]。只能看，改了不起作用。 */
export interface Actions {
  /** 预约一处空间。kind 是 room 的为图书馆、教室这类房间，community 的为成长空间。next 是 application 的还要交申请表，unfinished 是因为有一条没交表而没约成。 */
  'action.space.book@1': [SpaceAction, {
    next: "done" | "application" | "unfinished";
  }];
  /** 取消一条空间预约。 */
  'action.space.cancel@1': [SpaceAction, null];
  /** 报名活动。 */
  'action.activity.join@1': [{
    id: number;
    name?: string;
    /** ISO 时间，不带时区 */
    start?: string;
    end?: string;
    location?: string;
  }, {
    /** 学校的答复 */
    message: string;
  }];
  /** 取消活动报名。 */
  'action.activity.leave@1': [{
    registration: number;
  }, {
    /** 学校的答复 */
    message: string;
  }];
  /** 预约访客入校。 */
  'action.visitor.book@1': [{
    campus: string;
    dates: string[];
    visitors: string[];
  }, null];
  /** 取消访客预约，同一次提交的几天、几位一起取消。 */
  'action.visitor.cancel@1': [{
    campus: string;
    date: string;
    visitor: string;
  }, null];
  /** 挂失校园卡。 */
  'action.card.loss.report@1': [{
  }, null];
  /** 解挂校园卡。 */
  'action.card.loss.cancel@1': [{
  }, null];
  /** 保存一门课的评教，提交前可以改。 */
  'action.evaluation.save@1': [{
    batch: string;
    course: string;
    teacher: string;
  }, null];
  /** 提交评教。 */
  'action.evaluation.submit@1': [{
    batch: string;
    courses: string[];
  }, null];
  /** 提交报修。 */
  'action.repair.submit@1': [{
    kind: "network" | "card" | "billing";
  }, null];
  /** 提交办事大厅的申请表，分几步的每一步各一次。 */
  'action.hall.submit@1': [{
    matter: string;
    lastStep: boolean;
  }, {
    /** 办完了；false 是进入下一步 */
    done: boolean;
  }];
  /** 撤回办事大厅的申请。 */
  'action.hall.revoke@1': [{
    id: number;
  }, null];
}

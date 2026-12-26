// 由 lib/plugins/plugin_types.dart 生成，不要手改。改了 Dart 那边以后重新生成：
//   UPDATE_TYPES=1 flutter test test/plugins/plugin_types_test.dart

/** 日程页的一节课。color 是这门课的颜色，用在 <Box bg={lesson.color}>，里面的字自动用配套的字色。 */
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

/** 对话开头的一段资料。facts 是里面的各项（编号对内容），写了的，变了只告诉 Remi 变的那几项；不写，整段重发一遍。 */
export interface OpeningBlock {
  /** 标签名，用小写字母、数字、下划线，不能重复，不能叫 context */
  tag: string;
  /** 标签里的内容 */
  text: string;
  facts?: Record<string, {
    /** 告诉 Remi 变化时怎么叫它，如「记忆 自习」 */
    label: string;
    /** 现在的内容 */
    value: string;
  }>;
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

/** 一场考试。 */
export interface ExamItem {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 哪一批，如「期末考试」；新加的不写归到「自己添加」 */
  batch?: string;
  course: string;
  /** YYYY-MM-DD。学校给的时间读不出时没有 */
  date?: string;
  /** HH:mm */
  from?: string;
  /** HH:mm。学校通常只给开考时刻，这时没有 */
  to?: string;
  /** 学校给的原文。改时间改 date、from、to */
  time?: string;
  /** 开考时刻，由上面几项算出，改它不起作用 */
  start?: string;
  room?: string;
  seat?: string;
  /** 与别的考试撞了时间 */
  conflict?: boolean;
}

/** 一个还没结束的活动。 */
export interface OpenActivity {
  id: number;
  name: string;
  /** 本地时间，YYYY-MM-DDTHH:mm:ss */
  begin: string;
  end: string;
  /** 没有时是空的 */
  location: string;
  campus?: string;
  awardsPoints: boolean;
  /** 学校给的原话 */
  progress: string;
  /** 学校给的原话 */
  registration: string;
  capacity: number;
  registered: number;
}

/** 一个食堂，或食堂的一层。 */
export interface CanteenPlace {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  name: string;
  /** 此刻的人数 */
  current: number;
  /** 历史最高；current 除以它就是多挤 */
  peak: number;
}

/** 一处体育场地的人数。 */
export interface VenueCrowd {
  id: number;
  site: string;
  /** 在哪个馆 */
  venue: string;
  /** 场内人数 */
  inside?: number;
  /** 今天累计进场 */
  today?: number;
}

/** 一栋教学楼的空教室数。 */
export interface BuildingVacancy {
  id: string;
  name: string;
  campus: string;
  /** 空着几间 */
  free: number;
  total: number;
}

/** 一间空着的教室。 */
export interface FreeRoom {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  name: string;
  /** 教室类型，学校给的原话 */
  type: string;
}

/** 一项缴费。 */
export interface FeeItem {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  year: number;
  /** 项目，如「学费」 */
  item: string;
  /** 单位分 */
  due: number;
  /** 单位分 */
  paid: number;
  /** 单位分 */
  refunded?: number;
  /** 减免，单位分 */
  waived?: number;
  /** 还欠多少，单位分；大于 0 会提醒缴费 */
  owed: number;
}

/** 评教的一个批次。 */
export interface EvaluationItem {
  id: string;
  name: string;
  start: string;
  end: string;
}

/** 学分进度。 */
export interface CreditProgress {
  /** 要修满的学分 */
  total: number;
  earned: number;
  /** 在修的学分 */
  studying: number;
  rows: {
    /** 编号，改了别的也照原样留着；新加的不写 */
    id?: string;
    /** 课程类别 */
    name: string;
    /** 这一类最少要修的学分 */
    minimum: number;
    earned: number;
    studying: number;
  }[];
}

/** 一篇新闻。 */
export interface NewsArticle {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 来源的名字 */
  source: string;
  title: string;
  url: string;
  /** YYYY-MM-DD */
  date: string;
}

/** 资讯订阅里的一条。 */
export interface NewsItem {
  id: string;
  /** 来源的编号 */
  source: string;
  title: string;
  url: string;
  /** YYYY-MM-DD */
  date: string;
  /** 来源的名字 */
  label: string;
  /** 用户看过 */
  read: boolean;
}

/** 空闲教室里的一栋楼，某天某个大节的。 */
export interface FreeBuilding {
  id: string;
  name: string;
  campus: string;
  /** 空着几间 */
  free: number;
  total: number;
  /** YYYY-MM-DD */
  date: string;
  /** 第几个大节，从 1 起 */
  period: number;
}

/** 空闲教室里展开一栋楼后的一间。 */
export interface FreeRoomItem {
  name: string;
  /** 教室类型，学校给的原话 */
  type: string;
  /** 楼名 */
  building: string;
  /** YYYY-MM-DD */
  date: string;
  /** 第几个大节，从 1 起 */
  period: number;
}

/** 食堂页里的一处：一个食堂，或展开后的一层。 */
export interface CanteenItem {
  /** 食堂名；一层时带着食堂名，如「东区食堂一层」 */
  name: string;
  /** 此刻的人数 */
  current: number;
  /** 历史最高；current 除以它就是多挤 */
  peak: number;
  /** 是哪个食堂的一层 */
  canteen?: string;
}

/** 一个活动的详情。 */
export interface ActivityPage {
  id: number;
  name: string;
  /** 一句话简介，没有时是空的 */
  summary: string;
  /** 正文，HTML。改过的只留排版：脚本、表单、原来没有的图片会去掉 */
  html: string;
  /** 本地时间，YYYY-MM-DDTHH:mm:ss */
  begin: string;
  end: string;
  /** 没有时是空的 */
  location: string;
  /** 联系方式，学校给的原话 */
  contacts: string;
  needsRegistration: boolean;
  capacity: number;
  /** 报名开始 */
  opens?: string;
  /** 报名截止 */
  closes?: string;
  /** 参与分 */
  points?: number;
  extras: {
    label: string;
    value: string;
  }[];
}

/** 一条活动积分记录。 */
export interface ActivityScore {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 活动的编号 */
  activity: number;
  /** 活动名 */
  name: string;
  /** 活动的类别 */
  category: string;
  /** 为什么得分，学校给的原话 */
  kind: string;
  score: number;
  /** 活动结束的时间，YYYY-MM-DDTHH:mm:ss */
  time: string;
}

/** 一条学校通知的正文。 */
export interface NoticePage {
  id: number;
  title: string;
  /** 发布部门 */
  org: string;
  publishedAt: string;
  /** 正文，HTML。改过的只留排版：脚本、表单、原来没有的图片会去掉 */
  html: string;
  attachments: string[];
}

/** 全校开课里的一门课。 */
export interface OfferedCourse {
  /** 编号，改了别的也照原样留着；新加的不写 */
  id?: string;
  /** 课程代码 */
  code: string;
  name: string;
  /** 班级名 */
  className: string;
  /** 开课单位 */
  department: string;
  category: string;
  credits: number;
  teacher: string;
  /** 没有时是空的 */
  campus: string;
  /** 选了的人数 */
  enrolled: number;
  capacity?: number;
  sessions: {
    /** 星期几，1 是星期一；没有固定时段的没有 */
    weekday?: number;
    firstPeriod?: number;
    lastPeriod?: number;
    /** 哪几周或哪一天，学校给的原话 */
    weeks: string;
    /** 没排教室时是空的 */
    room: string;
  }[];
}

/** 校园卡一个月的账单。 */
export interface CardBill {
  /** 这个月一共花了多少，单位分 */
  total: number;
  items: {
    /** 编号，改了别的也照原样留着；新加的不写 */
    id?: string;
    /** 类别，如「餐饮消费」 */
    category: string;
    /** 单位分 */
    amount: number;
  }[];
}

/** 办事大厅的一个事项。 */
export interface HallMatter {
  id: number;
  name: string;
  departments: string[];
  /** 能在网上办；为 false 的只能线下或扫码办理 */
  online: boolean;
  /** 全校累计访问量，列表按它从多到少排 */
  views: number;
}

/** 这学期的校历。 */
export interface TermCalendar {
  /** 这学期开学那天，YYYY-MM-DD */
  termStart: string;
  /** 放寒暑假那天 */
  breakStart: string;
  milestones: ({
    /** 编号，改了别的也照原样留着；新加的不写 */
    id?: string;
    kind: "exams" | "holiday" | "vacation" | "termStart";
    name: string;
    start: string;
    /** 最后一天，含当天 */
    end: string;
  })[];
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
  /** 只知道几点开始（考试），end 是预留到几点；知道结束时间的不带 */
  endUnknown?: boolean;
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

/** 收件箱里的一封邮件，同 mail.list 列出的。 */
export interface MailItem {
  /** 邮件编号，只给这个应用用 */
  id: string;
  /** 收信的邮箱地址 */
  mailbox: string;
  from: {
    name: string;
    address: string;
  };
  title: string;
  at: string;
  unread: boolean;
  starred: boolean;
  /** 有附件 */
  files: boolean;
  /** 能退订的订阅邮件 */
  subscription: boolean;
}

/** 一项作业。source 是 handin（用户自己添加的要交的材料，用邮件交）或 obe（课程平台上布置的）。 */
export interface Homework {
  /** 同 todos.list 的 id，也交给 openPage('homework', { id }) */
  id: string;
  title: string;
  source: "handin" | "obe";
  /** 课程名；不属于哪门课时没有 */
  course?: string;
  /** 哪门课，同 timetable() 里课的 id；课表里没有这门课时没有 */
  courseId?: string;
  /** 截止，YYYY-MM-DDTHH:mm:ss，或只有日期 YYYY-MM-DD；没有截止为 null */
  due?: string;
  /** 交了，或用户标为已交 */
  done: boolean;
  /** 要求的原文，只在作业的那一页给 */
  text?: string;
}

/** 课程平台上的一个课件。 */
export interface Courseware {
  id: string;
  /** 文件名 */
  name: string;
  /** 课程名 */
  course: string;
  /** 哪门课，同 timetable() 里课的 id；课表里没有这门课时没有 */
  courseId?: string;
  /** 什么时候上传的，YYYY-MM-DDTHH:mm:ss */
  at?: string;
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

/** 写进系统日历的一条。 */
export interface CalendarEvent {
  id: string;
  title: string;
  place?: string;
  /** 日程的备注 */
  notes: string;
  /** 开始，北京时间 */
  start: string;
  /** 结束，北京时间 */
  end: string;
  allDay: boolean;
}

/** 全 App 的颜色。 */
export interface AppColors {
  /** 强调色，#RRGGBB。余额卡、角标等照它推 */
  brand: string;
  /** 页面底色，#RRGGBB */
  background: string;
  /** 卡片底色，#RRGGBB */
  surface: string;
}

/** 「此刻」里的一张卡。 */
export interface NowCard {
  id: string;
  kind: "classes" | "reservations" | "exams" | "evaluation" | "applications" | "money" | "visitors" | "repairs" | "library" | "hospital" | "app";
  /** 是什么，两到四个字，如「上课」「取快递」 */
  label: string;
  /** 主要内容，如「网络与通信 · 立德807」；只有课、预约、考试、评教带着，写了就换掉原来的 */
  title?: string;
  /** 紧急：整张反色，排在最前 */
  urgent: boolean;
  /** 什么时候的事，YYYY-MM-DDTHH:mm:ss */
  at?: string;
}

/** 应用放进「此刻」的一张卡。 */
export interface GivenNowCard {
  /** 应用自己的编号，同一件事每次给同一个 */
  id: string;
  /** 是什么，两到四个字，如「上课」「取快递」 */
  label: string;
  /** 主要内容，如「网络与通信 · 立德807」 */
  title: string;
  /** 紧急：整张反色，排在最前。只给马上要做的事 */
  urgent?: boolean;
  /** 什么时候的事，YYYY-MM-DDTHH:mm。写了就显示还有多久，并按它排先后 */
  at?: string;
  /** 从什么时候起出现，YYYY-MM-DDTHH:mm；不写就一直在 */
  from?: string;
  /** 到什么时候不再出现，YYYY-MM-DDTHH:mm；不写就一直在 */
  until?: string;
}

/** 要发的一条提醒。 */
export interface ReminderItem {
  id: string;
  /** 什么时候发 */
  at: string;
  title: string;
  body: string;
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

/** App 里能改的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */
export interface WrapPoints {
  /** 日程页的一节课，三栏里的一块、展开当天后的一条都是它。三栏里的一块约三分之一屏宽，加的东西要短。 */
  'agenda.lesson@1': Lesson;
  /** Remi 设置里的一个空位：放这个应用自己的一组设置。 */
  'remi.settings@1': null;
  /** 底栏右边 Remi 圆钮里的样子，38 见方。点按、长按录音由 App 管。 */
  'remi.button@1': {
    /** 正在录音 */
    listening: boolean;
  };
  /** 底栏上方的一个空位（Remi 页没有），放一小条要用户看见的东西，没有就返回 null。会盖住页面内容，用完收起。 */
  'shell.above-bar@1': {
    /** 当前那一格：today、services、card 等 */
    tab: string;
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
  /** 日程页里课以外的一条（考试、预约、自己添加的日程），三栏里的一块、展开当天后的一条都是它。三栏里的一块约三分之一屏宽，加的东西要短。 */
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
  /** 邮箱里的一封，只有收件箱里的。一段往来只列最新的一封，数据就是那封的；id 能交给 mail.read、mail.move 等。 */
  'mail.item@1': MailItem;
  /** 「我的课程」与每门课里的一项作业：没交的、已截止的、交了的。待办页、日程页里的那条见 agenda.todo@1。 */
  'courses.homework@1': Homework;
  /** 一门课里的一个课件（课程平台上的）。 */
  'courses.file@1': Courseware;
  /** 资讯订阅里的一条。 */
  'news.item@1': NewsItem;
  /** 空闲教室里的一栋楼。 */
  'rooms.building@1': FreeBuilding;
  /** 空闲教室里展开一栋楼后的一间，是一个小块，加的东西要短。 */
  'rooms.free@1': FreeRoomItem;
  /** 食堂页里的一处：一个食堂，或展开后的一层（带着 canteen）。 */
  'canteen.place@1': CanteenItem;
  /** 体育场馆页里的一处场地。 */
  'sports.venue@1': VenueCrowd;
  /** 课程详情：点日程页的一节课、课程清单里的一门课打开的。 */
  'agenda.lesson.detail@1': CourseDetail;
  /** 日程详情（考试、预约、自己添加的日程；课的见 agenda.lesson.detail@1）。 */
  'agenda.event.detail@1': AgendaEvent;
  /** 待办详情。只有用户自己的待办有详情，学校系统与应用列的点开是对应的页面。 */
  'agenda.todo.detail@1': AgendaTodo;
  /** 成绩页点开一门课，加在展开的那几行下面。 */
  'grades.course.detail@1': GradeItem;
  /** 一条学校通知的正文页。加的固定在底部，不跟着正文滚，放一两行或一个按钮。全文用 notices.get。 */
  'notices.detail@1': {
    id: number;
    title: string;
    /** 发布部门 */
    org: string;
    publishedAt: string;
  };
  /** 活动详情页，加在时间地点下面。 */
  'activities.detail@1': ActivityItem;
  /** 一条申请的详情页，加在处理记录上面。 */
  'hall.application.detail@1': ApplicationItem;
  /** 一单报修的详情页，加在进度下面。 */
  'repair.ticket.detail@1': RepairItem;
  /** 访客预约详情。 */
  'visitor.booking.detail@1': VisitorItem;
  /** 收件箱里一封邮件的正文页。加的固定在底部、回复那一排上面，不跟着正文滚，放一两行或一个按钮。正文用 mail.read。 */
  'mail.item.detail@1': MailItem;
  /** 一项作业的页面：自己添加的要交的材料、课程平台上的作业都是它，加在页面最后。 */
  'courses.homework.detail@1': Homework;
  /** 今天页。 */
  'page.today@1': null;
  /** 服务页。 */
  'page.services@1': null;
  /** 日程页：课程、考试、预约与自己添加的日程。 */
  'page.agenda@1': null;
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
  /** 校医院页：挂号与就诊记录。 */
  'page.hospital@1': null;
  /** 图书馆页：在借的书、续借与检索。 */
  'page.library@1': null;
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
  /** 一项要交的材料：选文件、核对邮件、发送。只加内容用 courses.homework.detail@1。 */
  'page.handin@1': Homework;
  /** 课程平台上的一项作业：要求、附件、交没交。只加内容用 courses.homework.detail@1。 */
  'page.homework@1': Homework;
  /** Remi 的对话页。 */
  'page.remi@1': {
    /** 用户正看着这一页 */
    active: boolean;
    /** 自动任务的编号；主对话没有 */
    task?: string;
  };
}

/** 列表里的一条、日程页的一块里，能往哪几个位置放东西：写成 <Original.AfterTitle>…</Original.AfterTitle>。 */
export interface Places {
  'agenda.lesson@1': 'AfterTitle' | 'BelowInfo' | 'TopRight';
  'card.trade@1': 'AfterTitle' | 'BelowInfo';
  'grades.course@1': 'AfterTitle' | 'BelowInfo';
  'exams.exam@1': 'AfterTitle' | 'BelowInfo';
  'agenda.event@1': 'AfterTitle' | 'BelowInfo' | 'TopRight';
  'agenda.todo@1': 'AfterTitle' | 'BelowInfo';
  'notices.item@1': 'AfterTitle' | 'BelowInfo';
  'activities.item@1': 'AfterTitle' | 'BelowInfo';
  'bookings.item@1': 'AfterTitle' | 'BelowInfo';
  'spaces.item@1': 'AfterTitle' | 'BelowInfo';
  'hall.application@1': 'AfterTitle' | 'BelowInfo';
  'repair.ticket@1': 'AfterTitle' | 'BelowInfo';
  'visitor.booking@1': 'AfterTitle' | 'BelowInfo';
  'mail.item@1': 'AfterTitle' | 'BelowInfo';
  'courses.homework@1': 'AfterTitle' | 'BelowInfo';
  'courses.file@1': 'AfterTitle' | 'BelowInfo';
  'news.item@1': 'AfterTitle' | 'BelowInfo';
  'rooms.building@1': 'AfterTitle' | 'BelowInfo';
  'rooms.free@1': 'AfterTitle' | 'BelowInfo';
  'canteen.place@1': 'AfterTitle' | 'BelowInfo';
  'sports.venue@1': 'AfterTitle' | 'BelowInfo';
}

/** <Original /> 上能改的字段，只改这一处显示的；没列的组件只能整个变淡。 */
export interface Edits {
  'agenda.lesson@1': 'name' | 'room' | 'teachers' | 'color';
  'card.trade@1': 'merchant';
  'grades.course@1': 'course' | 'score';
  'exams.exam@1': 'course' | 'time' | 'room';
  'agenda.event@1': 'title' | 'place';
  'agenda.todo@1': 'title';
  'notices.item@1': 'title' | 'org';
  'activities.item@1': 'name' | 'location';
  'bookings.item@1': 'room' | 'status';
  'spaces.item@1': 'name' | 'text' | 'status';
  'hall.application@1': 'name' | 'status';
  'repair.ticket@1': never;
  'visitor.booking@1': 'name' | 'purpose';
  'mail.item@1': 'title';
  'courses.homework@1': 'title';
  'courses.file@1': 'name';
  'news.item@1': 'title' | 'label';
  'rooms.building@1': 'name';
  'rooms.free@1': 'name';
  'canteen.place@1': 'name';
  'sports.venue@1': 'site' | 'venue';
}

/** 能在前后插一手的 App 服务：名字对 [参数, 结果]。 */
export interface Services {
  /** Remi 每个会话的系统提示与工具（工具只给名字，可以删、排序，不能加）。 */
  'agent.prompt.session@1': [PromptInput, {
    system: PromptSection[];
    tools: string[];
    turn: PromptSection[];
  }];
  /** 对话开头写一次的资料，每段用 tag 包着，如 <memory>。之后每一问再取一遍，变了的才告诉 Remi。很少变、Remi 随时要知道的放这里；每一问都变的用 agent.prompt.turn@1。 */
  'agent.prompt.opening@1': [PromptInput, OpeningBlock[]];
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
  /** 考试安排（本科）。改了它，考试页、日程、提醒、小组件、系统日历、Remi 一起变；研究生没有这份数据，自己的考试用 provide('agenda.events@1') 列。 */
  'data.exams@1': [{
  }, ExamItem[]];
  /** 「我的预约」：图书馆、教室等。能改 room、status、sign，能去掉、换先后，不能新加。 */
  'data.bookings@1': [{
  }, BookingItem[]];
  /** 成长空间的预约记录。能改 name、address、text、status，能去掉、换先后，不能新加。 */
  'data.spaces@1': [{
  }, CommunityBooking[]];
  /** 办事大厅「我的申请」。能改 name、status、node，能去掉、换先后，不能新加。 */
  'data.applications@1': [{
  }, ApplicationItem[]];
  /** 报修单。能去掉、换先后，不能改内容、不能新加。 */
  'data.repairs@1': [{
  }, RepairItem[]];
  /** 访客预约。能改 name、purpose，能去掉、换先后，不能新加。 */
  'data.visitors@1': [{
  }, VisitorItem[]];
  /** 近期的校园活动，不含已经结束的。能改 name、location，能去掉、换先后，不能新加。 */
  'data.activities@1': [{
  }, OpenActivity[]];
  /** 参加过的活动，从晚到早。能改 name、location，能去掉，不能新加。 */
  'data.activities.joined@1': [{
  }, ActivityItem[]];
  /** 学校通知的一页。能改 title、org、pinned，能去掉、换先后，不能新加。keyword 是用户搜的字，没搜是空的。 */
  'data.notices@1': [{
    keyword: string;
    /** 第几页，从 1 起 */
    page: number;
  }, ListedNotice[]];
  /** 食堂此刻的人数。写了 campus 的是这个校区的各个食堂，写了 canteen 的是这个食堂的各层。能改 name、current、peak，能去掉、换先后。 */
  'data.canteens@1': [{
    campus?: "zhongguancun" | "tongzhou";
    /** 食堂名 */
    canteen?: string;
  }, CanteenPlace[]];
  /** 体育场馆此刻的人数。能改 inside、today，能去掉、换先后。 */
  'data.venues@1': [{
  }, VenueCrowd[]];
  /** 某天某个大节各教学楼空着几间教室。能改 name、free、total，能去掉、换先后。 */
  'data.vacancies@1': [{
    /** YYYY-MM-DD */
    date: string;
    /** 第几个大节，从 1 起 */
    period: number;
  }, BuildingVacancy[]];
  /** 一栋楼在某天某个大节空着的教室。 */
  'data.rooms.free@1': [{
    /** YYYY-MM-DD */
    date: string;
    /** 第几个大节，从 1 起 */
    period: number;
    /** 楼名 */
    building: string;
  }, FreeRoom[]];
  /** 缴费项目。改了它，缴费页、待办、提醒一起变。 */
  'data.fees@1': [{
  }, FeeItem[]];
  /** 评教的批次。能改 name，去掉一批就不再提醒评它，不能新加。 */
  'data.evaluations@1': [{
  }, EvaluationItem[]];
  /** 新闻里一个来源的一页。source 是来源的编号，公众号合在一起是 wechat。 */
  'data.news@1': [{
    source: string;
    /** 第几页，从 1 起 */
    page: number;
  }, NewsArticle[]];
  /** 培养方案的学分进度（研究生）。由培养方案、成绩、课表算出，成绩和课表改过的已经算在里面。 */
  'data.credits@1': [{
  }, CreditProgress];
  /** 校历：开学、放假、考试周。改了它，第几周、今天页写的节点一起变。 */
  'data.calendar@1': [{
  }, TermCalendar];
  /** 一个活动的详情。能改 name、summary、html、location、contacts、extras，别的改了不起作用。报名照学校的原样，不受影响。 */
  'data.activity.detail@1': [{
    id: number;
  }, ActivityPage];
  /** 活动积分的记录，从晚到早。总分和各类的分数由它们加出来。能改 name、category、kind、score，能去掉，不能新加。 */
  'data.activities.scores@1': [{
  }, ActivityScore[]];
  /** 一条学校通知的正文。能改 title、org、html，别的改了不起作用。 */
  'data.notice.detail@1': [{
    id: number;
  }, NoticePage];
  /** 全校开课里搜出的一页。term 是学期代码，keyword 没搜是空的。能改 name、className、department、category、teacher、campus，能去掉、换先后，不能新加。 */
  'data.courses@1': [{
    term: string;
    keyword: string;
    /** 第几页，从 1 起 */
    page: number;
  }, OfferedCourse[]];
  /** 校园卡某个月按类别汇总的消费。「本月支出」用的是 total，不会照 items 重算，两处要一起改。 */
  'data.card.bill@1': [{
    /** YYYY-MM */
    month: string;
  }, CardBill];
  /** 办事大厅能办的事项。能改 name、departments、views，能去掉，不能新加；换先后改 views。去掉的，推荐和分类里也不再列。 */
  'data.hall.matters@1': [{
  }, HallMatter[]];
  /** 没做完的待办。改了它，待办页、日程页、磁贴、Remi 看到的一起变；存着的不变，提醒照原来的。用 provide 列进来的会提醒。 */
  'agenda.todos@1': [{
  }, AgendaTodo[]];
  /** 一段日子里课以外的日程：考试、预约、自己添加的。课在 data.timetable@1、data.schedule@1 里改。 */
  'agenda.events@1': [{
    /** YYYY-MM-DD */
    from: string;
    /** YYYY-MM-DD，含当天 */
    to: string;
  }, AgendaEvent[]];
  /** App 要发的一类提醒，发之前过一遍。能去掉、换时刻、改标题和正文，不能加新的。classes 上课、reservations 预约、activities 活动、exams 考试、events 自己添加的日程、todos 待办是排好的一串，改了数据会重新来一遍；balance 余额、power 电量、grades 新成绩、applications 申请、homework 作业、courseware 课件是正要发的一条。要整类换成自己的，用 replace('reminders.…')。 */
  'reminders.list@1': [{
    kind: "classes" | "reservations" | "activities" | "balance" | "power" | "grades" | "applications" | "exams" | "events" | "todos" | "homework" | "courseware" | "library";
  }, ReminderItem[]];
  /** 要写进手机系统日历的一类日程，写之前过一遍：courses 课，exams 考试，personal 自己添加的和应用列的。能去掉、换时间、改标题、地点和备注，不能加新的；要加新的用 provide('agenda.events@1')。只影响系统日历里的样子。 */
  'calendar.events@1': [{
    scope: "courses" | "exams" | "personal";
  }, CalendarEvent[]];
  /** 今天页最上面「此刻」里的几张卡：到点要做的事。只放有始有终、现在就该知道的，不放常驻的信息。自带的几类在今天页放了对应磁贴时不出现。先后由 App 排：紧急的在前，其余按时间。点开应用加的卡就打开应用。 */
  'today.now@1': [{
    /** 今天，YYYY-MM-DD */
    day: string;
  }, NowCard[]];
  /** 全 App 的颜色，深浅两套各来一次。字的颜色不能改，换上的底色上字要读得清：正文不低于 7:1，次要文字与强调色不低于 4.5:1。照 dark 分开写，不要两套用同一组颜色。 */
  'app.colors@1': [{
    /** 是深色主题 */
    dark: boolean;
  }, AppColors];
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
  'today.now@1': [{
    /** 今天，YYYY-MM-DD */
    day: string;
  }, GivenNowCard];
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
  /** 在校医院挂号。 */
  'action.hospital.book@1': [{
    /** 科室 */
    department: string;
    /** 就诊时间，ISO 时间，不带时区 */
    start: string;
  }, null];
  /** 取消校医院的挂号。 */
  'action.hospital.cancel@1': [{
    department: string;
    start: string;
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

/** replace 能整个代替的自带功能。代替 remi.tools.* 的用 action（always: true）给 Remi 自己的做法，代替 remi.skills.* 的用 skill 写自己的一份。services.*（图标）、today.tiles.*（磁贴）、tabs.*（底栏）是位置，换上的是应用自己的图标、tile() 与首页，不用另写。 */
export interface Replaceable {
  /** Remi 的记忆：记住、查、删记忆的工具，对话开头的 <memory>，Remi 设置里「记忆」一组。代替它的应用用 action（always: true）给 Remi 工具，用 after('agent.prompt.opening@1') 放对话开头的内容，用 after('agent.prompt.session@1') 写怎么用。原来记下的内容留着，停用应用就回来。 */
  'remi.memory': true;
  /** Remi 的工具：查某几天的课、日程、考试、预约与待办。 */
  'remi.tools.day_overview': true;
  /** Remi 的工具：添加、修改、完成、删除日程与待办。 */
  'remi.tools.agenda_change': true;
  /** Remi 的工具：查成绩与绩点。 */
  'remi.tools.grades_search': true;
  /** Remi 的工具：搜学校各网站的通知、规章、办事指南。 */
  'remi.tools.campus_search': true;
  /** Remi 的工具：搜索互联网上的网页与学术论文。 */
  'remi.tools.web_search': true;
  /** Remi 的工具：读网页，下载其中的附件和图片，campus_search 和 web_search 查到的靠它读。 */
  'remi.tools.web_fetch': true;
  /** Remi 的工具：查校园卡余额、流水与宿舍电量。 */
  'remi.tools.card_overview': true;
  /** Remi 的工具：查校内外的地点与店铺。 */
  'remi.tools.place_search': true;
  /** Remi 的工具：查两地之间的路线与用时。 */
  'remi.tools.route_plan': true;
  /** Remi 的工具：查天气。 */
  'remi.tools.weather': true;
  /** Remi 的工具：查研讨室、教室等空间哪些时段空着，space_book 预约时要用它查到的编号。 */
  'remi.tools.space_search': true;
  /** Remi 的工具：查办事大厅的事项，hall_fill 填表时要用它查到的编号。 */
  'remi.tools.hall_search': true;
  /** Remi 的工具：查已提交的申请与报修的进度。 */
  'remi.tools.hall_status': true;
  /** Remi 的工具：取消空间预约、活动报名与访客预约。 */
  'remi.tools.booking_cancel': true;
  /** Remi 的工具：建定时或有新记录时运行的自动任务。 */
  'remi.tools.task_create': true;
  /** Remi 的工具：修改任务的时间和要求。 */
  'remi.tools.task_update': true;
  /** Remi 的工具：取消自动任务。 */
  'remi.tools.task_cancel': true;
  /** Remi 的工具：开始制作迷你应用。 */
  'remi.tools.build_app': true;
  /** Remi 的工具：搜邮箱里的邮件。 */
  'remi.tools.mail_search': true;
  /** Remi 的工具：读一封邮件的正文。 */
  'remi.tools.mail_read': true;
  /** Remi 的工具：起草邮件，由用户发送。 */
  'remi.tools.mail_draft': true;
  /** Remi 的工具：预约空间。 */
  'remi.tools.space_book': true;
  /** Remi 的工具：填办事大厅的申请表与报修单。 */
  'remi.tools.hall_fill': true;
  /** Remi 的工具：提交填好的申请。 */
  'remi.tools.hall_submit': true;
  /** Remi 的工具：报名校园活动。 */
  'remi.tools.activity_join': true;
  /** Remi 的工具：查课程的作业、作业要求和课件。 */
  'remi.tools.course_work': true;
  /** Remi 的工具：查培养方案的学分进度。 */
  'remi.tools.degree_progress': true;
  /** Remi 的工具：查缴费、奖助学金与津贴发放。 */
  'remi.tools.finance_overview': true;
  /** Remi 的工具：查食堂与体育场馆此刻的人数。 */
  'remi.tools.crowd_now': true;
  /** Remi 的工具：查空闲教室。 */
  'remi.tools.classroom_free': true;
  /** Remi 的工具：查全校开课。 */
  'remi.tools.course_search': true;
  /** Remi 的工具：查近期活动、已报名的活动与素拓积分。 */
  'remi.tools.activity_search': true;
  /** Remi 的工具：保存用户的常用地点。 */
  'remi.tools.place_save': true;
  /** Remi 的工具：预约访客入校。 */
  'remi.tools.visitor_book': true;
  /** Remi 的工具：校园卡挂失与解挂。 */
  'remi.tools.card_loss': true;
  /** Remi 的工具：填期末评教。 */
  'remi.tools.evaluation_fill': true;
  /** Remi 的工具：提交期末评教。 */
  'remi.tools.evaluation_submit': true;
  /** Remi 的做法说明：预约访客入校。 */
  'remi.skills.visitor-entry': true;
  /** Remi 的做法说明：期末评教。 */
  'remi.skills.course-evaluation': true;
  /** Remi 的做法说明：筛选新记录。 */
  'remi.skills.task-events': true;
  /** Remi 的做法说明：制作 Word、PPT、Excel。 */
  'remi.skills.office-files': true;
  /** 服务页的图标「日程」。 */
  'services.timetable': true;
  /** 服务页的图标「待办」。 */
  'services.todos': true;
  /** 服务页的图标「交材料」。 */
  'services.handin': true;
  /** 服务页的图标「OBE」。 */
  'services.obe': true;
  /** 服务页的图标「成绩」。 */
  'services.grades': true;
  /** 服务页的图标「考试安排」。 */
  'services.exams': true;
  /** 服务页的图标「图书馆」。 */
  'services.library': true;
  /** 服务页的图标「评教」。 */
  'services.evaluation': true;
  /** 服务页的图标「课程查询」。 */
  'services.courseSearch': true;
  /** 服务页的图标「空闲教室」。 */
  'services.freeRooms': true;
  /** 服务页的图标「学分进度」。 */
  'services.creditProgress': true;
  /** 服务页的图标「我的课程」。 */
  'services.myCourses': true;
  /** 服务页的图标「校园卡」。 */
  'services.card': true;
  /** 服务页的图标「电费」。 */
  'services.power': true;
  /** 服务页的图标「缴网费」。 */
  'services.netFee': true;
  /** 服务页的图标「用水码」。 */
  'services.waterCode': true;
  /** 服务页的图标「报修」。 */
  'services.repair': true;
  /** 服务页的图标「校医院」。 */
  'services.hospital': true;
  /** 服务页的图标「食堂热度」。 */
  'services.canteen': true;
  /** 服务页的图标「预约空间」。 */
  'services.booking': true;
  /** 服务页的图标「成长空间」。 */
  'services.communitySpace': true;
  /** 服务页的图标「体育场馆」。 */
  'services.sports': true;
  /** 服务页的图标「我的预约」。 */
  'services.reservations': true;
  /** 服务页的图标「邮箱」。 */
  'services.mail': true;
  /** 服务页的图标「通知公告」。 */
  'services.notices': true;
  /** 服务页的图标「资讯订阅」。 */
  'services.news': true;
  /** 服务页的图标「活动」。 */
  'services.activities': true;
  /** 服务页的图标「办事大厅」。 */
  'services.hall': true;
  /** 服务页的图标「我的申请」。 */
  'services.applications': true;
  /** 服务页的图标「访客预约」。 */
  'services.visitor': true;
  /** 服务页的图标「缴费」。 */
  'services.fees': true;
  /** 服务页的图标「收入」。 */
  'services.income': true;
  /** 今天页的磁贴「建议」，最大 4×2。 */
  'today.tiles.suggestions': true;
  /** 今天页的磁贴「今天的日程」，最大 4×4。 */
  'today.tiles.schedule': true;
  /** 今天页的磁贴「周次」，最大 4×4。 */
  'today.tiles.week': true;
  /** 今天页的磁贴「新成绩」，最大 4×3。 */
  'today.tiles.newGrades': true;
  /** 今天页的磁贴「本周课表」，最大 4×4。 */
  'today.tiles.weekClasses': true;
  /** 今天页的磁贴「最近消费」，最大 4×4。 */
  'today.tiles.spending': true;
  /** 今天页的磁贴「我的预约」，最大 4×3。 */
  'today.tiles.reservations': true;
  /** 今天页的磁贴「一卡通」，最大 4×2。 */
  'today.tiles.balance': true;
  /** 今天页的磁贴「电费」，最大 4×2。 */
  'today.tiles.power': true;
  /** 今天页的磁贴「通知公告」，最大 4×4。 */
  'today.tiles.notices': true;
  /** 今天页的磁贴「待办」，最大 4×3。 */
  'today.tiles.todos': true;
  /** 今天页的磁贴「考试安排」，最大 4×3。 */
  'today.tiles.exams': true;
  /** 今天页的磁贴「评教」，最大 4×3。 */
  'today.tiles.evaluation': true;
  /** 今天页的磁贴「空闲教室」，最大 4×2。 */
  'today.tiles.freeRooms': true;
  /** 今天页的磁贴「体育场馆」，最大 4×2。 */
  'today.tiles.sports': true;
  /** 今天页的磁贴「我的申请」，最大 4×3。 */
  'today.tiles.applications': true;
  /** 今天页的磁贴「成绩」，最大 2×2。 */
  'today.tiles.grades': true;
  /** 今天页的磁贴「办事大厅」，最大 2×2。 */
  'today.tiles.hall': true;
  /** 今天页的磁贴「预约空间」，最大 2×2。 */
  'today.tiles.booking': true;
  /** 今天页的磁贴「用水码」，最大 2×2。 */
  'today.tiles.waterCode': true;
  /** 今天页的磁贴「报修」，最大 2×2。 */
  'today.tiles.repair': true;
  /** 底栏的一格「日程」。 */
  'tabs.timetable': true;
  /** 底栏的一格「校园卡」。 */
  'tabs.card': true;
  /** 底栏的一格「资讯订阅」。 */
  'tabs.news': true;
  /** 日程页里的考试。代替以后用 provide('agenda.events@1') 自己列。 */
  'agenda.sources.exams': true;
  /** 日程页里的预约。代替以后用 provide('agenda.events@1') 自己列。 */
  'agenda.sources.bookings': true;
  /** 待办里的评教。代替以后用 provide('agenda.todos@1') 自己列。 */
  'agenda.sources.evaluation': true;
  /** 待办里的欠费。代替以后用 provide('agenda.todos@1') 自己列。 */
  'agenda.sources.fees': true;
  /** 待办里的报修。代替以后用 provide('agenda.todos@1') 自己列。 */
  'agenda.sources.repair': true;
  /** 待办里要交的材料。代替以后用 provide('agenda.todos@1') 自己列。 */
  'agenda.sources.handin': true;
  /** 待办里 UniCourse+ 的作业。代替以后用 provide('agenda.todos@1') 自己列。 */
  'agenda.sources.obe': true;
  /** 写进系统日历的课。代替以后不再写，要写的用 provide('agenda.events@1') 列。 */
  'calendar.courses': true;
  /** 写进系统日历的考试。代替以后不再写，要写的用 provide('agenda.events@1') 列。 */
  'calendar.exams': true;
  /** 今天页「此刻」里的下一节课。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.classes': true;
  /** 今天页「此刻」里的今天的预约。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.reservations': true;
  /** 今天页「此刻」里的考试。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.exams': true;
  /** 今天页「此刻」里的评教。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.evaluation': true;
  /** 今天页「此刻」里的申请结果。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.applications': true;
  /** 今天页「此刻」里的余额与电量不足。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.money': true;
  /** 今天页「此刻」里的访客。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.visitors': true;
  /** 今天页「此刻」里的报修进度。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.repairs': true;
  /** 今天页「此刻」里的图书到期。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.library': true;
  /** 今天页「此刻」里的校医院的挂号。代替以后用 provide('today.now@1') 说自己的。 */
  'today.now.hospital': true;
  /** 上课提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.classes': true;
  /** 预约提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.reservations': true;
  /** 活动提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.activities': true;
  /** 余额提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.balance': true;
  /** 电量提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.power': true;
  /** 新成绩提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.grades': true;
  /** 申请提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.applications': true;
  /** 考试提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.exams': true;
  /** 日程提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.events': true;
  /** 待办提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.todos': true;
  /** 新作业提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.homework': true;
  /** 新课件提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.courseware': true;
  /** 图书到期提醒：代替以后 App 不再发，由应用用 notify 自己发。 */
  'reminders.library': true;
}

// 由 lib/plugins/plugin_types.dart 生成，不要手改。改了 Dart 那边以后重新生成：
//   UPDATE_TYPES=1 flutter test test/plugins/plugin_types_test.dart

/** 课表上的一节课（课表周网格上的一块、按天看的一行）。 */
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

/** App 里能包住的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */
export interface WrapPoints {
  /** 课表周网格上的一块课。地方小，加的东西要放得下。 */
  'timetable.block@1': Lesson;
  /** 按天看课表时的一节课。 */
  'timetable.lesson@1': Lesson;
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
  /** 今天页。 */
  'page.today@1': null;
  /** 服务页。 */
  'page.services@1': null;
  /** 课表页。 */
  'page.timetable@1': null;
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
}

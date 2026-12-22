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

/** App 里能包住的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */
export interface WrapPoints {
  /** 课表周网格上的一块课。地方小，加的东西要放得下。 */
  'timetable.block@1': Lesson;
  /** 按天看课表时的一节课。 */
  'timetable.lesson@1': Lesson;
  /** Remi 设置里的一个空位：放这个应用自己的一组设置。 */
  'remi.settings@1': null;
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
}

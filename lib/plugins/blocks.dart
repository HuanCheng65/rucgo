/// 页面里能包的块。规则：一个组件画一份服务数据，就登记；交给插件的就是那份服务里的一项
/// （形状见 data_services.dart），插件改过数据的，这里拿到的是改过的。
library;

import '../state/smartcard.dart' show DormPower;
import '../systems/smartcard/smartcard.dart';
import '../systems/undergraduate/exams.dart';
import 'data_services.dart';
import 'ui.dart';

const cardBalanceBlock = WrapPoint<CardAccount>(
  'card.balance@1',
  toJson: cardAccountJson,
  type: {'ref': 'CardAccountData'},
  describe: '校园卡页横滑第一张：余额。高度固定。',
);

const cardPowerBlock = WrapPoint<DormPower>(
  'card.power@1',
  toJson: dormJson,
  type: {'ref': 'DormData'},
  describe: '校园卡页横滑第二张：宿舍电量。高度固定。',
);

const cardTradeBlock = ItemPoint<Trade>(
  'card.trade@1',
  toJson: tradeJson,
  type: {'ref': 'TradeItem'},
  describe: '一笔校园卡流水，校园卡页与流水页共用。',
  edits: ['merchant'],
);

/// 一门课的成绩。course 是 Grade 或 UndergradCourse。
typedef GradeProps = ({String term, Object course});

Object? _gradeRowJson(GradeProps p) => gradeJson(p.course, p.term);

const gradeBlock = ItemPoint<GradeProps>(
  'grades.course@1',
  toJson: _gradeRowJson,
  type: {'ref': 'GradeItem'},
  describe: '成绩页的一门课。点开看其余信息由 App 管。',
  edits: ['course', 'score'],
);

Object? _examJson(Exam e) => {
  'course': e.course,
  'time': e.time,
  'weekday': e.weekday,
  'room': ?e.room,
  'seat': ?e.seat,
  'conflict': e.conflict,
};

const examBlock = ItemPoint<Exam>(
  'exams.exam@1',
  toJson: _examJson,
  type: {
    'course': 'string',
    'time': {'string': '学校给的原文，如「2026-01-12(08:00-10:00)」'},
    'weekday': {'number': '星期几，1 是星期一'},
    'room': {'optional': {'string': '还没分配考场时没有'}},
    'seat': {'optional': 'string'},
    'conflict': {'boolean': '和别的考试撞了'},
  },
  describe: '考试安排页的一场考试。',
  edits: ['course', 'time', 'room'],
);

final tradeSlots = ItemSlots<Trade>('card.trade', cardTradeBlock, '一笔校园卡流水');
final gradeSlots = ItemSlots<GradeProps>('grades.course', gradeBlock, '成绩页的一门课');
final examSlots = ItemSlots<Exam>('exams.exam', examBlock, '考试安排页的一场考试');

const dataBlocks = <WrapPoint<Object?>>[cardBalanceBlock, cardPowerBlock, cardTradeBlock, gradeBlock, examBlock];

const dataBlockSamples = <String, List<Object?>>{
  'card.balance@1': [
    {'balance': 23450, 'status': '正常', 'validUntil': '2027-07-01', 'lastTradeAt': '2026-12-21T12:05:00'},
    {'balance': 80, 'status': '挂失', 'validUntil': '2027-07-01'},
  ],
  'card.power@1': [
    {'building': '知行1楼', 'room': '0101', 'kwh': 8.5, 'pricePerKwh': 0.49},
    <String, Object?>{},
  ],
  'card.trade@1': [
    {'at': '2026-12-21T12:05:00', 'merchant': '东区食堂', 'kind': '消费', 'amount': -1850},
    {'at': '2026-12-20T09:30:00', 'merchant': '银行转账', 'kind': '充值', 'amount': 20000},
  ],
  'grades.course@1': [
    {'term': '2025-2026学年秋季学期', 'course': '并行计算', 'category': '专业必修', 'credits': 3, 'score': '92', 'gradePoint': 4.0, 'teacher': '王老师'},
    {'term': '2025-2026学年秋季学期', 'course': '体育', 'credits': 1, 'score': '通过'},
  ],
  'exams.exam@1': [
    {'course': '高等数学', 'time': '2026-01-12(08:00-10:00)', 'weekday': 1, 'room': '教一1302', 'seat': '18', 'conflict': false},
    {'course': '大学英语', 'time': '2026-01-13(14:00-16:00)', 'weekday': 2, 'conflict': true},
  ],
};

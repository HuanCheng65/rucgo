import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/quick_due.dart';

void main() {
  final now = DateTime(2026, 12, 23, 15, 30); // 星期三

  String? read(String text) {
    final q = quickDue(text, now);
    if (q == null) return null;
    final d = q.due;
    final when = q.nextClass
        ? '课前'
        : d!.at == null
            ? '${d.day!.month}/${d.day!.day}'
            : '${d.at!.month}/${d.at!.day} ${d.at!.hour}:${'${d.at!.minute}'.padLeft(2, '0')}';
    return '$when|${q.title}';
  }

  test('认得的说法', () {
    const cases = {
      '明天交报告': '12/24|交报告',
      '交报告，明天': '12/24|交报告',
      '周五晚上10点前交实验报告': '12/25 22:00|交实验报告',
      '周五晚十点半交实验': '12/25 22:30|交实验',
      '周三还书': '12/23|还书',
      '周一还书': '12/28|还书',
      '下周一 9:00 答辩材料': '12/28 9:00|答辩材料',
      '下周日报名': '1/3|报名',
      '后天3点前回邮件': '12/25 15:00|回邮件',
      '1月5日前提交申请': '1/5|提交申请',
      '十二月三十一号交表': '12/31|交表',
      '今晚取快递': '12/23|取快递',
      '今晚8点取快递': '12/23 20:00|取快递',
      '明晚12点前交': '12/24|交',
      '22:00 前打卡': '12/23 22:00|打卡',
      '下午5点前寄出': '12/23 17:00|寄出',
      '下次课前看第三章': '课前|看第三章',
      '明天前往图书馆': '12/24|前往图书馆',
      '明天': '12/24|明天',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(read(key), value, reason: key);
    }
  });

  test('拿不准的不认', () {
    for (final text in [
      '交报告',
      '每周五值日',
      '整理上周三的笔记',
      '周一到周五打卡',
      '写3点建议',
      '10:00 开会', // 今天这一刻已经过去
      '2月30日交表',
      '明天25点交',
      '本周一补交',
      '看第3章',
    ]) {
      expect(read(text), isNull, reason: text);
    }
  });

  test('像不像好几件事', () {
    for (final s in ['1. 交报告\n2. 填表', '交报告，还有周五还书', '另外把名单填了']) {
      expect(looksLikeSeveral(s), isTrue, reason: s);
    }
    for (final s in ['买牛奶\n', '看看还有没有票', '周五晚上10点前把数据库那个实验报告交了']) {
      expect(looksLikeSeveral(s), isFalse, reason: s);
    }
  });
}

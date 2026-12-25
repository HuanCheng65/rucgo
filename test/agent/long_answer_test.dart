/// Remi Ally 的长内容从哪里分出来收成卡片。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/long_answer.dart';

void main() {
  test('单独一行的标题起都是长内容，前面的留在气泡里', () {
    expect(
      longAnswer('先练仔细阅读。\n\n**六级阅读复习安排**\n第 1 到 8 周。\n第 9 周起。'),
      (lead: '先练仔细阅读。', title: '六级阅读复习安排', body: '第 1 到 8 周。\n第 9 周起。'),
    );
    expect(longAnswer('## 复习安排\n第 1 周')?.title, '复习安排');
  });

  test('句子里的加粗、标题后面还没有内容，都不收', () {
    expect(longAnswer('最要紧的是**周五的讨论室**，今天订。'), isNull);
    expect(longAnswer('先练阅读。\n\n**复习安排**\n'), isNull);
  });

  test('没写标题的，多长都留在气泡里', () {
    expect(longAnswer('一共十九个字左右的一行话在这里写满。\n' * 30), isNull);
  });

  test('全文在卡片里时，另外写的只有标题前面的话或正文第一段', () {
    expect(briefOf('约好了，周四 14:00。'), '约好了，周四 14:00。');
    expect(briefOf('**新入职教师**\n找到 **3 位**。\n\n| 姓名 |\n|---|\n| 甲 |'), '找到 3 位。');
    expect(briefOf('找到 3 位。\n\n**新入职教师**\n详情'), '找到 3 位。');
    expect(briefOf('**新入职教师**\n| 姓名 |\n|---|\n| 甲 |'), '新入职教师');
  });
}

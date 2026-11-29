import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/hall/matter_icons.dart';

void main() {
  test('同一类的事项归到同一类', () {
    expect(matterKind('在学证明'), matterKind('毕业生学历学位证明'));
    expect(matterKind('水暖报修服务'), matterKind('网络故障报修'));
    expect(matterKind('在学证明'), isNot(matterKind('学生教学活动请假')));
  });

  test('先命中的规则说了算', () {
    expect(matterKind('校园卡问题咨询与报修')?.icon, Icons.badge_rounded);
    expect(matterKind('SSL证书申请')?.icon, Icons.lan_rounded);
    expect(matterKind('学生非教学活动离校请假')?.icon, Icons.directions_walk_rounded);
    expect(matterKind('户籍材料原件预约与取用申请')?.icon, Icons.house_rounded);
    expect(matterKind('外汇线下办理预约')?.icon, Icons.flight_rounded);
  });

  test('哪条都没命中的为 null', () {
    expect(matterKind('校区文件传递申请'), isNull);
  });
}

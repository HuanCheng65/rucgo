import 'package:flutter/material.dart';

/// 办事事项的一类：图标与课表色板里的一格。同一类的事项长得一样，列表里一眼能分出
/// 「证明」「请假」「报修」；专题色块按同一规则取色，户籍专题与户籍事项同色。常见的
/// 几类（证明、学籍、户籍、出国、预约）色相相隔最远，并排也分得开。
///
/// 图标一律用 Material 的实心圆角款，与服务页的入口一致；线框款混进来会显得轻重不一。
typedef MatterKind = ({IconData icon, int tint});

/// 按名称里的关键词归类，从上往下第一条命中的算数；顺序有讲究：「校园卡问题咨询与
/// 报修」先归校园卡，「SSL证书申请」先归网络而不是证明，「毕业生统招统分证明」先归
/// 证明，「离校请假」先归请假而不是学籍。2026-11-29 学校 82 个事项名里命中 77 个。
const _rules = <(List<String>, MatterKind)>[
  (['校园卡', '学生证'], (icon: Icons.badge_rounded, tint: 0)),
  (['账号', '邮箱', 'VPN', 'SSL', '应用备案', '上线', '软件', '上网'], (icon: Icons.lan_rounded, tint: 12)),
  (['证明', '证书', '验伪'], (icon: Icons.verified_rounded, tint: 14)),
  (['请假'], (icon: Icons.directions_walk_rounded, tint: 5)),
  (['住宿', '调宿'], (icon: Icons.hotel_rounded, tint: 11)),
  (['户籍', '落户'], (icon: Icons.house_rounded, tint: 3)),
  (['出国', '外汇'], (icon: Icons.flight_rounded, tint: 17)),
  (['盖章', '用印', '印章', '签章'], (icon: Icons.approval_rounded, tint: 1)),
  (['意见'], (icon: Icons.feedback_rounded, tint: 19)),
  (['报修', '故障', '问题'], (icon: Icons.build_rounded, tint: 4)),
  (['学籍', '档案', '离校', '毕业'], (icon: Icons.school_rounded, tint: 7)),
  (['预约', '预定', '场地', '空间'], (icon: Icons.event_rounded, tint: 9)),
  (['缴费', '交费', '充值'], (icon: Icons.payments_rounded, tint: 2)),
  (['贷学金'], (icon: Icons.savings_rounded, tint: 18)),
  (['社团', '团支部', '学生组织'], (icon: Icons.groups_rounded, tint: 15)),
  (['报名', '训练营'], (icon: Icons.how_to_reg_rounded, tint: 8)),
];

/// 事项归哪一类；哪条都没命中的为 null，由调用方画首字。
MatterKind? matterKind(String name) {
  for (final (words, kind) in _rules) {
    if (words.any(name.contains)) return kind;
  }
  return null;
}

/// 内置的 skill：某类任务专门的知识、流程和示例，放在工作区的 /skills 下，一份一个
/// `SKILL.md`。系统提示里只列名称和描述（见 [skillIndex]），用得上时模型自己读全文。
///
/// 顺序与文字都固定：索引是系统提示的一部分，变一个字前缀缓存就要重算。
class Skill {
  const Skill({required this.name, required this.description, required this.body, this.tools = const {}});

  /// 文件夹名，只用小写字母、数字和连字符。
  final String name;

  /// 做什么、什么时候用。写进系统提示的索引。
  final String description;

  /// 正文（Markdown），不含开头的 frontmatter。
  final String body;

  /// 讲的是哪几个工具：find_tools 查到它们时附上全文，不用另读一次。
  final Set<String> tools;

  String get path => '/skills/$name/SKILL.md';

  /// 放进 /skills 的全文：frontmatter（name、description）加正文。
  String get file => '---\nname: $name\ndescription: $description\n---\n\n$body';
}

const builtinSkills = [
  Skill(
    name: 'visitor-entry',
    description:
        '预约访客入校（人大通）。用户要让朋友、家人或其他校外人员进校，或问往期访客、哪天能约、走哪个校门时使用。',
    tools: {'visitor_book'},
    body: '''
# 预约访客入校

访客的姓名、手机号、证件号会提交给学校审核，填错会导致访客无法进校，所以只能来自用户的原话或往期访客。

## 步骤

1. **查询可选项。** 调用 visitor_book，不传 visitors。返回校区、事由和往期访客（pv_ 编号）。校区只有一个，或传了 campus 时，还会返回校门、可约天数 days、是否需要审批 needs_approver。
2. **对照用户的话，列出还缺什么。** 需要：访客、日期、校区、校门、事由。needs_approver 为 true 时还需要审批人。只有一个可选值的项目不用问，也不用传。
3. **一次问清。** 只缺一项且有现成选项时用 ask_user；缺几项，或缺姓名、手机号、证件号时，在回答里一次问完。用户说「上次那位」而往期访客不止一位时，用 ask_user 让用户选。
4. **预约。** 传入全部参数。同一批访客来几天，放在一次调用里。用户说过来做什么的，选意思最接近的事由，不用再问；完全没有提到时才问，不要代选。

## 示例

用户说「周六我爸妈来学校看我」，往期访客里没有他们：

> 请提供两位访客的姓名、手机号和身份证号。从东门还是西门进校？

用户说「还是上次那个同学，明天来找我玩」，往期访客只有 pv_1，校区、校门各只有一个：

```js
return await tools.visitor_book({
  visitors: [{ past: "pv_1" }],
  dates: ["2026-12-24"],
  purpose: "探亲访友"   // 取自第 1 步返回的 purposes
})
```

## 需要告诉用户的情况

- 日期超出可约天数：说明最远可约到哪天。
- 需要审批：说明审批通过后才生效。
- 往期访客没有证件类型记录：请用户在访客页办理。
''',
  ),
  Skill(
    name: 'course-evaluation',
    description:
        '期末评教：查看待评课程、按用户说的档位填写、提交。用户说评教、给老师打分、写评语，或问还有哪些课没评时使用。',
    tools: {'evaluation_fill', 'evaluation_submit'},
    body: '''
# 期末评教

评价和评语代表用户本人的意见，提交后不能修改，所以档位和评语都以用户的原话为准，填写与提交分两步进行。

## 步骤

1. **查询。** 调用 evaluation_fill，不传 ratings。返回各门课（pj_ 编号）的状态和可选档位 levels。
2. **确定档位。** 「都给满分」「都非常满意」对应最高档，course 传 "all"。用户只评价了部分课程时，只填这几门，其余的用 ask_user 问。
3. **填写。** 调用 evaluation_fill 并传入 ratings。评语照抄用户的原话，用户没有说就不传。这一步只保存草稿。
4. **检查结果。** missing 是必填但缺少的评语，问用户要写什么；not_saved 是没有保存的课和原因，如实告诉用户。
5. **提交。** 用户明确说「提交」「交了吧」时才调用 evaluation_submit。只说「评一下」「填一下」时停在第 3 步，并说明尚未提交。

## 示例

用户说「评教都给满分，数据库老师写讲课很清楚」，查询得到 levels 为「非常满意、满意、一般」，数据库是 pj_2：

```js
return await tools.evaluation_fill({ ratings: [
  { course: "pj_2", level: "非常满意", comment: "讲课很清楚" },
  { course: "all", level: "非常满意" }
] })
```

"all" 指其余还没有保存的课，不包括单独指定的。

## 无法代填的情况

要求各项不能都选同一档、有必答多选题、不按指标打分的，请用户在评教页填写。不要为了通过检查而替用户改变某一项的档位。
''',
  ),
  Skill(
    name: 'task-events',
    description:
        '自动任务中「有新记录时」的筛选写法。用户只关心其中一部分时使用，例如超过 50 元的消费、奖学金通知、某门课的成绩、某个申请的进展。',
    body: '''
# 筛选新记录

在 task_create 的 wake 中写 {"event": 类别, "filter": {字段: 条件}}。多个字段需要同时满足。

条件有三种：
- 相等：直接写值
- 包含：{"contains": "词"} 或 {"contains": ["词1", "词2"]}，满足任意一个即可
- 范围：{"min": 数, "max": 数}，包含两端，可以只写一个

| 类别 | 字段 |
|---|---|
| card.trade 校园卡流水 | merchant 商户；kind 类别，如「持卡人消费」「充值」；amount 金额 |
| notice 门户通知 | title 标题；org 发布单位 |
| grade 成绩 | term 学期；course 课程；score 分数 |
| booking 预约 | room 房间；status 状态；was 变化前的状态 |
| application 办事申请 | name 事项；status 状态；was 变化前的状态 |
| repair 报修 | status 状态：processing、done、returned、canceled；was 变化前的状态 |

amount 的单位是分，支出为负数。金额越大，数值越小，所以「超过 50 元」用 max。

## 示例

- 每笔超过 50 元的消费：{"event": "card.trade", "filter": {"amount": {"max": -5001}}}
- 奖学金或助学金通知：{"event": "notice", "filter": {"title": {"contains": ["奖学金", "助学金"]}}}
- 报修完成：{"event": "repair", "filter": {"status": "done"}}

## 需要告诉用户的情况

App 大约每两小时查询一次新记录，本科成绩只在打开 App 时查询。用户期望立即收到通知时，说明这一点。
''',
  ),
];

/// 系统提示里的索引：每份一行，名称、描述与路径。
String skillIndex([List<Skill> skills = builtinSkills]) => [for (final s in skills) '- ${s.name}：${s.description}（${s.path}）'].join('\n');

/// 挂到 /skills 的文件，键是相对 /skills 的路径。
Map<String, String> skillFiles([List<Skill> skills = builtinSkills]) => {for (final s in skills) '${s.name}/SKILL.md': s.file};

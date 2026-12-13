/// 内置的做法说明（skill）：不常用的事怎么办，放在工作区的 /skills 下，一份一个
/// `SKILL.md`。系统提示里只列名字和一句话（见 [skillIndex]），要办时模型自己读全文。
///
/// 顺序与文字都固定：索引是系统提示的一部分，变一个字前缀缓存就要重算。
class Skill {
  const Skill({required this.name, required this.description, required this.body});

  /// 文件夹名，只用小写字母、数字和连字符。
  final String name;

  /// 一句话：什么时候读它。写进系统提示的索引。
  final String description;

  /// 正文（Markdown），不含开头的 frontmatter。
  final String body;

  String get path => '/skills/$name/SKILL.md';

  /// 放进 /skills 的全文：frontmatter（name、description）加正文。
  String get file => '---\nname: $name\ndescription: $description\n---\n\n$body';
}

const builtinSkills = [
  Skill(
    name: 'visitor-entry',
    description: '替朋友、家人预约访客入校（人大通）',
    body: '''
# 访客入校

用 visitor_book。它不在工具列表里：先用 find_tools 查「访客」拿到参数，再在 run_code 里用 tools.visitor_book(...) 调用。

1. 先不给 visitors 调一次，看可选的校区、校门、事由、要不要审批，以及往期访客（编号 pv_）。
2. 访客的姓名、手机号、证件号只能来自用户的原话或往期访客，不能编。用户说「上次那位」时，先列出往期访客，再用 ask_user 让用户选。
3. 日期按 <context> 换算成 YYYY-MM-DD，只能约规则里 days 天以内的，可以一次约几天。
4. 校区、校门只有一个可选时不用给；有几个、用户又没说时，用 ask_user 问。
5. 事由取 purposes 之一，选「其他」时在 purpose_detail 里写明。
6. 结果里 needs_approver 为 true 时要给审批人，用 ask_user 从 approvers 里问。
7. 缺的会写在 missing 里，一次问清再调用。

结果：booked 为 true 是已经约下，卡片上有「取消预约」；有 waiting_for_user 是放到了待确认卡片上，照实说，不要说已经约好。取消访客预约用 booking_cancel。
''',
  ),
  Skill(
    name: 'card-loss',
    description: '校园卡挂失、解挂',
    body: '''
# 校园卡挂失、解挂

用 card_loss。它不在工具列表里：先用 find_tools 查「挂失」拿到参数，再在 run_code 里调用。

- 只按用户的原话办：说卡丢了、要挂失，action 为 report；说卡找到了、要解挂，action 为 cancel。
- 用户只是问卡现在是什么状态时不调用它，用 card_overview 查。
- 已经是那个状态的不会重复办，结果会说明。

结果：done 为 true 是已经办了，卡片上能撤回；有 waiting_for_user 是放到了待确认卡片上，照实说。
''',
  ),
  Skill(
    name: 'course-evaluation',
    description: '本科期末评教：按用户说的档位保存、提交',
    body: '''
# 本科评教

用 evaluation_fill 和 evaluation_submit。它们不在工具列表里：先用 find_tools 查「评教」拿到参数，再在 run_code 里调用。

1. 先不给 ratings 调一次 evaluation_fill，列出这一批要评的课（编号 pj_）、各门评到哪了、可选的档位 levels。
2. 档位只按用户的原话定：「都给满分」「都非常满意」取最高档。用户没说怎么评的课不要给，用 ask_user 问。
3. 评语只写用户的原话，用户没说就不给。有必填的填空题而用户没给评语时，结果会写在 missing 里，再问用户。
4. evaluation_fill 只保存、不提交，保存后还能改。已保存的课要改时带 overwrite 为 true，只在用户要求改时这样做。
5. 用户明确要求提交时才调用 evaluation_submit；只说「评一下」「填一下」的只保存。提交后不能再改。
6. 要求各项不能都选同一档、或有必答多选题的课，助手填不了，结果会说明，这时请用户在评教页里自己填。

结果：submitted 为 true 是已经提交；有 waiting_for_user 是放到了待确认卡片上，照实说。
''',
  ),
];

/// 系统提示里的索引：每份一行，路径加一句话。
String skillIndex([List<Skill> skills = builtinSkills]) => [for (final s in skills) '- ${s.path}：${s.description}'].join('\n');

/// 挂到 /skills 的文件，键是相对 /skills 的路径。
Map<String, String> skillFiles([List<Skill> skills = builtinSkills]) => {for (final s in skills) '${s.name}/SKILL.md': s.file};

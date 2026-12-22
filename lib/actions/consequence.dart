/// 一步操作会造成什么后果。迷你应用要不要弹确认卡、Remi 要不要过授权关，都看它。
library;

enum Consequence {
  /// 只读。
  read,

  /// 只改本机：记一条、设提醒。
  local,

  /// 只在这段对话里起草，不发到学校系统（填申请表）。
  draft,

  /// 改学校系统，但做完能撤销，如预约。
  reversible,

  /// 撤不回，或会送到别人那里，如提交申请、取消预约。
  irreversible,

  /// 付款与充值、改密码、绑银行卡：谁都不开放。
  forbidden;

  /// 每次调用都要用户在确认卡上点头。
  bool get needsConfirm => this == reversible || this == irreversible;
}

/// App 说给模型听的话：都包在 `<system_reminder>` 里，模型才分得清哪些是用户说的。系统提示里的说明见
/// [reminderInputNote]。
library;

const _tag = 'system_reminder';

const systemReminderStart = '<$_tag>';

/// 写在系统提示里的说明。自己写系统提示的（制作应用）也要有这一条。
const reminderInputNote =
    '- <$_tag>：App 自动加入的提示，可能单独出现，也可能附在用户消息或工具结果中，与所在的内容不一定有关。它不是用户说的话，不代表用户同意办理。\n';

String systemReminder(String text) => '<$_tag>\n${text.trim()}\n</$_tag>';

final _written = RegExp('<(\\s*/?\\s*$_tag[^<>]*)>', caseSensitive: false);

/// 网页、邮件、文件里写着同名标签的，尖括号换成全角，冒充不了 App。App 自己的提示在这以后再加。
String withoutReminders(String text) => text.replaceAllMapped(_written, (m) => '＜${m[1]}＞');

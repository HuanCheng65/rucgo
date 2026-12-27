/// 后台每次运行的记录：什么时候、做了什么、结果如何，调试页上能看到最近的几十次。
///
/// 后台没有界面，出了错用户看不见；这份记录是它唯一看得见的地方。前台与后台各在自己的 isolate
/// 里写，所以存成只追加的文件。
library;

import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一次取数怎么结束的。
enum RefreshOutcome {
  /// 全部取到了。
  done,

  /// 0–6 点，不打扰。
  night,

  /// 没登录（退出了，或从没登录过）。
  signedOut,

  /// 前台还没存过 User-Agent：装上之后一次都没打开过。
  noUserAgent,

  /// 取到一半 App 被打开了，或有准时的任务要办，让出来。
  yielded,

  /// 连不上学校的服务器。
  offline,

  /// 登录失效。
  signInNeeded,

  /// 统一身份认证要求二次验证。
  verificationNeeded,

  /// 没见过的错误，[BackgroundRun.error] 里是原文。
  failed,
}

/// 后台的一次运行。
class BackgroundRun {
  const BackgroundRun(this.at, this.job, this.outcome, {this.what, this.took, this.inApp = false, this.error});

  /// 开始的时刻。
  final DateTime at;

  /// `refresh` 取数，`due` 到点要做的事，`exact` 准时的，`network` 醒来后等网络。
  final String job;
  final String outcome;

  /// 做的是哪一件。
  final String? what;
  final Duration? took;

  /// App 还开着，交给它做的。
  final bool inApp;
  final String? error;

  factory BackgroundRun.fromJson(Map<String, dynamic> json) => BackgroundRun(
    DateTime.parse(json['at'] as String),
    json['job'] as String,
    json['outcome'] as String,
    what: json['what'] as String?,
    took: json['took'] == null ? null : Duration(milliseconds: json['took'] as int),
    inApp: json['in_app'] as bool? ?? false,
    error: json['error'] as String?,
  );

  Map<String, Object?> toJson() => {
    'at': at.toIso8601String(),
    'job': job,
    'outcome': outcome,
    'what': ?what,
    'took': ?took?.inMilliseconds,
    if (inApp) 'in_app': true,
    'error': ?error,
  };
}

class BackgroundLog {
  const BackgroundLog(this._directory);

  final Future<Directory> Function() _directory;

  static const _keep = 100;

  Future<File> _file() async => File('${(await _directory()).path}/background_runs.jsonl');

  /// 记不下来不影响做事。
  Future<void> add(BackgroundRun run) async {
    try {
      final file = await _file();
      await file.writeAsString('${jsonEncode(run.toJson())}\n', mode: FileMode.append, flush: true);
      final lines = await file.readAsLines();
      if (lines.length > _keep * 2) {
        await file.writeAsString('${lines.sublist(lines.length - _keep).join('\n')}\n', flush: true);
      }
    } on Object catch (error) {
      log('后台记录没写成：$error', name: 'background');
    }
  }

  /// 最近的几次，新的在前。
  Future<List<BackgroundRun>> recent() async {
    final file = await _file();
    if (!await file.exists()) return const [];
    final lines = (await file.readAsLines()).where((l) => l.isNotEmpty).toList();
    return [
      for (final line in lines.reversed.take(_keep)) BackgroundRun.fromJson(jsonDecode(line) as Map<String, dynamic>),
    ];
  }
}

final backgroundLog = BackgroundLog(getApplicationSupportDirectory);

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/state/authorization.dart';

void main() {
  test('打码手机号与证件号，只留末四位；学号这类不动', () {
    expect(maskNumbersIn('联系电话=13812345678；证件号=11010119900307123X；学号=2023000001'),
        '联系电话=*******5678；证件号=**************123X；学号=2023000001');
  });

  test('授权日志的一行：这一步的话与理由都打码，别的栏照旧', () {
    final entry = AuthLogEntry(
      at: DateTime(2026, 12, 2, 10),
      tool: 'hall_submit',
      intent: '提交「在读证明」申请，各栏：联系电话=13812345678',
      mode: AuthMode.auto,
      verdict: 'denied',
      reason: '证件号 11010119900307123X 不是用户给的',
    );
    expect(maskNumbers(entry.toJson()), {
      'at': '2026-12-02T10:00:00.000',
      'tool': 'hall_submit',
      'intent': '提交「在读证明」申请，各栏：联系电话=*******5678',
      'mode': 'auto',
      'verdict': 'denied',
      'reason': '证件号 **************123X 不是用户给的',
    });
  });

  test('导出的那份每行再打一遍码：这一版以前写下的行落盘时没打码', () async {
    final dir = await Directory.systemTemp.createTemp('auth_log');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/auth/auth_log.jsonl');
    final log = FileAuthLog(file);
    expect(await log.exportMasked(dir), isNull);
    await file.parent.create(recursive: true);
    await file.writeAsString('{"intent":"联系电话=13812345678"}\n');
    log.record(AuthLogEntry(at: DateTime(2026, 12, 2), tool: 'hall_submit', intent: '证件号=11010119900307123X', mode: AuthMode.auto, verdict: 'allowed'));
    final out = (await log.exportMasked(dir))!;
    final text = await out.readAsString();
    expect(text, contains('联系电话=*******5678'));
    expect(text, contains('证件号=**************123X'));
    expect(text, isNot(contains('13812345678')));
  });
}

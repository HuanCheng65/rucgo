// bash 里的 python 与 pip：管道、二进制、当前目录、挂载、用不了时怎么说、第一次下载、停下。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remi_python/remi_python.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/python/python.dart';

/// 不启动进程：记下怎么要的，按 [answer] 写输出。
class FakeProcess implements RemiPython {
  FakeProcess(this.answer);

  final FutureOr<PythonOutcome> Function(FakeCall call) answer;
  final calls = <FakeCall>[];
  final stopped = Completer<void>();
  var arm64 = true;

  @override
  Future<bool> supported() async => arm64;

  @override
  Future<void> unpack({required String zip, required String to}) async {
    await Directory(to).create();
    await File(zip).copy('$to/unpacked');
  }

  @override
  Future<PythonOutcome> run({
    required String id,
    required List<PythonMount> mounts,
    required String cwd,
    required List<String> arguments,
    required Map<String, String> environment,
    required String? input,
    required String output,
    required String errors,
    required Duration limit,
  }) async {
    // 安卓的 bindIsolatedService 也这样检查，不合格就抛出异常。
    if (!RegExp(r'^[a-zA-Z0-9_.]+$').hasMatch(id)) throw ArgumentError('Illegal instanceName');
    final call = FakeCall(
      mounts,
      cwd,
      arguments,
      environment,
      input == null ? null : File(input).readAsBytesSync(),
      File(output),
      File(errors),
      limit,
    );
    calls.add(call);
    return answer(call);
  }

  @override
  Future<void> stop(String id) async => stopped.complete();
}

class FakeCall {
  FakeCall(this.mounts, this.cwd, this.arguments, this.environment, this.input, this.output, this.errors, this.limit);

  final List<PythonMount> mounts;
  final String cwd;
  final List<String> arguments;
  final Map<String, String> environment;
  final Uint8List? input;
  final File output;
  final File errors;
  final Duration limit;
}

class _Server implements HttpClientAdapter {
  _Server(this.body);

  final Uint8List? body;
  final asked = <Uri>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? _, Future<void>? _) async {
    asked.add(options.uri);
    if (body == null) throw DioException.connectionError(requestOptions: options, reason: '断网');
    return ResponseBody.fromBytes(body!, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('python-test-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final zip = utf8.encode('假的 Python');
  final bundle = (sha256: '${sha256.convert(zip)}', size: zip.length);

  (ChatWorkspace, _Server) open(FakeProcess process, {bool online = true}) {
    final server = _Server(online ? zip : null);
    final ws = ChatWorkspace(
      shell: () async => File('assets/miniapp/shell.js').readAsStringSync(),
      workDir: '${tmp.path}/work',
      filesDir: '${tmp.path}/files',
      fontsDir: '${tmp.path}/fonts',
      python: Python(
        process: process,
        bundle: bundle,
        dio: Dio()..httpClientAdapter = server,
        support: () async => tmp,
      ),
    );
    addTearDown(ws.dispose);
    return (ws, server);
  }

  Future<String> bash(ChatWorkspace ws, String command) async =>
      (await (await ws.files()).bash({'command': command})).text;

  test('参数、管道、当前目录、变量、挂载都送得到，输出接着往下传', () async {
    final process = FakeProcess((call) {
      call.output.writeAsStringSync('张三,95\n李四,88\n');
      call.errors.writeAsStringSync('提醒\n');
      return (code: 0, ended: null);
    });
    final (ws, server) = open(process);
    expect(
      await bash(ws, "mkdir a && cd a && export N=1 && echo 你好 | python3 -c 'print(1)' x | grep 李四"),
      '李四,88\n提醒\n',
    );
    final call = process.calls.single;
    expect(call.arguments, ['-c', 'print(1)', 'x']);
    expect(utf8.decode(call.input!), '你好\n');
    expect(call.cwd, '/work/a');
    expect(call.environment, {'N': '1'});
    final mounts = {for (final m in call.mounts) m.at: m};
    expect(
      [
        for (final m in call.mounts)
          if (m.writable) m.at,
      ],
      ['/python/user', '/work', '/tmp'],
    );
    expect(mounts['/work']!.folder, '${tmp.path}/work');
    expect(File('${mounts['/skills']!.folder}/visitor-entry/SKILL.md').existsSync(), isTrue);
    expect(call.limit, const Duration(seconds: 120));

    await bash(ws, 'pip install markdown');
    expect(process.calls.last.arguments, ['-m', 'pip', 'install', 'markdown']);
    expect(process.calls.last.input, isNull);
    expect(process.calls.last.limit, const Duration(minutes: 5));
    // 只下载一次。
    expect(server.asked.single.path, endsWith('/python/${bundle.sha256}.zip'));
    expect(File('${tmp.path}/python/${bundle.sha256}/unpacked').readAsBytesSync(), zip);
    expect(File('${tmp.path}/python/download.zip').existsSync(), isFalse);
  });

  test('二进制的输入输出不变样，heredoc 里的程序送得到', () async {
    final bytes = List.generate(256, (i) => i);
    final process = FakeProcess((call) {
      call.output.writeAsBytesSync(bytes);
      return (code: 0, ended: null);
    });
    final (ws, _) = open(process);
    await bash(ws, "python - <<'EOF' > out.bin\nprint('你好')\nEOF");
    expect(utf8.decode(process.calls.single.input!), "print('你好')\n");
    expect(File('${tmp.path}/work/out.bin').readAsBytesSync(), bytes);
    await bash(ws, 'cat out.bin | python x.py');
    expect(process.calls.last.input, bytes);
  });

  test('手机的字体在 bash 和 python 里都看得到，不能改', () async {
    File('${tmp.path}/fonts/NotoSansCJK-Regular.ttc')
      ..parent.createSync()
      ..writeAsStringSync('字体');
    final process = FakeProcess((_) => (code: 0, ended: null));
    final (ws, _) = open(process);
    expect(await bash(ws, 'ls /system/fonts'), 'NotoSansCJK-Regular.ttc\n');
    expect(await bash(ws, 'find / -name "*CJK*"'), contains('/system/fonts/NotoSansCJK-Regular.ttc'));
    await bash(ws, 'rm /system/fonts/*; python -V');
    expect(File('${tmp.path}/fonts/NotoSansCJK-Regular.ttc').existsSync(), isTrue);
    final fonts = process.calls.single.mounts.singleWhere((m) => m.at == '/system/fonts');
    expect((fonts.folder, fonts.writable), ('${tmp.path}/fonts', false));
  });

  test('退出码、超时、崩溃', () async {
    var outcome = (code: 3 as int?, ended: null as String?);
    final (ws, _) = open(FakeProcess((_) => outcome));
    expect(await bash(ws, 'python a.py'), contains('[退出码 3]'));
    outcome = (code: null, ended: 'timeout');
    expect(await bash(ws, 'python a.py'), contains('超过 120 秒，已停止'));
    outcome = (code: null, ended: 'crashed');
    expect(await bash(ws, 'python a.py || echo 没成'), allOf(contains('意外退出'), contains('没成')));
  });

  test('用不了、没下载成时说清原因，下次再试', () async {
    final process = FakeProcess((_) => (code: 0, ended: null))..arm64 = false;
    final (ws, _) = open(process);
    expect(await bash(ws, 'python a.py'), contains('这部手机不能运行 Python'));
    final (offline, server) = open(FakeProcess((_) => (code: 0, ended: null)), online: false);
    expect(await bash(offline, 'python a.py'), contains('网络连接失败'));
    await bash(offline, 'python a.py');
    expect(server.asked, hasLength(2));
  });

  test('按停止：正在跑的 python 停下，工作区还能用', () async {
    late final FakeProcess process;
    final started = Completer<void>();
    process = FakeProcess((_) async {
      started.complete();
      await process.stopped.future;
      return (code: null, ended: 'stopped');
    });
    final (ws, _) = open(process);
    final running = bash(ws, 'python a.py');
    await started.future;
    ws.stopPython();
    expect(await running, contains('python 已停止'));
    expect(await bash(ws, 'echo 好'), '好\n');
  });

  test('占用按 Python 与库分开量；清库、删除；正在运行时都不删', () async {
    final running = Completer<PythonOutcome>();
    final process = FakeProcess((_) => running.future);
    final server = _Server(zip);
    final python = Python(
      process: process,
      bundle: bundle,
      dio: Dio()..httpClientAdapter = server,
      support: () async => tmp,
    );
    expect((await python.usage()).total, 0);

    await python.download();
    final site = '${tmp.path}/python/user-3.13/lib/python3.13/site-packages';
    void write(String path, String text) => File('$site/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    write('numpy/core.so', '0' * 3000);
    write('numpy-2.6.0rc1.dist-info/METADATA', 'Metadata-Version: 2.4\nName: numpy\n');
    write('numpy-2.6.0rc1.dist-info/RECORD', 'numpy/core.so,sha256=x,3000\n"numpy/没有,了.py",,\n');
    write('six.py', '0' * 200);
    write('six-1.17.dist-info/METADATA', 'Name: six\n');
    write('six-1.17.dist-info/RECORD', 'six.py,sha256=x,200\n');
    final usage = await python.usage();
    expect(usage.runtime, zip.length);
    expect(usage.libraries, greaterThan(3200));
    expect(usage.installed, [(name: 'numpy', bytes: 3000), (name: 'six', bytes: 200)]);

    final run = python.run(['-V'], mounts: const [], cwd: '/work');
    while (process.calls.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(await python.clearLibraries(), isFalse);
    expect(await python.remove(), isFalse);
    running.complete((code: 0, ended: null));
    await run;

    expect(await python.clearLibraries(), isTrue);
    expect((await python.usage()).libraries, 0);
    expect((await python.run(['-V'], mounts: const [], cwd: '/work')).exitCode, 0);
    expect(await python.remove(), isTrue);
    expect((await python.usage()).total, 0);
    await python.download();
    expect((await python.usage()).runtime, zip.length);
  });
}

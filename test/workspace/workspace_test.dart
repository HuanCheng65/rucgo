// 共用外壳：文件夹挂载的规矩（DirFs）、Remi 那一边的挂载表、共用文件工具。
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/workspace/dir_fs.dart';
import 'package:rucgo/workspace/file_tools.dart';
import 'package:rucgo/workspace/workspace.dart';

/// 在另一个 isolate 里反复重写同一份。
Future<void> _rewrite(String root, String text) => Isolate.run(() {
      final fs = DirFs(root);
      for (var i = 0; i < 1500; i++) {
        fs.handle(['write', '/result.md', text]);
      }
    });

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('workspace'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Directory dir(String name) => Directory('${tmp.path}/$name')..createSync(recursive: true);

  group('DirFs', () {
    test('读写、列目录、挪、删', () {
      final fs = DirFs(dir('a').path);
      expect(fs.handle(['mkdir', '/lib', false]), isNull);
      expect(fs.handle(['write', '/lib/x.ts', '一']), isNull);
      expect(fs.handle(['append', '/lib/x.ts', '二']), isNull);
      expect(fs.handle(['read', '/lib/x.ts']), '一二');
      expect(fs.handle(['ls', '/']), [
        {'n': 'lib', 't': 'd'},
      ]);
      expect((fs.handle(['stat', '/lib/x.ts'])! as Map)['s'], 6);
      expect(fs.handle(['stat', '/nope']), isNull);
      expect(fs.handle(['cp', '/lib', '/copy', true]), isNull);
      expect(fs.handle(['mv', '/copy/x.ts', '/y.ts']), isNull);
      expect(fs.handle(['all', '/']), unorderedEquals(['/lib/x.ts', '/y.ts']));
      expect(fs.handle(['rm', '/lib', false, false]), {'e': 'EISDIR'});
      expect(fs.handle(['rm', '/lib', true, false]), isNull);
      expect(fs.handle(['read', '/lib/x.ts']), {'e': 'ENOENT'});
      expect(fs.handle(['write', '/no/such/dir.ts', 'x']), {'e': 'ENOENT'});
    });

    test('一边写一边读，读到的总是完整的一份；旁边不留下东西', () async {
      final root = dir('race').path;
      final text = '信息学院新入职教师资料，' * 400;
      DirFs(root).handle(['write', '/result.md', text]);
      final writing = _rewrite(root, text);
      var done = false;
      writing.whenComplete(() => done = true).ignore();
      var reads = 0;
      while (!done) {
        expect(utf8.decode(await File('$root/result.md').readAsBytes()), text);
        reads++;
      }
      await writing;
      expect(reads, greaterThan(50));
      expect(DirFs(root).handle(['all', '/']), ['/result.md']);
    });

    test('出不了文件夹，不认链接', () {
      final root = dir('b');
      File('${tmp.path}/secret.txt').writeAsStringSync('秘密');
      Link('${root.path}/out').createSync('${tmp.path}/secret.txt');
      final fs = DirFs(root.path);
      expect((fs.handle(['read', '/../secret.txt'])! as Map)['e'], 'EACCES');
      expect((fs.handle(['read', '/out'])! as Map)['e'], 'EACCES');
      expect(fs.handle(['ls', '/']), isEmpty);
    });

    test('只读、上限、点开头的名字', () {
      final ro = DirFs(dir('c').path, const DirLimits(readOnly: true));
      expect(ro.handle(['write', '/x', '1']), {'e': 'EROFS'});
      expect(ro.handle(['mkdir', '/d', true]), {'e': 'EROFS'});

      final small = DirFs(dir('d').path, const DirLimits(maxFileBytes: 4, maxFiles: 2, hidden: false));
      expect((small.handle(['write', '/big', '12345'])! as Map)['e'], 'EFBIG');
      expect(small.handle(['write', '/a', '1']), isNull);
      expect(small.handle(['write', '/b', '2']), isNull);
      expect((small.handle(['write', '/c', '3'])! as Map)['e'], 'ENOSPC');
      expect(small.handle(['write', '/a', '11']), isNull, reason: '改已有的不算新文件');
      expect((small.handle(['write', '/.env', '1'])! as Map)['e'], 'EACCES');

      final total = DirFs(dir('e').path, const DirLimits(maxBytes: 5));
      expect(total.handle(['write', '/a', '123']), isNull);
      expect((total.handle(['write', '/b', '123'])! as Map)['e'], 'ENOSPC');
    });
  });

  group('Remi 那一边', () {
    late Workspace ws;

    setUp(() async {
      final a = dir('apps/a')..createSync();
      File('${a.path}/App.tsx').writeAsStringSync('export default 1;\n');
      dir('apps/b');
      ws = await Workspace.start(
        shell: File('assets/miniapp/shell.js').readAsStringSync(),
        profile: 'remi',
        cwd: '/work',
        mounts: [
          DirMount('/work', dir('work').path, limits: const DirLimits(maxBytes: 1 << 20)),
          const MemoryMount('/skills', {'visitor/SKILL.md': '# 访客入校\n'}, readOnly: true),
          DirMount('/apps/a', a.path, readOnly: true),
          DirMount('/apps/b', '${tmp.path}/apps/b', readOnly: true),
        ],
      );
    });
    tearDown(() => ws.dispose());

    test('挂载表：/apps 下列得出各个应用，只读写不进，/work 落到文件夹', () async {
      expect((await ws.exec('ls /apps')).stdout.split('\n').where((l) => l.isNotEmpty), ['a', 'b']);
      expect((await ws.exec('cat /apps/a/App.tsx')).stdout, contains('export default'));
      final ro = await ws.exec('echo x > /apps/a/App.tsx');
      expect(ro.exitCode, isNot(0));
      expect(ro.stderr, contains('/apps/a 是只读的'));
      expect(File('${tmp.path}/apps/a/App.tsx').readAsStringSync(), 'export default 1;\n');

      final w = await ws.exec("printf '姓名,学号\\n张三,1\\n' > 名单.csv && pwd");
      expect(w.stdout, '/work\n');
      expect(w.wrote, ['/work']);
      expect(File('${tmp.path}/work/名单.csv').readAsStringSync(), '姓名,学号\n张三,1\n');
      expect((await ws.exec('cat /skills/visitor/SKILL.md')).stdout, contains('访客入校'));
      expect((await ws.exec('echo x > /x')).exitCode, isNot(0));
      expect((await ws.exec('rucgo check')).exitCode, 127);
    });

    test('共用文件工具：读写改走同一张挂载表', () async {
      final tools = FileTools(ws, cwd: '/work');
      final w = await tools.write({'path': 'notes/a.md', 'content': '第一行\n第二行\n'});
      expect(w.text, '已新建 notes/a.md（3 行）');
      expect(w.written, '/work/notes/a.md');
      expect(File('${tmp.path}/work/notes/a.md').existsSync(), isTrue);
      final e = await tools.edit({
        'path': '/work/notes/a.md',
        'edits': [
          {'oldText': '第二行', 'newText': '改过的第二行'},
        ],
      });
      expect(e.text, '已改 notes/a.md 的 1 处');
      expect((await tools.read({'path': 'notes/a.md'})).text, '第一行\n改过的第二行\n');
      expect((await tools.read({'path': '/skills/visitor/SKILL.md'})).text, contains('访客入校'));
      await expectLater(
        tools.write({'path': '/apps/a/App.tsx', 'content': 'x'}),
        throwsA(isA<FileToolError>().having((e) => e.message, 'message', contains('/apps 是只读的'))),
      );
      await expectLater(tools.read({'path': '/work/nope.md'}), throwsA(isA<FileToolError>()));
      final b = await tools.bash({'command': 'wc -l < notes/a.md'});
      expect(b.text.trim(), '2');
    });
  });
}

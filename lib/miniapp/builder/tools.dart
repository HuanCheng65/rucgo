/// 写应用的模型用的工具：read / write / edit / bash（照 pi 的默认四件套），加上 todo、ask、
/// finish。都作用在一个 [BuildWorkspace] 上：项目文件在 [AppProject] 里，命令在 [MiniStudio]
/// 里跑。
///
/// 写法参照 Anthropic《Writing effective tools for agents》：工具少而不重叠；结果是给模型看
/// 的纯文字；截断时说清怎么接着读；出错时说清怎么改。
library;

import 'dart:convert';

import '../../capabilities/general/net.dart' show NetDeclarations;
import '../../agent/chat.dart' show ToolSpec;
import '../studio/project.dart';
import '../studio/studio.dart';

/// 制作中的一个应用：项目文件、命令环境、只读的 SDK 与说明。
class BuildWorkspace {
  BuildWorkspace({required this.project, required this.studio, required this.sdk, required this.docs});

  final AppProject project;
  final MiniStudio studio;

  /// /sdk 与 /docs 下的文件，路径相对各自目录。
  final Map<String, String> sdk;
  final Map<String, String> docs;
}

/// 待办的一项。
class BuildTodo {
  const BuildTodo(this.text, this.status);

  final String text;

  /// pending、in_progress、done。
  final String status;

  bool get done => status == 'done';
  bool get active => status == 'in_progress';
}

/// 工具交回的东西：给模型看的文字，以及对话要特别处理的情况。
class BuildToolResult {
  const BuildToolResult(this.text, {this.ok = true, this.todos, this.finished});

  final String text;

  /// 没做成（参数不对、找不到、命令退出码不为 0、检查没通过）。界面上标红。
  final bool ok;

  /// todo 工具：新的整张清单。
  final List<BuildTodo>? todos;

  /// finish 通过了：存下的版本。
  final AppVersion? finished;
}

class BuildTools {
  BuildTools(this.ws, {this.scopes});

  final BuildWorkspace ws;

  /// 能力表里有的权限名，核对 app.json 的 scopes 用。不给就不核对。
  final Set<String>? scopes;

  static const readName = 'read';
  static const writeName = 'write';
  static const editName = 'edit';
  static const bashName = 'bash';
  static const todoName = 'todo';
  static const askName = 'ask';
  static const finishName = 'finish';

  /// 读文件一次最多给多少（同 pi：2000 行或 50 KB，先到为准）。
  static const maxLines = 2000;
  static const maxBytes = 50 * 1024;

  static const specs = [
    ToolSpec(
      name: readName,
      description:
          '读一个文件的内容。路径可写 /app/App.tsx 或相对 /app 的 App.tsx，也能读 /sdk 与 /docs 下的文件。'
          '一次最多 $maxLines 行或 50 KB，超出的会截断并告诉你用 offset 接着读。',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': '文件路径'},
          'offset': {'type': 'integer', 'description': '从第几行开始读（从 1 起）'},
          'limit': {'type': 'integer', 'description': '最多读几行'},
        },
        'required': ['path'],
      },
    ),
    ToolSpec(
      name: writeName,
      description:
          '写一个文件：不存在就新建，存在就整个覆盖。只能写 /app 下的文件。只在新建文件或整个重写时用，'
          '改已有文件的一部分用 edit。',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': '文件路径，如 App.tsx、lib/parse.ts'},
          'content': {'type': 'string', 'description': '文件的全部内容'},
        },
        'required': ['path', 'content'],
      },
    ),
    ToolSpec(
      name: editName,
      description:
          '在一个文件里做精确替换。每个 edits[].oldText 必须与原文逐字一致、在原文里只出现一次，'
          '几处之间不能重叠；都按原文匹配，不是改一处再找下一处。挨得近的改动合成一处，不要为了连起来带上大段没改的内容。',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': '文件路径'},
          'edits': {
            'type': 'array',
            'description': '一处或几处替换',
            'items': {
              'type': 'object',
              'properties': {
                'oldText': {'type': 'string', 'description': '要替换的原文，逐字一致且唯一'},
                'newText': {'type': 'string', 'description': '换成的内容'},
              },
              'required': ['oldText', 'newText'],
            },
          },
        },
        'required': ['path', 'edits'],
      },
    ),
    ToolSpec(
      name: bashName,
      description:
          '在项目目录 /app 里跑一条 bash 命令，交回输出与退出码。文件都在内存里，常用命令都有'
          '（ls、grep、find、sed、awk、cat、head、diff、jq 等），没有网络、没有 npm。'
          'rucgo check 编译、类型检查并试画首页；rucgo run <文件> 跑一个文件；rucgo test 跑 *.test.ts。',
      parameters: {
        'type': 'object',
        'properties': {
          'command': {'type': 'string', 'description': '要跑的命令'},
          'description': {
            'type': 'string',
            'description': '这条命令在做什么，写给用户看的一行短语，不超过 20 个字，如「查 Ring 组件的参数」「找出用到 notify 的地方」。'
                '只写一行，不解释原因。',
          },
        },
        'required': ['command'],
      },
    ),
    ToolSpec(
      name: todoName,
      description:
          '更新你的步骤清单。每次交整张清单，用户在界面上看着它，知道你在做什么。'
          '开始时列出来；同一时间只有一项 in_progress；做完一项马上标 done。',
      parameters: {
        'type': 'object',
        'properties': {
          'items': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'text': {'type': 'string', 'description': '这一步，写给用户看的一句话，如「读取宿舍电量」'},
                'status': {
                  'type': 'string',
                  'enum': ['pending', 'in_progress', 'done'],
                },
              },
              'required': ['text', 'status'],
            },
          },
        },
        'required': ['items'],
      },
    ),
    ToolSpec(
      name: askName,
      description:
          '问用户一个问题并停下来等回答。只问会让你写错的关键信息，一次一个问题；'
          '给出 2 到 4 个选项，用户也可以自己写。能合理默认的不要问。',
      parameters: {
        'type': 'object',
        'properties': {
          'question': {'type': 'string', 'description': '问题，一句话'},
          'options': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '选项，每个是一个短语',
          },
        },
        'required': ['question', 'options'],
      },
    ),
    ToolSpec(
      name: finishName,
      description:
          '写完了，交给用户。会先跑一次 rucgo check 并核对 app.json，不通过会把问题退回给你。'
          '通过后存成一个版本，summary 显示给用户。',
      parameters: {
        'type': 'object',
        'properties': {
          'summary': {'type': 'string', 'description': '给用户看的一两句话：这一版做了什么、怎么用、替用户定了哪些默认值'},
        },
        'required': ['summary'],
      },
    ),
  ];

  /// 上一次 todo 交的清单，以及之后干了几次活（read、write、edit、bash）。
  List<BuildTodo> _todos = const [];
  var _sinceTodo = 0;

  /// 清单有没做完的项、连着这么多次干活都没更新清单时，在结果后面提醒一句（不改提示词与工具，前缀缓存不变）。
  static const todoNudgeAfter = 6;

  Future<BuildToolResult> run(String name, Map<String, Object?> args) async {
    final result = await _run(name, args);
    if (name == todoName) {
      if (result.todos case final list?) _todos = list;
      _sinceTodo = 0;
      return result;
    }
    if (const {readName, writeName, editName, bashName}.contains(name)) _sinceTodo++;
    if (_sinceTodo < todoNudgeAfter || _todos.every((t) => t.done)) return result;
    _sinceTodo = 0;
    final current = _todos.where((t) => t.active).firstOrNull ?? _todos.firstWhere((t) => !t.done);
    return BuildToolResult(
      '${result.text}\n\n<reminder>步骤清单已经 $todoNudgeAfter 次操作没有更新，清单上正在做的是「${current.text}」。'
      '用户只看得到这张清单：做完的项标 done，把正在做的标 in_progress，再接着做。</reminder>',
      ok: result.ok,
      todos: result.todos,
      finished: result.finished,
    );
  }

  Future<BuildToolResult> _run(String name, Map<String, Object?> args) async {
    try {
      return switch (name) {
        readName => _read(args),
        writeName => await _write(args),
        editName => await _edit(args),
        bashName => await _bash(args),
        todoName => _todo(args),
        finishName => await _finish(args),
        _ => BuildToolResult('没有工具 $name。可用的是 read、write、edit、bash、todo、ask、finish。', ok: false),
      };
    } on _Bad catch (e) {
      return BuildToolResult(e.message, ok: false);
    } on ArgumentError catch (e) {
      return BuildToolResult('${e.message}', ok: false);
    }
  }

  static String _str(Map<String, Object?> a, String k) => switch (a[k]) {
    final String s => s,
    _ => throw _Bad('缺少参数 $k（字符串）'),
  };

  static int? _int(Map<String, Object?> a, String k) => switch (a[k]) {
    null => null,
    final num n => n.toInt(),
    final String s when int.tryParse(s) != null => int.parse(s),
    _ => throw _Bad('参数 $k 要是整数'),
  };

  /// 路径落在哪：(目录, 相对路径)。
  static (String, String) _where(String path) {
    final p = path.trim();
    for (final dir in ['sdk', 'docs']) {
      if (p.startsWith('/$dir/')) return (dir, p.substring(dir.length + 2));
    }
    return ('app', AppProject.safePath(p));
  }

  BuildToolResult _read(Map<String, Object?> a) {
    final path = _str(a, 'path');
    final (dir, rel) = _where(path);
    final files = switch (dir) {
      'sdk' => ws.sdk,
      'docs' => ws.docs,
      _ => _draft,
    };
    final text = files[rel];
    if (text == null) {
      final near = files.keys.where((k) => k.split('/').last == rel.split('/').last).map((k) => '/$dir/$k');
      throw _Bad('找不到 $path。${near.isNotEmpty ? '是不是 ${near.join('、')}？' : '用 bash 的 ls 或 find 看看有哪些文件。'}');
    }
    final lines = text.split('\n');
    final total = lines.length;
    final start = (_int(a, 'offset') ?? 1).clamp(1, total + 1);
    if (start > total) throw _Bad('offset $start 超出了文件末尾（共 $total 行）');
    final limit = _int(a, 'limit');
    final b = StringBuffer();
    var end = start - 1;
    var bytes = 0;
    var byBytes = false;
    while (end < total && end - start + 1 < (limit ?? maxLines)) {
      final l = utf8.encode(lines[end]).length + 1;
      if (bytes + l > maxBytes && end >= start) {
        byBytes = true;
        break;
      }
      bytes += l;
      if (end >= start) b.writeln();
      b.write(lines[end]);
      end++;
    }
    if (end < total) {
      final why = byBytes ? '（到了 50 KB）' : '';
      b.write('\n\n[显示第 $start–$end 行，共 $total 行$why。用 offset=${end + 1} 接着读]');
    }
    return BuildToolResult(b.toString());
  }

  /// 草稿以 studio 里的为准，项目里存的是同一份（每次命令后同步）。
  Map<String, String> _draft = {};

  /// 开场与每次改动后由会话同步进来。
  void sync(Map<String, String> draft) => _draft = {...draft};

  /// /app 里现在有的文件（相对路径）。
  List<String> get files => _draft.keys.toList()..sort();

  /// 这次会话里写过、改过的文件，最近的在前。压缩后按它把最近改过的几个文件重新附上。
  final _touched = <String>[];

  void _touch(String rel) => _touched
    ..remove(rel)
    ..add(rel);

  /// 最近改过、现在还在的文件与内容，最近的在前。
  List<({String path, String content})> get recentFiles => [
    for (final rel in _touched.reversed)
      if (_draft[rel] case final content?) (path: rel, content: content),
  ];

  Future<BuildToolResult> _write(Map<String, Object?> a) async {
    final path = _str(a, 'path');
    final content = _str(a, 'content');
    final (dir, rel) = _where(path);
    if (dir != 'app') throw _Bad('/$dir 是只读的，只能写 /app 下的文件');
    final existed = _draft.containsKey(rel);
    await ws.project.write(rel, content);
    await ws.studio.put(rel, content);
    _draft[rel] = content;
    _touch(rel);
    final n = '\n'.allMatches(content).length + 1;
    return BuildToolResult('${existed ? '已覆盖' : '已新建'} $rel（$n 行）');
  }

  Future<BuildToolResult> _edit(Map<String, Object?> a) async {
    final path = _str(a, 'path');
    final (dir, rel) = _where(path);
    if (dir != 'app') throw _Bad('/$dir 是只读的，只能改 /app 下的文件');
    final original = _draft[rel];
    if (original == null) throw _Bad('找不到 $rel。新文件用 write。');
    final edits = switch (a['edits']) {
      final List<Object?> l when l.isNotEmpty => l,
      _ => throw _Bad('edits 要是一个数组，至少一项 {oldText, newText}'),
    };
    final hits = <(int, int, String)>[];
    for (final (i, e) in edits.indexed) {
      final m = switch (e) {
        final Map<Object?, Object?> m => m,
        _ => throw _Bad('edits[$i] 要是 {oldText, newText}'),
      };
      final old = m['oldText'];
      final neu = m['newText'];
      if (old is! String || old.isEmpty || neu is! String) throw _Bad('edits[$i] 要有非空的 oldText 和 newText');
      final at = original.indexOf(old);
      if (at < 0) {
        throw _Bad('edits[$i] 的 oldText 在 $rel 里找不到。${_nearestLine(original, old) ?? '先 read 看准原文，空格、缩进和引号都要逐字一致。'}');
      }
      final count = old.allMatches(original).length;
      if (count > 1) throw _Bad('edits[$i] 的 oldText 在 $rel 里出现了 $count 次。多带一两行上下文让它只出现一次。');
      hits.add((at, at + old.length, neu));
    }
    hits.sort((x, y) => x.$1.compareTo(y.$1));
    for (var i = 1; i < hits.length; i++) {
      if (hits[i].$1 < hits[i - 1].$2) throw _Bad('有两处 edits 在 $rel 里重叠了。把它们合成一处。');
    }
    final b = StringBuffer();
    var pos = 0;
    for (final (s, e, neu) in hits) {
      b
        ..write(original.substring(pos, s))
        ..write(neu);
      pos = e;
    }
    b.write(original.substring(pos));
    final updated = b.toString();
    if (updated == original) throw _Bad('替换后内容没有变化');
    await ws.project.write(rel, updated);
    await ws.studio.put(rel, updated);
    _draft[rel] = updated;
    _touch(rel);
    return BuildToolResult('已改 $rel 的 ${hits.length} 处');
  }

  Future<BuildToolResult> _bash(Map<String, Object?> a) async {
    final r = await ws.studio.exec(_str(a, 'command'));
    if (r.changed.isNotEmpty) {
      await ws.project.apply(r.changed);
      for (final MapEntry(:key, :value) in r.changed.entries) {
        if (value == null) {
          _draft.remove(key);
        } else {
          _draft[key] = value;
          _touch(key);
        }
      }
    }
    return BuildToolResult(r.text.isEmpty ? '（没有输出）' : r.text, ok: r.exitCode == 0);
  }

  BuildToolResult _todo(Map<String, Object?> a) {
    final items = switch (a['items']) {
      final List<Object?> l => l,
      _ => throw _Bad('items 要是数组，每项 {text, status}'),
    };
    final todos = <BuildTodo>[];
    for (final (i, x) in items.indexed) {
      final m = x is Map ? x : throw _Bad('items[$i] 要是 {text, status}');
      final text = m['text'];
      final status = m['status'];
      if (text is! String || text.trim().isEmpty) throw _Bad('items[$i] 缺少 text');
      if (status is! String || !const {'pending', 'in_progress', 'done'}.contains(status)) {
        throw _Bad('items[$i] 的 status 只能是 pending、in_progress、done');
      }
      todos.add(BuildTodo(text.trim(), status));
    }
    final left = todos.where((t) => !t.done).length;
    return BuildToolResult(left == 0 ? '清单已更新，全部完成' : '清单已更新，还有 $left 项', todos: todos);
  }

  /// 交卷前的把关：app.json 写对、rucgo check 通过。模型给自己打分会偏高，所以由代码判。
  Future<BuildToolResult> _finish(Map<String, Object?> a) async {
    final summary = _str(a, 'summary').trim();
    if (summary.isEmpty) throw _Bad('summary 不能为空');
    // 只是回答问题时不出新版本：文件和上一版一样就退回去，让模型直接用文字答。
    final versions = await ws.project.versions();
    if (versions.isNotEmpty && _sameFiles(await ws.project.version(versions.last.number), _draft)) {
      return const BuildToolResult('文件和上一版完全一样，不生成新版本。用户只是提问或讨论时，直接用文字回答，不调用 finish。',
          ok: false);
    }
    final problems = <String>[...appJsonProblems(_draft['app.json'], scopes: scopes)];
    final check = await ws.studio.exec('rucgo check');
    if (check.exitCode != 0) problems.add('rucgo check 没通过：\n${check.text}');
    if (problems.isNotEmpty) {
      return BuildToolResult('还不能交付，先改好这些再 finish：\n${problems.map((p) => '- $p').join('\n')}', ok: false);
    }
    final version = await ws.project.saveVersion(summary);
    return BuildToolResult('已交付第 ${version.number} 版。', finished: version);
  }

  static bool _sameFiles(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  /// app.json 的问题。
  static List<String> appJsonProblems(String? text, {Set<String>? scopes}) {
    if (text == null) return ['缺少 app.json（id、name、icon、description、scopes）'];
    final Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException catch (e) {
      return ['app.json 不是合法的 JSON：${e.message}'];
    }
    if (j is! Map) return ['app.json 要是一个对象'];
    return [
      if (j['id'] case final String id when !RegExp(r'^[a-z][a-z0-9-]{1,31}$').hasMatch(id))
        'app.json 的 id 只能用小写字母、数字和 -，以字母开头，2–32 个字符',
      if (j['id'] is! String) 'app.json 缺少 id',
      if (j['name'] is! String || (j['name'] as String).trim().isEmpty) 'app.json 缺少 name（应用名，直述功能，如「电费提醒」）',
      if (j['description'] is! String) 'app.json 缺少 description（一句话介绍）',
      if (j['scopes'] is! List) 'app.json 缺少 scopes（用到的权限，见 /docs/capabilities.md）',
      if ((j['scopes'], scopes) case (final List<Object?> list, final Set<String> known))
        for (final x in list)
          if (x is String && (x.startsWith(NetDeclarations.netPrefix) || x.startsWith(NetDeclarations.schoolPrefix)))
            ?NetDeclarations.problem(x)
          else if (!known.contains(x))
            'app.json 的 scopes 里没有「$x」这个权限，可用的见 /docs/capabilities.md',
    ];
  }
}

class _Bad implements Exception {
  const _Bad(this.message);

  final String message;
}

/// oldText 里第一行对不上的，在文件里找最像的一处，指给模型看（常见的是打错一个形近字、
/// 少个空格）。oldText 的一行可能只是文件某行的一段，所以按同样长度的片段比。找不到像的为空。
String? _nearestLine(String file, String old) {
  final lines = file.split('\n');
  for (final want in old.split('\n')) {
    if (want.trim().isEmpty || file.contains(want)) continue;
    (int, int)? best;
    for (final (i, line) in lines.indexed) {
      if (line.length < want.length - 4) continue;
      final windows = line.length <= want.length ? [line] : [for (var k = 0; k + want.length <= line.length; k++) line.substring(k, k + want.length)];
      for (final w in windows) {
        final d = _distance(w, want);
        if (best == null || d < best.$2) best = (i, d);
      }
    }
    if (best == null || best.$2 > (want.length / 4).ceil().clamp(1, 8)) return null;
    return '这一行对不上：\n$want\n文件第 ${best.$1 + 1} 行是：\n${lines[best.$1]}\n照文件里的原文改。';
  }
  return null;
}

int _distance(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  return prev[b.length];
}

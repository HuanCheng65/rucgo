/// 写应用的模型用的工具：共用的 read / write / edit / bash（[FileTools]），加上 todo、ask、
/// finish。都作用在一个 [BuildWorkspace] 上：草稿文件夹挂在 /app（[AppProject]），命令在
/// [MiniStudio] 里跑。
///
/// 写法参照 Anthropic《Writing effective tools for agents》：工具少而不重叠；结果是给模型看
/// 的纯文字；截断时说清怎么接着读；出错时说清怎么改。
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../capabilities/permissions.dart';
import '../permissions.dart';
import '../../capabilities/general/net.dart' show NetDeclarations;
import '../../agent/chat.dart' show ToolSpec;
import '../../workspace/file_tools.dart';
import '../studio/project.dart';
import '../studio/studio.dart';

/// 制作中的一个应用：项目（草稿文件夹挂在 /app）与命令环境。
class BuildWorkspace {
  BuildWorkspace({required this.project, required this.studio});

  final AppProject project;
  final MiniStudio studio;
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
  const BuildToolResult(this.text, {this.ok = true, this.todos, this.finished, this.shots = const []});

  final String text;

  /// 附给模型看的截图（JPEG，rucgo shot）。
  final List<Uint8List> shots;

  /// 没做成（参数不对、找不到、命令退出码不为 0、检查没通过）。界面上标红。
  final bool ok;

  /// todo 工具：新的整张清单。
  final List<BuildTodo>? todos;

  /// finish 通过了：存下的版本。
  final AppVersion? finished;
}

class BuildTools {
  BuildTools(this.ws, {this.scopes, this.sdk}) : files = FileTools(ws.studio.workspace, cwd: '/app');

  final BuildWorkspace ws;

  /// read / write / edit / bash。
  final FileTools files;

  /// 能力表里有的权限名，核对 app.json 的 scopes 用。不给就不核对。
  final Set<String>? scopes;

  /// SDK 的源码（rucgo.ts），认应用读哪些数据用。不给就不认。
  final String? sdk;

  static const readName = FileTools.readName;
  static const writeName = FileTools.writeName;
  static const editName = FileTools.editName;
  static const bashName = FileTools.bashName;
  static const todoName = 'todo';
  static const askName = 'ask';
  static const finishName = 'finish';

  static const specs = [
    ToolSpec(
      name: readName,
      description:
          '读一个文件的内容。路径可写 /app/App.tsx 或相对 /app 的 App.tsx，也能读 /sdk、/docs 与 /apps 下的文件。'
          '一次最多 ${FileTools.maxLines} 行或 50 KB，超出的会截断并告诉你用 offset 接着读。',
      parameters: FileTools.readParameters,
    ),
    ToolSpec(
      name: writeName,
      description:
          '写一个文件：不存在就新建，存在就整个覆盖。/app 和 /tmp 可写，其他地方只读。只在新建文件或整个重写时用，'
          '改已有文件的一部分用 edit。',
      parameters: FileTools.writeParameters,
    ),
    ToolSpec(name: editName, description: FileTools.editDescription, parameters: FileTools.editParameters),
    ToolSpec(
      name: bashName,
      description:
          '在项目目录 /app 里跑一条 bash 命令，交回输出与退出码。常用命令都有'
          '（ls、grep、find、sed、awk、cat、head、diff、jq 等），没有网络、没有 npm。/sdk、/docs、/apps 只读，/tmp 用完就丢。'
          'rucgo check 编译、类型检查并试画首页；rucgo run <文件> 跑一个文件；rucgo test 跑 *.test.ts；'
          'rucgo ui、tap、set、back、shot 等操作制作页的预览（rucgo help 看全部）。',
      parameters: FileTools.bashParameters,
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
          '给出 2 到 4 个选项，用户也可以自己写。能合理默认的不要问。'
          '浏览器开着时用户能在问题旁边打开网页自己操作：网页要登录、要过验证码时，就用它请用户来做，'
          '比如问「请在网页上登录统一认证」，选项「登好了」「不登了」。',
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
      shots: result.shots,
    );
  }

  Future<BuildToolResult> _run(String name, Map<String, Object?> args) async {
    try {
      return switch (name) {
        readName => _plain(await files.read(args)),
        writeName => await _wrote(await files.write(args)),
        editName => await _wrote(await files.edit(args)),
        bashName => _withShots(await _wrote(await files.bash(args))),
        todoName => _todo(args),
        finishName => await _finish(args),
        _ => BuildToolResult('没有工具 $name。可用的是 read、write、edit、bash、todo、ask、finish。', ok: false),
      };
    } on _Bad catch (e) {
      return BuildToolResult(e.message, ok: false);
    } on FileToolError catch (e) {
      return BuildToolResult(e.message, ok: false);
    } on ArgumentError catch (e) {
      return BuildToolResult('${e.message}', ok: false);
    }
  }

  static String _str(Map<String, Object?> a, String k) => switch (a[k]) {
    final String s => s,
    _ => throw _Bad('缺少参数 $k（字符串）'),
  };

  static BuildToolResult _plain(FileToolResult r) => BuildToolResult(r.text, ok: r.ok);

  /// 命令里有 rucgo shot、rucgo web shot：截好的图跟着结果交给模型。
  BuildToolResult _withShots(BuildToolResult r) {
    final shots = [...?ws.studio.devtool?.takeShots(), ...?ws.studio.web?.takeShots()];
    return shots.isEmpty ? r : BuildToolResult(r.text, ok: r.ok, shots: shots);
  }

  /// 写过 /app：草稿重新从文件夹读，记下改过的文件。
  Future<BuildToolResult> _wrote(FileToolResult r) async {
    if (r.written case final path? when path.startsWith('/app/')) _touch(path.substring(5));
    if (r.written != null || r.wrote.contains('/app')) {
      final before = _draft;
      await reload();
      for (final MapEntry(:key, :value) in _draft.entries) {
        if (before[key] != value) _touch(key);
      }
    }
    return BuildToolResult(r.text, ok: r.ok);
  }

  /// 草稿：/app 文件夹里现在的文件。写过之后重读，会话的状态（文件列表、最近改的）从这里来。
  Map<String, String> _draft = {};

  /// 从草稿文件夹重读。
  Future<void> reload() async => _draft = await ws.project.draft();

  /// /app 里现在有的文件（相对路径）。
  List<String> get draftFiles => _draft.keys.toList()..sort();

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

  var _toldUnseen = false;

  /// 交卷前的把关：app.json 写对、rucgo check 通过。模型给自己打分会偏高，所以由代码判。
  Future<BuildToolResult> _finish(Map<String, Object?> a) async {
    final summary = _str(a, 'summary').trim();
    if (summary.isEmpty) throw _Bad('summary 不能为空');
    // 只是回答问题时不出新版本：文件和上一版一样就退回去，让模型直接用文字答。
    await reload();
    final versions = await ws.project.versions();
    if (versions.isNotEmpty && _sameFiles(await ws.project.version(versions.last.number), _draft)) {
      return const BuildToolResult('文件和上一版完全一样，不生成新版本。用户只是提问或讨论时，直接用文字回答，不调用 finish。',
          ok: false);
    }
    final problems = <String>[
      ...appJsonProblems(_draft['app.json'], scopes: scopes),
      ...undeclaredReads(_draft, sdk),
    ];
    final check = await ws.studio.exec('rucgo check');
    if (check.exitCode != 0) problems.add('rucgo check 没通过：\n${check.text}');
    // 加到 App 页面里的，要真的出现过。只挡一次：有的要等很少见的情况，造不出来。
    if (problems.isEmpty && !_toldUnseen) {
      final unseen = await ws.studio.devtool?.unseen() ?? const [];
      if (unseen.isNotEmpty) {
        _toldUnseen = true;
        return BuildToolResult(
          '还不能交付：加到 App 页面里的东西，在真的页面上没有看到。\n${unseen.map((p) => '- $p').join('\n')}\n'
          '写错了就改；要有数据才出现的，造出数据用 rucgo page 看到它出现。确实造不出那种情况，再 finish 一次，在 summary 里告诉用户什么时候会出现。',
          ok: false,
        );
      }
    }
    if (problems.isNotEmpty) {
      return BuildToolResult('还不能交付，先改好这些再 finish：\n${problems.map((p) => '- $p').join('\n')}', ok: false);
    }
    final version = await ws.project.saveVersion(summary);
    return BuildToolResult('已交付第 ${version.number} 版。', finished: version);
  }

  static bool _sameFiles(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  /// 代码里读了、app.json 的 permissions 却没写的。
  static List<String> undeclaredReads(Map<String, String> files, String? sdk) {
    final Object? json;
    try {
      json = jsonDecode(files['app.json'] ?? '');
    } on FormatException {
      return const [];
    }
    if (json is! Map<String, Object?>) return const [];
    final purposes = DeclaredPermissions.of(json).purposes;
    final code = appSources(files);
    final text = code.join('\n');
    // 在后台读的：写在数据旁边的监听。定时任务里读什么从代码上看不准，不查。
    final background = {
      if (text.contains(RegExp(r'\bsms\.on\('))) AppPermission.sms,
      for (final MapEntry(:key, :value) in eventReads.entries)
        if (text.contains(RegExp('\\bon\\(\\s*[\'"]${RegExp.escape(key)}[\'"]'))) value,
    };
    final used = {
      ...background,
      if (text.contains(RegExp(r'\bsms\.'))) AppPermission.sms,
      if (text.contains(RegExp(r'\b(notifications\(|notify\.)'))) AppPermission.notify,
      if (text.contains(RegExp(r'\bai\.\w+\('))) AppPermission.ai,
      if (sdk != null)
        for (final name in scanReads(sdk, code)) ?permissionOf(name),
    };
    bool requested(AppPermission p) => text.contains(RegExp('permission\\(\\s*[\'"]${p.id}[\'"]'));
    final runs = background.isNotEmpty || text.contains(RegExp(r'\bevery\('));
    return [
      if (used.contains(AppPermission.notify) && !requested(AppPermission.notify))
        "发了通知却没有请求授权，通知发不出去：在用户打开提醒、添加要提醒的东西时调 await permission('notify').request()",
      if (runs && used.contains(AppPermission.ai) && !requested(AppPermission.ai))
        "应用会在后台运行，又用到了模型，后台不能询问用户：先在界面上调 await permission('ai').request()",
      for (final p in used)
        if (!purposes.containsKey(p))
          '代码里用到了 ${p.id}，app.json 的 permissions 里没有写它和用途'
        else if (background.contains(p) && purposes[p]!.background == null)
          'permissions.${p.id} 要写成 {"use": "用途", "background": "在后台读来做什么"}：代码里不在界面上时也在读它',
    ];
  }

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
      if (j['scopes'] is! List) 'app.json 缺少 scopes（用到的能力，见 /docs/capabilities.md；没有就写 []）',
      ..._apiProblems(j),
      if ((j['scopes'], scopes) case (final List<Object?> list, final Set<String> known))
        for (final x in list)
          if (x is String && (x.startsWith(NetDeclarations.netPrefix) || x.startsWith(NetDeclarations.schoolPrefix)))
            ?NetDeclarations.problem(x)
          else if (_movedScopes.containsKey(x))
            'scopes 里的「$x」在 api 2 里改写到 permissions：${_movedScopes[x]}'
          else if (!known.contains(x))
            'app.json 的 scopes 里没有「$x」这个权限，可用的见 /docs/capabilities.md',
    ];
  }
}

/// api 2 起从 scopes 移到 permissions 的。academic:read 这些一半是公开信息的还留着。
const _movedScopes = {
  'sms:read': 'sms',
  'calendar:read': 'schedule',
  'card:read': 'card（余额、电量）、payments（流水、账单）',
  'finance:read': 'payments',
  'me:read': 'me',
  'notify': 'notify',
  'ai': 'ai',
};

/// 从旧版接口升上来要改什么。
const _upgrade =
    'app.json 要写 "api": $miniAppApi。没有这一行的是旧应用，升上来要改：'
    '用户的数据、通知、模型从 scopes 移到 "permissions": {"名字": "用途"}，名字和怎么写见 /docs/capabilities.md 的「权限」；'
    "通知要在界面上请求授权（permission('notify').request()）；"
    '用户没有允许时的错误码从 declined 改为 not_permitted';

/// 与版本、权限有关的问题。
List<String> _apiProblems(Map<Object?, Object?> j) {
  final api = j['api'];
  if (api is int && api > miniAppApi) return ['app.json 的 api 最高写 $miniAppApi'];
  final declared = j['permissions'];
  final scopes = [...?(j['scopes'] is List ? j['scopes']! as List<Object?> : null)?.whereType<String>()];
  return [
    if (api != miniAppApi) _upgrade,
    if (declared != null && declared is! Map)
      'app.json 的 permissions 要是一个对象：{"sms": "用途"}'
    else
      for (final MapEntry(:key, :value) in {...?declared as Map<Object?, Object?>?}.entries)
        if (AppPermission.byId('$key') == null)
          'app.json 的 permissions 里没有「$key」这一项，可用的见 /docs/capabilities.md'
        else if (DeclaredPermissions.purposeOf(value) == null)
          'permissions.$key 要写用途："用途"，或 {"use": "用途", "background": "在后台读来做什么"}',
    if (declared is Map && DeclaredPermissions.purposeOf(declared['location'])?.background != null)
      'permissions.location 不写 background：位置只在用户正看着应用时能取',
    if (declared is Map && declared.containsKey('mailManage') && !declared.containsKey('mail'))
      'permissions 里有 mailManage，还要写 "mail": "用途"：要先读到邮件才能整理',
    for (final (prefix, name) in const [('school:', 'school'), ('app:', 'apps')])
      if (scopes.any((s) => s.startsWith(prefix)) && !(declared is Map && declared.containsKey(name)))
        'scopes 里有 $prefix…，permissions 里还要写 "$name": "用途"，用户第一次用到时会问',
  ];
}

class _Bad implements Exception {
  const _Bad(this.message);

  final String message;
}

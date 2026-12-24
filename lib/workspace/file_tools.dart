/// 共用的四件文件工具：read / write / edit / bash（照 pi 的默认四件套）。Remi 和建应用都用，
/// 作用在同一个 [Workspace] 上，看到的是同一张挂载表：哪里能写、哪里只读，由挂载决定。
///
/// 写法参照 Anthropic《Writing effective tools for agents》：结果是给模型看的纯文字；截断时说清
/// 怎么接着读；出错时说清怎么改。
library;

import 'dart:convert';

import 'workspace.dart';

/// 一次工具调用的结果。
class FileToolResult {
  const FileToolResult(this.text, {this.ok = true, this.written, this.wrote = const []});

  final String text;

  /// 没做成（参数不对、找不到、退出码不为 0）。
  final bool ok;

  /// write、edit 写下的文件（绝对路径）。
  final String? written;

  /// bash 写过的挂载点。
  final List<String> wrote;
}

/// 参数不对、找不到之类：消息直接给模型看。
class FileToolError implements Exception {
  const FileToolError(this.message);

  final String message;

  @override
  String toString() => message;
}

class FileTools {
  FileTools(this.ws, {required this.cwd});

  final Workspace ws;

  /// 相对路径从这里算（建应用是 /app，Remi 是 /work）。
  final String cwd;

  static const readName = 'read';
  static const writeName = 'write';
  static const editName = 'edit';
  static const bashName = 'bash';

  /// 读文件一次最多给多少（同 pi：2000 行或 50 KB，先到为准）。
  static const maxLines = 2000;
  static const maxBytes = 50 * 1024;

  /// 四件工具的说明与参数，谁用都是这一份。当前目录、哪里能写、有哪些特别的命令，写在各自的系统提示里。
  static const readDescription = '读取一个文件，返回内容带行号。每次最多 $maxLines 行或 50 KB；没有读完时，结果会给出继续读取的 offset。';

  static const writeDescription = '写入一个文件。文件不存在时新建，已存在时整个覆盖。只修改一部分时用 edit。';

  static const editDescription = '''
替换一个文件的部分内容，可以一次替换多处。
每个 oldText 必须与原文逐字一致，并且在文件中只出现一次。各处不能重叠，相邻的修改合并为一处。''';

  static const bashDescription = '''
运行 bash 命令，返回输出。
输出过长时只返回开头，需要全部内容时重定向到文件，再用 read 读取。''';

  static const readParameters = {
    'type': 'object',
    'properties': {
      'path': {'type': 'string', 'description': '文件路径'},
      'offset': {'type': 'integer', 'description': '从第几行开始读（从 1 起）'},
      'limit': {'type': 'integer', 'description': '最多读几行'},
    },
    'required': ['path'],
  };

  static const writeParameters = {
    'type': 'object',
    'properties': {
      'path': {'type': 'string', 'description': '文件路径'},
      'content': {'type': 'string', 'description': '文件的全部内容'},
    },
    'required': ['path', 'content'],
  };

  static const editParameters = {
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
  };

  static const bashParameters = {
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
  };

  /// 模型给的路径 → 绝对路径。
  String resolve(String path) {
    final p = path.trim();
    if (p.isEmpty) throw const FileToolError('path 不能为空');
    final abs = p.startsWith('/') ? p : '$cwd/${p.startsWith('./') ? p.substring(2) : p}';
    final parts = <String>[];
    for (final s in abs.split('/')) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(s);
      }
    }
    return '/${parts.join('/')}';
  }

  static String _str(Map<String, Object?> a, String k) => switch (a[k]) {
        final String s => s,
        _ => throw FileToolError('缺少参数 $k（字符串）'),
      };

  static int? _int(Map<String, Object?> a, String k) => switch (a[k]) {
        null => null,
        final num n => n.toInt(),
        final String s when int.tryParse(s) != null => int.parse(s),
        _ => throw FileToolError('参数 $k 要是整数'),
      };

  /// 读写失败换成给模型看的话。
  static FileToolError _fsError(WorkspaceFsError e, String path) {
    final parts = path.split('/').where((s) => s.isNotEmpty).toList();
    return FileToolError(switch (e.code) {
      'EROFS' => '写不进 $path：${parts.length > 1 ? '/${parts.first} 是只读的' : '根目录是只读的'}。',
      'EISDIR' => '$path 是文件夹。用 bash 的 ls 看里面有什么。',
      'ENOENT' => '$path 所在的文件夹不存在。',
      'EFBIG' || 'ENOSPC' || 'EACCES' => '写不进 $path：${e.message}',
      _ => '$path：${e.message}',
    });
  }

  Future<String?> _load(String abs) async {
    try {
      return await ws.read(abs);
    } on WorkspaceFsError catch (e) {
      throw _fsError(e, abs);
    }
  }

  Future<void> _save(String abs, String content) async {
    try {
      await ws.write(abs, content);
    } on WorkspaceFsError catch (e) {
      throw _fsError(e, abs);
    }
  }

  /// 读文件，按行截断。
  Future<FileToolResult> read(Map<String, Object?> a) async {
    final path = _str(a, 'path');
    final abs = resolve(path);
    final text = await _load(abs);
    if (text == null) throw FileToolError('找不到 $abs。用 bash 的 ls 或 find 看看有哪些文件。');
    final lines = text.split('\n');
    final total = lines.length;
    final start = (_int(a, 'offset') ?? 1).clamp(1, total + 1);
    if (start > total) throw FileToolError('offset $start 超出了文件末尾（共 $total 行）');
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
    return FileToolResult(b.toString());
  }

  /// 写整个文件。
  Future<FileToolResult> write(Map<String, Object?> a) async {
    final abs = resolve(_str(a, 'path'));
    final content = _str(a, 'content');
    final existed = await _load(abs) != null;
    await _save(abs, content);
    final n = '\n'.allMatches(content).length + 1;
    return FileToolResult('${existed ? '已覆盖' : '已新建'} ${_show(abs)}（$n 行）', written: abs);
  }

  /// 精确替换。
  Future<FileToolResult> edit(Map<String, Object?> a) async {
    final abs = resolve(_str(a, 'path'));
    final rel = _show(abs);
    final original = await _load(abs);
    if (original == null) throw FileToolError('找不到 $rel。新文件用 write。');
    final edits = switch (a['edits']) {
      final List<Object?> l when l.isNotEmpty => l,
      _ => throw const FileToolError('edits 要是一个数组，至少一项 {oldText, newText}'),
    };
    final hits = <(int, int, String)>[];
    for (final (i, e) in edits.indexed) {
      final m = switch (e) {
        final Map<Object?, Object?> m => m,
        _ => throw FileToolError('edits[$i] 要是 {oldText, newText}'),
      };
      final old = m['oldText'];
      final neu = m['newText'];
      if (old is! String || old.isEmpty || neu is! String) throw FileToolError('edits[$i] 要有非空的 oldText 和 newText');
      final at = original.indexOf(old);
      if (at < 0) {
        throw FileToolError(
            'edits[$i] 的 oldText 在 $rel 里找不到。${nearestLine(original, old) ?? '先 read 看准原文，空格、缩进和引号都要逐字一致。'}');
      }
      final count = old.allMatches(original).length;
      if (count > 1) throw FileToolError('edits[$i] 的 oldText 在 $rel 里出现了 $count 次。多带一两行上下文让它只出现一次。');
      hits.add((at, at + old.length, neu));
    }
    hits.sort((x, y) => x.$1.compareTo(y.$1));
    for (var i = 1; i < hits.length; i++) {
      if (hits[i].$1 < hits[i - 1].$2) throw FileToolError('有两处 edits 在 $rel 里重叠了。把它们合成一处。');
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
    if (updated == original) throw const FileToolError('替换后内容没有变化');
    await _save(abs, updated);
    return FileToolResult('已改 $rel 的 ${hits.length} 处', written: abs);
  }

  /// 跑一条命令。
  Future<FileToolResult> bash(Map<String, Object?> a) async {
    final r = await ws.exec(_str(a, 'command'));
    return FileToolResult(r.text.isEmpty ? '（没有输出）' : r.text, ok: r.exitCode == 0, wrote: r.wrote);
  }

  /// 给模型看的路径：在 cwd 下的写相对路径。
  String _show(String abs) => abs.startsWith('$cwd/') ? abs.substring(cwd.length + 1) : abs;
}

/// oldText 里第一行对不上的，在文件里找最像的一处，指给模型看（常见的是打错一个形近字、
/// 少个空格）。oldText 的一行可能只是文件某行的一段，所以按同样长度的片段比。找不到像的为空。
String? nearestLine(String file, String old) {
  final lines = file.split('\n');
  for (final want in old.split('\n')) {
    if (want.trim().isEmpty || file.contains(want)) continue;
    (int, int)? best;
    for (final (i, line) in lines.indexed) {
      if (line.length < want.length - 4) continue;
      final windows = line.length <= want.length
          ? [line]
          : [for (var k = 0; k + want.length <= line.length; k++) line.substring(k, k + want.length)];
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

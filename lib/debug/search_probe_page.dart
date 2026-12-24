import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../net/page_render.dart';
import '../ui/settings/settings_widgets.dart';
import 'search_probe.dart';

/// 测试用，不进正式版：在这台手机的不可见 WebView 里打开搜索引擎的结果页，看能不能取到结果、
/// 要多久、连着搜会不会要求验证。
class SearchProbePage extends StatefulWidget {
  const SearchProbePage({super.key});

  @override
  State<SearchProbePage> createState() => _SearchProbePageState();
}

class _SearchProbePageState extends State<SearchProbePage> {
  static const _queries = [
    '全国大学生数学建模竞赛 报名时间',
    '计算机 夏令营 报名要求',
    'Attention Is All You Need 论文',
    '大学英语六级 考试时间',
    'Python 读取 Excel 表格',
    '北京 周末 天气',
    '挑战杯 参赛条件',
    'site:arxiv.org large language model agent',
    '普通话水平测试 报名 北京',
    '学术论文 参考文献 格式',
  ];

  static const _desktop =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36';

  /// 百度电脑版与手机版页面的写法不同，各测一遍。
  static final _engines =
      <String, ({String? agent, Uri Function(String) url, ProbePage Function(Uri, String) read})>{
        '百度电脑版': (agent: _desktop, url: (q) => Uri.https('www.baidu.com', '/s', {'wd': q}), read: readBaidu),
        '百度手机版': (agent: null, url: (q) => Uri.https('m.baidu.com', '/s', {'word': q}), read: readBaidu),
        '必应': (agent: _desktop, url: (q) => Uri.https('cn.bing.com', '/search', {'q': q}), read: readBing),
        '360': (agent: _desktop, url: (q) => Uri.https('www.so.com', '/s', {'q': q}), read: read360),
      };

  final _lines = <String, List<String>>{};
  String? _running;

  Future<void> _run(String name) async {
    final engine = _engines[name]!;
    final lines = _lines[name] = [];
    setState(() => _running = name);
    for (final query in _queries) {
      final watch = Stopwatch()..start();
      var stop = false;
      String line;
      try {
        final page = await renderPage(engine.url(query), userAgent: engine.agent);
        final got = engine.read(page.url, page.html);
        final head = '$query\n${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，${got.hits.length} 条';
        // 要求验证就停下，不接着试。
        stop = got.verify;
        line = got.verify
            ? '$head，要求验证，已停止'
            : got.hits.isEmpty
            ? '$head\n页面：${page.url.host} ${got.title}\n${got.text}'
            : '$head\n${[for (final h in got.hits.take(3)) '${h.title}（${h.url.host}）'].join('\n')}';
      } on Object catch (error) {
        line = '$query\n${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，失败：$error';
      }
      if (!mounted) return;
      setState(() => lines.add(line));
      if (stop) break;
    }
    setState(() => _running = null);
  }

  Future<void> _runAll() async {
    for (final name in _engines.keys) {
      if (!mounted) return;
      await _run(name);
    }
  }

  String get _report => [
    for (final MapEntry(:key, :value) in _lines.entries) '$key\n\n${value.join('\n\n')}',
  ].join('\n\n');

  @override
  Widget build(BuildContext context) => Scaffold(
    body: RucPage(
      title: '网页搜索测试',
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        SettingsGroup(
          first: true,
          footer: '每项连续搜索 ${_queries.length} 次，搜索词是固定的。测试时不要离开本页。',
          children: [
            SettingsTile(title: '依次测试全部', onTap: _running != null ? null : _runAll),
            for (final name in _engines.keys)
              SettingsTile(
                title: _running == name ? '$name：正在搜索第 ${_lines[name]!.length + 1} 个' : '测试 $name',
                subtitle: (_lines[name] ?? const []).isEmpty ? null : _lines[name]!.join('\n\n'),
                onTap: _running != null ? null : () => _run(name),
              ),
          ],
        ),
        SettingsGroup(
          children: [
            SettingsTile(
              title: '复制结果',
              onTap: _lines.isEmpty || _running != null
                  ? null
                  : () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await Clipboard.setData(ClipboardData(text: _report));
                      messenger.showRucSnackBar('已复制');
                    },
            ),
          ],
        ),
      ],
    ),
  );
}

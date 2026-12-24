import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../ui/settings/settings_widgets.dart';
import '../web/engine.dart';
import '../web/engines.dart';
import '../web/open_results.dart';
import '../web/papers.dart';
import '../web/search.dart';

/// 测试用，不进正式版：在这台手机的不可见 WebView 里打开搜索引擎的结果页，看能不能取到结果、
/// 要多久、连着搜会不会要求验证。
class SearchProbePage extends StatefulWidget {
  const SearchProbePage({super.key});

  @override
  State<SearchProbePage> createState() => _SearchProbePageState();
}

class _SearchProbePageState extends State<SearchProbePage> {
  /// 两次之间停一会儿：平时一次对话也就搜几次，连续不停地搜不是真实的用法。
  static const _pause = Duration(seconds: 5);

  static const _queries = [
    '全国大学生数学建模竞赛 报名时间',
    'Attention Is All You Need 论文',
    '大学英语六级 考试时间',
    '北京 周末 天气',
    '普通话水平测试 报名 北京',
  ];

  final _lines = <String, List<String>>{};
  String? _running;

  static const _together = '合并搜索';

  /// 一家一家地查，看它自己的结果。
  Future<(String, bool)> _one(WebEngine engine, WebQuery query) async {
    final opened = await openSearchResults(engine.address(query, DateTime.now()), until: engine.result);
    final page = engine.parse(opened.url, opened.html, DateTime.now());
    if (page.verify) return ('要求验证，已停止', true);
    return ('${page.hits.length} 条\n${page.hits.isEmpty ? '停在 ${opened.url.host}${opened.url.path}' : _top(page.hits)}', false);
  }

  /// 正式用的搜法：几家一起查再合并。
  Future<(String, bool)> _all(WebSearcher searcher, WebQuery query) async {
    final got = await searcher.search(query);
    final failed = [for (final MapEntry(:key, :value) in got.failed.entries) '$key${value.label}'];
    return ('${got.hits.length} 条${failed.isEmpty ? '' : '，${failed.join('，')}'}\n${_top(got.hits)}', false);
  }

  static String _top(List<WebHit> hits) => [for (final h in hits.take(3)) '${h.title}（${h.site}）'].join('\n');

  Future<void> _run(String name) async {
    if (_sources.where((s) => s.name == name).firstOrNull case final PaperSource source) return _runPapers(source);
    final engine = webEngines.where((e) => e.name == name).firstOrNull;
    final searcher = WebSearcher(engines: webEngines, open: openSearchResults);
    final lines = _lines[name] = [];
    setState(() => _running = name);
    for (final text in _queries) {
      final watch = Stopwatch()..start();
      var (result, stop) = ('', false);
      try {
        (result, stop) = engine == null ? await _all(searcher, WebQuery(text)) : await _one(engine, WebQuery(text));
      } on Object catch (error) {
        result = '失败：$error';
      }
      if (!mounted) return;
      setState(() => lines.add('$text\n${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，$result'));
      // 要求验证就停下，不接着试。
      if (stop) break;
      await Future<void>.delayed(_pause);
    }
    setState(() => _running = null);
  }

  static const _papers = [
    '数字经济 高质量发展',
    '红楼梦 叙事',
    '数字金融 author:黄益平',
    'speculative decoding',
  ];

  static final _sources = <PaperSource>[const BaiduScholar(open: openSearchResults), OpenAlex(), Arxiv()];

  Future<void> _runPapers(PaperSource source) async {
    final lines = _lines[source.name] = [];
    setState(() => _running = source.name);
    for (final text in _papers) {
      final query = PaperQuery.parse(text);
      if (!source.answers(query)) continue;
      final watch = Stopwatch()..start();
      String result;
      try {
        final got = await source.search(query);
        result = '${got.length} 条\n${[for (final p in got.take(3)) '${p.title}（${p.venue}，${p.date?.year}）'].join('\n')}';
      } on PaperSourceFailure catch (error) {
        result = '失败：${error.reason}';
      } on Object catch (error) {
        result = '失败：$error';
      }
      if (!mounted) return;
      setState(() => lines.add('$text\n${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，$result'));
      await Future<void>.delayed(_pause);
    }
    setState(() => _running = null);
  }

  static final _names = [_together, for (final e in webEngines) e.name, for (final s in _sources) s.name];

  Future<void> _runAll() async {
    for (final name in _names) {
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
          footer: '每项搜索约 ${_queries.length} 次，每次间隔 ${_pause.inSeconds} 秒，搜索词是固定的。测试时不要离开本页。',
          children: [
            SettingsTile(title: '依次测试全部', onTap: _running != null ? null : _runAll),
            for (final name in _names)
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

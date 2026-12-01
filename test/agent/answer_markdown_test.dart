import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/citations.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/ui/assistant/answer_markdown.dart';
import 'package:rucgo/ui/assistant/citation_views.dart';
import 'package:rucgo/ui/assistant/streaming_text.dart';

String plain(List<AnswerBlock> blocks) => blocks.map((b) => b.text).join();

/// 逐字喂进来时，排出来的文字每一步都只往后长；答完以后的全文也是在最后一步后面接着长。
void expectGrowsOnly(String answer) {
  var before = '';
  for (var i = 1; i <= answer.length; i++) {
    final now = plain(parseAnswer(answer.substring(0, i), streaming: true));
    expect(now.startsWith(before), isTrue,
        reason: '第 $i 个字（${answer.substring(0, i).replaceAll('\n', r'\n')}）：「$before」→「$now」');
    before = now;
  }
  expect(plain(parseAnswer(answer)).startsWith(before), isTrue);
}

void main() {
  group('解析', () {
    test('加粗、链接、普通文字', () {
      final blocks = parseAnswer('已提交，**审核需 3 天**。详见[办事指南](https://service.ruc.edu.cn/a)。');
      expect(blocks, hasLength(1));
      final runs = blocks.single.runs;
      expect([for (final r in runs) r.text], ['已提交，', '审核需 3 天', '。详见', '办事指南', '。']);
      expect(runs[1].bold, isTrue);
      expect(runs[3].link, Uri.parse('https://service.ruc.edu.cn/a'));
      expect(runs[0].bold || runs[0].link != null, isFalse);
    });

    test('列表：无序、有序、项里的段落与嵌套', () {
      final blocks = parseAnswer('明天有两节课：\n\n- 高等数学\n- 线性代数\n  - 在公教一楼\n\n3. 第三\n4. 第四');
      expect([for (final b in blocks) (b.marker, b.indent, b.text)], [
        (null, 0, '明天有两节课：'),
        ('•', 0, '高等数学'),
        ('•', 0, '线性代数'),
        ('•', 1, '在公教一楼'),
        ('3.', 0, '第三'),
        ('4.', 0, '第四'),
      ]);
    });

    test('标题、表格、代码、斜体按原样的文字排', () {
      expect(plain(parseAnswer('## 结果')), '## 结果');
      expect(plain(parseAnswer('| 课程 | 成绩 |\n|---|---|')), '| 课程 | 成绩 |\n|---|---|');
      expect(plain(parseAnswer('    缩进的一行')), '    缩进的一行');
      expect(plain(parseAnswer('文件名 a_b_c.pdf')), '文件名 a_b_c.pdf');
      expect(parseAnswer('*斜体*').single.runs.single.bold, isFalse);
    });

    test('只认 http、https 的链接', () {
      expect(parseAnswer('[打开](javascript:alert(1))').single.runs.single.link, isNull);
      expect(parseAnswer('[打开](tel:123)').single.runs.single.link, isNull);
    });

    test('单个换行照样换行', () {
      expect(plain(parseAnswer('第一行\n第二行')), '第一行\n第二行');
    });
  });

  group('流式途中的半截标记', () {
    test('没配对的加粗先补上另一半', () {
      final blocks = parseAnswer('结论：**通过', streaming: true);
      expect(blocks.single.runs.last.text, '通过');
      expect(blocks.single.runs.last.bold, isTrue);
      expect(plain(parseAnswer('结论：**', streaming: true)), '结论：');
      expect(plain(parseAnswer('结论：*', streaming: true)), '结论：');
      expect(parseAnswer('**通过 中', streaming: true).single.runs.single.text, '通过 中');
    });

    test('写了一半的链接先只排文字', () {
      for (final text in ['看[指南', '看[指南]', '看[指南](', '看[指南](https://serv']) {
        final blocks = parseAnswer(text, streaming: true);
        expect(plain(blocks), '看指南', reason: text);
        expect(blocks.single.runs.every((r) => r.link == null), isTrue, reason: text);
      }
      expect(parseAnswer('看[指南](https://a.cn)', streaming: true).single.runs.last.link, Uri.parse('https://a.cn'));
    });

    test('只有记号的末行先不排', () {
      expect(plain(parseAnswer('有两项：\n-', streaming: true)), '有两项：');
      expect(plain(parseAnswer('有两项：\n1', streaming: true)), '有两项：');
      expect(plain(parseAnswer('有两项：\n1. ', streaming: true)), '有两项：');
    });

    test('逐字喂进来，排出来的文字只往后长', () {
      expectGrowsOnly('你的申请**已通过**，审核人是张老师。');
      expectGrowsOnly('明天有两节课：\n\n- **高等数学** 8:00\n- 线性代数 10:00\n\n详见[课表](https://a.cn/x)。');
      expectGrowsOnly('需要准备：\n1. 身份证\n2. 学生证\n3. **两张**照片');
      expectGrowsOnly('先看[办事指南](https://service.ruc.edu.cn/v2/matter/start?id=377)，再按**提交申请**。');
      expectGrowsOnly('12 月 5 日前交材料[n_3]。名单另见附件[n_3, f_2]，**周五**公示【l_5】。');
    });
  });

  group('来源标注', () {
    test('句末的编号成一处标注，前面的空格去掉；Markdown 链接不算', () {
      final runs = parseAnswer('12 月 5 日截止 [n_3][l_5]。详见[指南](https://a.cn/g)，或[n_3，f_2]。').single.runs;
      expect([for (final r in runs) r.cite ?? r.text], ['12 月 5 日截止', 'n_3', 'l_5', '。详见', '指南', '，或', 'n_3', 'f_2', '。']);
      expect(runs[1].text, AnswerRun.citeText);
      expect(runs[4].link, Uri.parse('https://a.cn/g'));
    });

    test('全角括号与脚注写法也认', () {
      final runs = parseAnswer('见通知【n_1】与原文[^l_2]。').single.runs;
      expect([for (final r in runs) if (r.cite != null) r.cite], ['n_1', 'l_2']);
    });

    test('流式时写了一半的标注先不排', () {
      for (final tail in ['[', '[n', '[n_', '[n_3', '[n_3, l', '【n_']) {
        expect(plain(parseAnswer('周五截止$tail', streaming: true)), '周五截止', reason: tail);
      }
    });

    test('按第一次出现编号；同一个网址不论用哪个编号写都是同一个号；不是来源、找不到的丢掉', () {
      final page = Uri.parse('http://grs.ruc.edu.cn/info/1033/3422.htm');
      final items = <String, ViewItem>{
        'l_5': PageItem(CampusPage(url: page, title: '结项通知')),
        'n_2': PageItem(CampusPage(url: page.replace(fragment: 'top'), title: '结项通知')),
        'f_1': PageItem(CampusPage(url: Uri.parse('http://grs.ruc.edu.cn/f/1.pdf'), title: '附件', attachment: true)),
      };
      final c = Citations.of('先看[l_5]。再看[m_1][n_9]。同一页[n_2]，附件[f_1]。', (id) => items[id]);
      expect(c.sources, hasLength(2));
      expect([c.number('l_5'), c.number('n_2'), c.number('f_1'), c.number('m_1'), c.number('n_9')], [1, 1, 2, null, null]);
      expect(stripCites('先看[l_5]。附件[f_1, n_2]。'), '先看。附件。');
    });
  });

  group('StreamingText', () {
    Widget host(String text, {required bool streaming}) => MaterialApp(
          theme: rucTheme(Brightness.light),
          home: Scaffold(
            body: StreamingText(text: text, streaming: streaming, style: const TextStyle(fontSize: 16, color: Colors.black)),
          ),
        );

    testWidgets('答完以后加粗、链接都排出来，可以选中，链接可点', (tester) async {
      await tester.pumpWidget(host('先看[办事指南](https://a.cn/g)，**今天**截止。\n\n- 第一\n- 第二', streaming: false));
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.text('•'), findsNWidgets(2));
      final rich = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text as TextSpan).toList();
      final spans = <TextSpan>[];
      for (final r in rich) {
        r.visitChildren((s) {
          if (s is TextSpan && s.text != null) spans.add(s);
          return true;
        });
      }
      expect(spans.firstWhere((s) => s.text == '办事指南').recognizer, isNotNull);
      expect(spans.firstWhere((s) => s.text == '今天').style?.fontWeight, FontWeight.w700);
      expect(spans.any((s) => s.text?.contains('**') ?? false), isFalse);
    });

    testWidgets('来源标注画成带号的角标，找不到的不画；点角标给出号', (tester) async {
      final items = <String, ViewItem>{
        'n_3': PageItem(CampusPage(url: Uri.parse('http://a.ruc.edu.cn/1.htm'), title: '甲')),
        'l_5': PageItem(CampusPage(url: Uri.parse('http://a.ruc.edu.cn/2.htm'), title: '乙')),
      };
      const text = '周五截止[l_5]。另见[n_3][m_9]。';
      final citations = Citations.of(text, (id) => items[id]);
      int? tapped;
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: StreamingText(
            text: text,
            streaming: false,
            style: const TextStyle(fontSize: 16, color: Colors.black),
            citations: citations,
            onCite: (n) => tapped = n,
          ),
        ),
      ));
      expect(tester.widgetList<CiteMark>(find.byType(CiteMark)).map((m) => m.number), [1, 2]);
      // 角标只有数字那么宽，跟在字后面，不撑满一行。
      for (final mark in find.byType(CiteMark).evaluate()) {
        expect(tester.getSize(find.byWidget(mark.widget)).width, lessThan(30));
      }
      final plainText = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).join();
      expect(plainText, isNot(contains('[')));
      await tester.tap(find.byType(CiteMark).last);
      expect(tapped, 2);
    });

    testWidgets('流式途中按词淡入，不露出星号', (tester) async {
      await tester.pumpWidget(host('', streaming: true));
      await tester.pumpWidget(host('结论：**通', streaming: true));
      await tester.pump(const Duration(milliseconds: 16));
      final rich = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).join();
      expect(rich, contains('结论：通'));
      expect(rich, isNot(contains('*')));
      expect(find.byType(SelectionArea), findsNothing);
      await tester.pumpWidget(host('结论：**通过**。', streaming: false));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionArea), findsOneWidget);
    });
  });
}

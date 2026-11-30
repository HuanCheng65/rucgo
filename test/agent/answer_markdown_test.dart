import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/ui/assistant/answer_markdown.dart';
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

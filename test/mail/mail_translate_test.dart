import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/mail_translate.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_pieces.dart';
import 'package:rucgo/mail/mail_text.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/state/mail_translation.dart';

import '../agent/scripted_model.dart';

MailMessage _message(String plain, {String? rich, String subject = 'Hello there'}) => MailMessage(
      summary: MailSummary(
        account: 'a',
        folder: 'INBOX',
        uid: 1,
        subject: subject,
        from: const MailPerson('chairs@conf27.example', 'Program Chairs'),
        date: DateTime(2026, 12, 23),
      ),
      text: tidyText(plain),
      plain: plain,
      html: rich,
    );

List<String> _sources(MailParts parts) => [for (final p in parts.pieces) p.source];

Future<Map<int, String>> _run(ScriptedModel model, MailParts parts, {Map<int, String> done = const {}}) async {
  final got = {...done};
  await translateMail(
    model,
    pieces: parts.pieces,
    target: MailLanguage.zh,
    context: '发件人：A',
    done: done,
    onPiece: (id, text) => got[id] = text,
    cancelled: Completer<void>().future,
  );
  return got;
}

void main() {
  test('提示词与评测用的那份一致', () {
    final file = File('tool/mail_translate_eval/prompt.md').readAsStringSync().trim();
    expect(MailLanguage.zh.prompt.trim(), file.replaceAll('{target}', '简体中文'));
    expect(MailLanguage.en.prompt, isNot(contains(r'$')));
  });

  group('只有字的信', () {
    test('按列断开的行接回去，签名、列表、空行照旧分段', () {
      final parts = mailParts(_message('''
Dear authors,

Congratulations again on having your paper accepted to Conf '27! As we
finalize the program, we need to know who will be presenting each paper
at the conference.
Please note the following:
- Registration closes on January 25 and there will be no extension at all,
  so please register early.
- Posters are A0.

Best regards,
Program Chairs
'''));
      expect(_sources(parts).skip(1), [
        'Dear authors,',
        "Congratulations again on having your paper accepted to Conf '27! As we finalize the program, we need to know who will be presenting each paper at the conference.",
        'Please note the following:',
        '- Registration closes on January 25 and there will be no extension at all, so please register early.',
        '- Posters are A0.',
        'Best regards,',
        'Program Chairs',
      ]);
    });

    test('整段不断行的信不接', () {
      final long = 'This paragraph is written as one very long line, the way most mail clients do it today. ' * 2;
      final parts = mailParts(_message('$long\nThanks for reading all of this, and please reply soon!\nJohn'));
      expect(parts.text, hasLength(3));
    });

    test('网址、邮箱换成标记，分不清月日的日期锁住', () {
      final parts = mailParts(_message('Reply to a.b@x.example by 05/02/2027, see https://x.example/a?b=1&c=2. Due 25/01/2027.'));
      final piece = parts.pieces[1];
      expect(piece.source, 'Reply to <x1/> by <x2>05/02/2027</x2>, see <x3/>. Due 25/01/2027.');
      expect(
        piece.render('请在 <x2>2027年2月5日</x2> 前回复 <x1/>，见 <x3/>。<b>1 &lt; 2 & 3</b>'),
        '请在 05/02/2027 前回复 a.b@x.example，见 <a href="https://x.example/a?b=1&amp;c=2">https://x.example/a?b=1&amp;c=2</a>。'
        '&lt;b&gt;1 &lt; 2 &amp; 3&lt;/b&gt;',
        reason: '模型写的标签只当文字',
      );
      expect(piece.render('请回复 <x1/>'), isNull, reason: '丢了标记');
      expect(piece.render('请回复 <x1/>', loose: true), contains('https://x.example'), reason: '丢了的网址接在后面');
    });

    test('之前的往来不译，转发来的译', () {
      final reply = mailParts(_message('Sounds good to me.\n\nOn Mon, Dec 21, 2026 at 9:00 AM, Li wrote:\n> Can we meet?'));
      expect(_sources(reply).skip(1), ['Sounds good to me.']);
      expect(reply.quoted.expand((l) => l.lines), ['On Mon, Dec 21, 2026 at 9:00 AM, Li wrote:', '> Can we meet?']);
      final forward = mailParts(_message('FYI, see below.\n\n---------- Forwarded message ---------\nThe room has changed.'));
      expect(_sources(forward).skip(1), ['FYI, see below.', '---------- Forwarded message ---------', 'The room has changed.']);
    });
  });

  group('有版式的信', () {
    const rich = '<html><body><table bgcolor="#eee"><tr><td style="color:red"><b>Hello</b> <span>and welcome</span></td>'
        '<td><img src="https://x.example/a.png" width="300" height="80"></td></tr></table>'
        '<div>First line<br><br>Second line with <a href="https://x.example/form" style="color:blue"><b>the form</b></a> inside'
        '<p>Only <i>one</i></p></div>'
        '<p><strong>All bold here</strong></p>'
        '<div style="display:none">Hidden preview text</div>'
        '<p>© 2026</p>'
        '<a href="https://x.example/go" style="display:block"><div>Open it</div></a></body></html>';

    test('挨着的文字算一段，标签留在原处', () {
      final parts = mailParts(_message('x', rich: rich));
      expect(_sources(parts), [
        'Hello there',
        '<x1>Hello</x1> and welcome',
        'First line',
        'Second line with <x1>the form</x1> inside',
        'Only <x1>one</x1>',
        'All bold here',
        'Open it',
      ]);
      final done = {
        1: '<x1>你好</x1>，欢迎',
        2: '第一行',
        3: '第二行里有<x1>表单</x1><script>alert(1)</script>',
        4: '只有<x1>一个</x1>',
        5: '全部加粗',
        6: '打开',
      };
      final page = html.parse(parts.translated(done));
      expect(page.querySelector('td [data-t]')!.innerHtml, '<b>你好</b>，欢迎');
      expect(page.querySelector('td')!.attributes['style'], 'color:red');
      final link = page.querySelector('a[href="https://x.example/form"]')!;
      expect(link.outerHtml, '<a href="https://x.example/form" style="color:blue"><b>表单</b></a>');
      expect(page.querySelectorAll('script'), isEmpty);
      expect(page.querySelector('strong')!.text, '全部加粗');
      expect(page.querySelector('a[href="https://x.example/go"] div')!.text, '打开');
      expect(page.body!.text, contains('Hidden preview text'));
    });

    test('标出处时照纯文字切', () {
      expect(mailParts(_message('Hello world', rich: rich), whole: true).html, isNull);
    });
  });

  group('翻译', () {
    final parts = mailParts(_message('One here\n\nTwo with https://x.example/a\n\nThree here'));

    test('一段段交出来，漏的和标记不对的再译一次', () async {
      final model = ScriptedModel([
        [
          const TextDelta('<mail>\n<p id="0">你好</p>\n<p id=“1”>一'),
          const TextDelta('</p><p id="2">二</p>'),
          done,
        ],
        [const TextDelta('<p id="2">二，见 <x1/></p><p id="3">三</p>'), done],
      ]);
      expect(await _run(model, parts), {0: '你好', 1: '一', 2: '二，见 <x1/>', 3: '三'});
      final again = model.requests.last.last.content.toString();
      expect(again, contains('<p id="2">Two with <x1/></p>\n<p id="3">Three here</p>'));
      expect(again, isNot(contains('<p id="1">')));
      expect(again, contains('译文：一'));
    });

    test('断了以后只译剩下的', () async {
      final model = ScriptedModel([
        [const TextDelta('<p id="3">三</p>'), done],
      ]);
      await _run(model, parts, done: {0: '你好', 1: '一', 2: '二 <x1/>'});
      expect(model.requests.single.last.content.toString(), isNot(contains('<p id="0">')));
    });

    test('什么都没译出来要报错', () async {
      await expectLater(_run(ScriptedModel([[const TextDelta('好的'), done]]), parts), throwsA(isA<LlmError>()));
    });
  });

  test('外文按字数算，中英对照的不算', () async {
    Future<String?> detect(String text) async =>
        text.length < 8 ? null : (RegExp(r'[\u4e00-\u9fff]').hasMatch(text) ? 'zh' : 'en');
    Future<bool> foreign(String text, [MailLanguage to = MailLanguage.zh]) => isForeign(mailParts(_message(text)).pieces, to, detect);
    expect(await foreign('The seminar has moved to Room 0512.\nThanks'), isTrue);
    expect(await foreign('组会改到周四下午两点，地点在明德主楼。'), isFalse);
    expect(await foreign('组会改到周四下午两点，地点在明德主楼，请大家提前十分钟到场。\nThe group meeting has moved to Thursday at 2 pm.'), isFalse);
    expect(await foreign('组会改到周四下午两点，地点在明德主楼。', MailLanguage.en), isTrue);
    expect(await foreign('ok'), isTrue, reason: '主题 Hello there 认得出');
  });
}

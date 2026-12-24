// 应用改过的学校正文：排版留着，能执行、能联网、能操作门户的都去掉。
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/record_services.dart';
import 'package:rucgo/plugins/school_html.dart';

import '../support/records.dart' as school;

void main() {
  const original = '<p style="background:url(/bg.png)">放假<img src="/a.png"></p>';

  test('没改的原样；改了字、加了段落照样留着排版和原来的图', () {
    expect(safeSchoolHtml(original, original), original);
    expect(
      safeSchoolHtml('<h2 style="color:red">重点</h2>$original<o:p>多的<b>字</b></o:p><!-- 注释 -->', original),
      '<h2 style="color:red">重点</h2>$original多的<b>字</b>',
    );
  });

  test('脚本、事件、表单、新的图片地址、会取东西的样式都去掉', () {
    for (final (bad, want) in [
      ('<script>alert(1)</script>字', '字'),
      ('<p onclick="x()">字</p>', '<p>字</p>'),
      ('<img src="https://evil.example/?d=1" onerror="x()">字', '字'),
      ('<img src="https://my.ruc.edu.cn/logout">字', '字'),
      ('<a href="javascript:x()">字</a>', '<a>字</a>'),
      ('<a href=" java\nscript:x()">字</a>', '<a>字</a>'),
      ('<a href="https://www.ruc.edu.cn/">字</a>', '<a href="https://www.ruc.edu.cn/">字</a>'),
      ('<form action="/logout"><input></form>字', '字'),
      ('<iframe srcdoc="<script>x()</script>"></iframe>字', '字'),
      ('<svg><script>x()</script></svg>字', '字'),
      ('<math><mi><style><img src=x onerror=x()></style></mi></math>字', '字'),
      ('<p style="background:url(https://evil.example)">字</p>', '<p>字</p>'),
      (r'<p style="background:u\72l(https://evil.example)">字</p>', '<p>字</p>'),
      ('<x-tag onclick="x()"><script>x()</script><i>字</i></x-tag>', '<i>字</i>'),
      ('<div background="https://evil.example" class="file">字</div>', '<div>字</div>'),
      ('&lt;script&gt;x()&lt;/script&gt;', '&lt;script&gt;x()&lt;/script&gt;'),
    ]) {
      expect(safeSchoolHtml(bad, original), want, reason: bad);
    }
  });

  test('通知正文：只改开放的几项，附件、编号照原样', () {
    final json = (noticeDetailDataJs.encodeResult(school.notice)! as Map).cast<String, Object?>();
    expect(noticeDetailDataJs.decodeResult(json, school.notice), same(school.notice));
    final out = noticeDetailDataJs.decodeResult(
      {...json, 'id': 9, 'title': '寒假安排（已读）', 'html': '<b>放假</b><script>x()</script>'},
      school.notice,
    );
    expect((out.id, out.title, out.contentHtml), (1, '寒假安排（已读）', '<b>放假</b>'));
    expect(out.attachments, same(school.notice.attachments));
  });
}

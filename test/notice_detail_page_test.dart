import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/ui/notices/notice_detail_page.dart';

import 'support/fake_web.dart';

/// 给了 NOTICE_SHOTS（一个文件夹）就把网页存成 notice*.html；里面已经有浏览器截好的
/// web-*.png 时，拼上顶栏存成整页的图。
final _shots = Platform.environment['NOTICE_SHOTS'];
final _boundary = GlobalKey();

NoticeDetail _sample() => parseNoticeDetail(asJsonObject(File('test/fixtures/notice_detail.json').readAsStringSync()));

NoticeDetail _notice(String html, {List<String> files = const [], List<String> categories = const ['公告']}) => NoticeDetail(
      id: 1,
      articleId: 1,
      title: '示例通知',
      org: '示例部门',
      publishedAt: DateTime(2026, 12, 20),
      categories: categories,
      visitCount: 3,
      contentHtml: html,
      attachments: [for (final name in files) NoticeAttachment(name: name, url: Uri.parse('https://example.com/x'))],
    );

Future<FakeWeb> _open(WidgetTester tester, NoticeDetail notice, {Brightness brightness = Brightness.light, ui.Image? picture}) async {
  tester.view
    ..physicalSize = const Size(780, 1688)
    ..devicePixelRatio = 2
    ..padding = const FakeViewPadding(top: 80, bottom: 40);
  addTearDown(tester.view.reset);
  final web = FakeWeb(picture: picture);
  web.install();
  await tester.pumpWidget(RepaintBoundary(
    key: _boundary,
    child: ProviderScope(
      overrides: [noticeDetailProvider(1).overrideWith((ref) async => notice)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: rucTheme(brightness),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: NoticeDetailPage(id: 1, title: notice.title),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  web.loaded();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return web;
}

void main() {
  testWidgets('整页一个网页，自己滚；上下让出顶栏与手势条', (tester) async {
    final web = await _open(tester, _notice('<p>正文</p>', files: ['附件 1.pdf']));
    expect(web.settings.useHybridComposition, isFalse);
    expect(web.settings.disableVerticalScroll, isNot(true));
    expect(find.byType(CustomScrollView), findsNothing);
    expect(web.page, contains('--top: 92.0px; --bottom: 48.0px'));
    expect(web.page, contains('示例部门  12月20日'));

    tester.view.padding = const FakeViewPadding(top: 100, bottom: 40);
    await tester.pump();
    expect(web.scripts.single, contains('--top: 102.0px'));
  });

  testWidgets('往下滚顶栏让开，停在半截时补完，往回滚又出来', (tester) async {
    final web = await _open(tester, _notice('<p>正文</p>'));
    double title() => tester.getTopLeft(find.text('示例通知')).dy;
    final top = title();
    web.scroll(30);
    await tester.pump();
    expect(title(), closeTo(top - 30, 0.5));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(seconds: 1));
    expect(title(), closeTo(top, 0.5), reason: '离顶端不到一个顶栏高，退回来');
    for (var y = 60.0; y <= 600; y += 60) {
      web.scroll(y);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(title(), closeTo(top - 52, 0.5));
    web.scroll(540);
    await tester.pump();
    expect(title(), closeTo(top, 0.5));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('名字里的符号照原样显示，正文没闭合的标签不影响附件，点附件只认自己的编号', (tester) async {
    final web = await _open(tester, _notice('<div><b>没有闭合<table><tr><td>一', files: ['<img src=x>&.pdf'], categories: ['<公告>']));
    expect(web.page, contains('&lt;公告&gt;'));
    expect(web.page, contains('&lt;img src=x&gt;&amp;.pdf'));
    expect(web.page, contains('</td></tr></tbody></table></b></div></main>'));
    web.handlers['openFile']!([9]);
    await tester.pump();
    expect(web.scripts, isEmpty);
  });

  for (final brightness in Brightness.values) {
    testWidgets('存图 ${brightness.name}', (tester) async {
      final suffix = brightness == Brightness.dark ? '-dark' : '';
      await tester.runAsync(() async {
        Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
        for (final (family, path) in [
          ('Roboto', Platform.environment['MAIL_SHOTS_FONT']!),
          ('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ]) {
          await (FontLoader(family)..addFont(file(path))).load();
        }
      });
      for (final part in ['top', 'middle', 'end']) {
        final png = File('$_shots/web-$part$suffix.png');
        final picture = !png.existsSync()
            ? null
            : await tester.runAsync(() async => (await (await ui.instantiateImageCodec(png.readAsBytesSync())).getNextFrame()).image);
        final web = await _open(tester, _sample(), brightness: brightness, picture: picture);
        File('$_shots/notice$suffix.html').writeAsStringSync(web.page);
        if (picture == null) continue;
        if (part != 'top') {
          web.scroll(500);
          web.scroll(400);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.runAsync(() async {
          final image = await (_boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$_shots/page-$part$suffix.png').writeAsBytes(data!.buffer.asUint8List());
        });
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: _shots == null);
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/systems/library/library_proxy.dart';

void main() {
  final home = Uri.parse('http://abcdef27dade16e4a484dhsession0token.libproxy.ruc.edu.cn/index.html?a=1');

  test('换到万方的另一个网站：前缀和会话不变，一律 https', () {
    expect(
      wanfangAddress(home, WanfangSites.download, '/file/download/perio_x.aspx').toString(),
      'https://abcde${WanfangSites.download}ssession0token.libproxy.ruc.edu.cn/file/download/perio_x.aspx',
    );
  });

  test('认不出的地址返回 null', () {
    for (final other in [
      'https://libproxy.ruc.edu.cn/entry.do',
      'https://abcde0000000000000000ssession.libproxy.ruc.edu.cn/',
      'https://abcdef27dade16e4a484dssession.libproxy.ruc.edu.cn.example.com/',
    ]) {
      expect(wanfangAddress(Uri.parse(other), WanfangSites.article, '/'), isNull, reason: other);
    }
  });

  test('会话不出现在给人看的文字里，入口地址原样', () {
    final masked = maskProxy('下载 $home 失败，入口 ${LibraryDatabase.wanfang.entry}');
    expect(masked, isNot(contains('session0token')));
    expect(masked, contains('http://***.libproxy.ruc.edu.cn/index.html'));
    expect(masked, contains('https://libproxy.ruc.edu.cn/entry.do?rid=84&uid=195'));
  });

  test('万方中间页：取框架里的文件地址；没有框架返回 null', () {
    final page = Uri.parse('https://x.libproxy.ruc.edu.cn/file/download/perio_x.aspx');
    expect(
      wanfangFile(page, '<iframe id="dataIframe" src="/summary"></iframe>'
          '<iframe src="/NewFulltext?type=perio&amp;resourceId=x&amp;transaction=a%2Bb" id="downloadIframe"></iframe>').toString(),
      'https://x.libproxy.ruc.edu.cn/NewFulltext?type=perio&resourceId=x&transaction=a%2Bb',
    );
    expect(wanfangFile(page, '<p>没有全文</p>'), isNull);
  });

  test('来源页：同站给完整地址，跨站只给网站名，https 去 http 不给', () {
    final page = Uri.parse('https://a.example.com/p?id=1#top');
    expect(refererFor(page, Uri.parse('https://a.example.com/f')), 'https://a.example.com/p?id=1');
    expect(refererFor(page, Uri.parse('https://b.example.com/f')), 'https://a.example.com/');
    expect(refererFor(page, Uri.parse('http://a.example.com/f')), isNull);
    expect(refererFor(null, page), isNull);
  });
}

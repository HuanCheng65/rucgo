import 'package:flutter_test/flutter_test.dart';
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
}

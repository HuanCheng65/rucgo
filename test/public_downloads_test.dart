import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/public_downloads.dart';

void main() {
  test('safeName 换掉不能做文件名的字符', () {
    expect(PublicDownloads.safeName('2026/12 通知:附件?.pdf'),
        '2026_12 通知_附件_.pdf');
    expect(PublicDownloads.safeName('  报名表.docx '), '报名表.docx');
  });

  test('safeName 空名或只剩点时给兜底名', () {
    expect(PublicDownloads.safeName(''), 'download');
    expect(PublicDownloads.safeName('..'), 'download');
  });
}

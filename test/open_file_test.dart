import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/open_file.dart';

void main() {
  test('Markdown 这类按纯文本打开，别的照原来的类型', () {
    expect(openType('信息学院2026新入职教师.md', null), 'text/plain');
    expect(openType('结果.JSON', 'application/octet-stream'), 'text/plain');
    expect(openType('报告.docx', null), isNull);
    expect(openType('讲义.pdf', 'application/pdf'), 'application/pdf');
  });
}

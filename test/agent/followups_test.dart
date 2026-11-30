import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/followups.dart';

void main() {
  test('答完：正文截到建议开头，建议至多两条', () {
    final split = splitSuggestions('已约好。\n<suggestions>["换一个","约后天的","再来一个"]</suggestions>');
    expect(split.text, '已约好。\n');
    expect(split.suggestions, ['换一个', '约后天的']);
  });

  test('没写建议或写得不对：没有建议，正文照样截掉那一段', () {
    expect(splitSuggestions('好的。').suggestions, isEmpty);
    final broken = splitSuggestions('好的。<suggestions>换一个</suggestions>');
    expect(broken.text, '好的。');
    expect(broken.suggestions, isEmpty);
  });

  test('流式：建议的开头吐到一半也先不显示', () {
    expect(visibleAnswer('已约好。<sugg'), '已约好。');
    expect(visibleAnswer('已约好。<suggestions>["换'), '已约好。');
    expect(visibleAnswer('a < b'), 'a < b');
    expect(visibleAnswer('已约好。'), '已约好。');
  });
}

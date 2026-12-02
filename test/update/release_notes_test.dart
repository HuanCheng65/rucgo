import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/manifest.dart';
import 'package:rucgo/update/release_notes.dart';

import '../support/update.dart';

void main() {
  group('parseMarkdown', () {
    test('按「## 分组」「- **要点** 说明」「- 一句话」读，别的行跳过', () {
      final sections = ReleaseNoteSection.parseMarkdown('''
开头的说明不算
## Remi
- **代办更多事项** 报名活动、评教
-   **办理后可撤销**   可在结果卡片上撤销

## 空组

## 修复
- 修正若干显示问题
* 别的列表记号不认
''');
      expect(sections.map((s) => s.title), ['Remi', '修复']);
      expect(sections[0].items.map((i) => (i.title, i.body)), [
        ('代办更多事项', '报名活动、评教'),
        ('办理后可撤销', '可在结果卡片上撤销'),
      ]);
      expect(sections[1].items.single.title, isNull);
      expect(sections[1].items.single.body, '修正若干显示问题');
    });

    test('仓库里每一份分组说明都读得出来，且有同名的逐行简版', () {
      final files = Directory('docs/release-notes')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.md'));
      expect(files, isNotEmpty);
      for (final file in files) {
        expect(
          ReleaseNoteSection.parseMarkdown(file.readAsStringSync()),
          isNotEmpty,
          reason: file.path,
        );
        expect(
          File(file.path.replaceFirst(RegExp(r'\.md$'), '.txt')).existsSync(),
          isTrue,
          reason: '${file.path} 缺逐行简版',
        );
      }
    });
  });

  group('latest.json 的 sections', () {
    test('有就读出来', () {
      final info = UpdateInfo.parse(
        fakeManifest(
          sections: '[{"title":"Remi","items":[{"title":"代办","body":"报名活动"},{"body":"一句话"}]}]',
        ),
      );
      expect(info.notes, hasLength(2));
      expect(info.sections.single.title, 'Remi');
      expect(info.sections.single.items.map((i) => (i.title, i.body)), [
        ('代办', '报名活动'),
        (null, '一句话'),
      ]);
    });

    test('没给时为空', () {
      expect(UpdateInfo.parse(fakeManifest()).sections, isEmpty);
    });

    test('格式不对不挡更新，退回逐行简版', () {
      for (final bad in [
        '"不是数组"',
        '[{"title":1,"items":[]}]',
        '[{"title":"Remi","items":[{"title":"缺说明"}]}]',
        '[{"title":"Remi","items":[{"title":3,"body":"x"}]}]',
      ]) {
        final info = UpdateInfo.parse(fakeManifest(sections: bad));
        expect(info.sections, isEmpty, reason: bad);
        expect(info.notes, hasLength(2));
      }
    });
  });

  test('打进包里的路径去掉提交号', () {
    expect(releaseNotesAsset('0.1.0-beta.3+abc1234'), 'docs/release-notes/0.1.0-beta.3.md');
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 能开关的自带插件，删掉文件夹和名单里那一行 App 就该照样能编译。所以别处不引用它，也不提它的名字。
void main() {
  const plugin = 'lib/plugins/builtin/ally/';

  /// 名单（`optionalPluginsProvider`）在这个文件里。
  const list = 'lib/state/plugins.dart';

  final others = {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart') && !f.path.startsWith(plugin) && !f.path.startsWith('lib/l10n/'))
        f.path: f.readAsStringSync(),
  };

  test('插件以外只有名单引用 Remi Ally 的文件', () {
    final import = RegExp(r'''(?:import|export)\s+'[^']*\bally/''');
    expect([for (final f in others.entries) if (import.hasMatch(f.value)) f.key], [list]);
    expect(import.allMatches(others[list]!), hasLength(1));
  });

  test('插件以外不按名字对 Remi Ally 特殊处理', () {
    final named = RegExp(r'\bAlly\b|\bally[A-Z]\w*|builtin\.one_chat');
    expect(
      {for (final f in others.entries) for (final m in named.allMatches(f.value)) '${f.key} ${m[0]}'},
      {'$list allyOptional'},
    );
  });
}

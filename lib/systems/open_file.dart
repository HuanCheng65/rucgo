import 'dart:io';

import 'package:open_filex/open_filex.dart';

/// 系统常常认不出、其实是纯文本的几种。
const _texts = {
  'md', 'markdown', 'json', 'jsonl', 'yaml', 'yml', 'toml', 'ini', 'tsv', 'py', 'ts', 'tsx', 'css', 'sql', 'tex', 'bib', //
};

/// 打开叫 [name] 的文件时写明哪种类型，[known] 是别处给的；为空的由系统按扩展名认。
///
/// 认不出类型时，系统会找声明了「什么都能打开」的应用，常常落到安装器或压缩软件上。写成 `text/plain`
/// 能打开的应用比 `text/markdown` 这些多。
String? openType(String name, String? known) => _texts.contains(name.split('.').last.toLowerCase()) ? 'text/plain' : known;

/// 用手机上的应用打开 [file]。没有能打开它的应用时返回 false。[type] 是已经知道的类型。
Future<bool> openFile(File file, {String? type}) async =>
    (await OpenFilex.open(file.path, type: openType(file.path, type))).type == ResultType.done;

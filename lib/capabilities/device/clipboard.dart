/// device.clipboard.write：把一段文字放进剪贴板（复制取件码这类）。只写不读：读剪贴板
/// 会拿到用户别处复制的东西，要用户自己粘贴进来。
library;

import 'package:flutter/services.dart';

import '../capability.dart';

List<Capability> clipboardCapabilities() => [
      Capability(
        name: 'device.clipboard.write',
        version: 1,
        consequence: Consequence.local,
        scope: 'clipboard',
        description: '把文字放进剪贴板。',
        run: (caller, a) async {
          await Clipboard.setData(ClipboardData(text: a.need<String>('text')));
          return null;
        },
      ),
    ];

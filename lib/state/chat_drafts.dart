/// 任务页、结果页的输入条里写到一半、还没发出的话：离开那一页也留着，再进来接着写。只在内存里。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/attachments.dart' show PickedFile;

typedef ChatDraft = ({String text, List<PickedFile> files});

class ChatDrafts {
  final _drafts = <String, ChatDraft>{};

  ChatDraft? of(String page) => _drafts[page];

  /// 离开 [page] 时留下 [draft]，为空就不留。
  void keep(String page, ChatDraft? draft) => draft == null ? _drafts.remove(page) : _drafts[page] = draft;
}

final chatDraftsProvider = Provider<ChatDrafts>((ref) => ChatDrafts(), name: 'chatDrafts');

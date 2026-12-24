/// 看信页里一封邮件的翻译：是不是外文、译到哪一段、现在看译文还是原文。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/llm_client.dart';
import '../agent/mail_translate.dart';
import '../agent/model_usage.dart';
import '../mail/mail_client.dart';
import '../mail/mail_pieces.dart';
import 'assistant_config.dart';
import 'mail.dart';
import 'mailbox.dart';

/// 认一段文字是什么语言，给 BCP 47 代码；认不出为空。
typedef LanguageDetector = Future<String?> Function(String text);

/// ML Kit 的语言识别，模型随应用打包，在本机运行。
final languageDetectorProvider = Provider<LanguageDetector>((ref) {
  const channel = MethodChannel('rucgo/language');
  return (text) async {
    try {
      final code = await channel.invokeMethod<String>('identify', {'text': text});
      return code == 'und' ? null : code;
    } on Exception catch (error) {
      // 认不出就不主动提，菜单里仍能翻译。
      debugPrint('语言识别失败：$error');
      return null;
    }
  };
}, name: 'languageDetector');

/// 汉字、假名、谚文一个字顶拼音文字三个字母，按这个算各占多少。
int _amount(String text) =>
    RegExp(r'\p{L}', unicode: true).allMatches(text).length +
    2 * RegExp(r'[\p{sc=Han}\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Hangul}]', unicode: true).allMatches(text).length;

/// 这封信要不要翻译才看得懂。逐段认，中英对照的信不算外文。
Future<bool> isForeign(List<MailPiece> pieces, MailLanguage target, LanguageDetector detect) async {
  final texts = [for (final p in pieces) (text: p.plain, amount: _amount(p.plain))]..sort((a, b) => b.amount - a.amount);
  var foreign = 0;
  var known = 0;
  // 长的几段就够判断了。
  final top = texts.take(16).toList();
  final codes = await Future.wait([for (final t in top) detect(t.text)]);
  for (final (i, t) in top.indexed) {
    final code = codes[i];
    if (code == null) continue;
    known += t.amount;
    if (code.split('-').first != target.name) foreign += t.amount;
  }
  return known > 0 && foreign / known > 0.7;
}

enum MailView { translated, both, original }

@immutable
class MailTranslation {
  const MailTranslation({
    this.foreign = false,
    this.started = false,
    this.running = false,
    this.view = MailView.translated,
    this.done = const {},
    this.error,
  });

  /// 是外文，正文上方给「翻译」。
  final bool foreign;

  /// 翻译过，或正在翻译。
  final bool started;
  final bool running;
  final MailView view;

  /// 译好的，段的编号到模型的原话。
  final Map<int, String> done;

  /// 断在半路的原因。
  final Object? error;

  bool get shown => started && view != MailView.original;

  MailTranslation copyWith({bool? running, MailView? view, Map<int, String>? done}) => MailTranslation(
        foreign: foreign,
        started: started,
        running: running ?? this.running,
        view: view ?? this.view,
        done: done ?? this.done,
        error: error,
      );
}

/// 按 [MailSummary.key] 一封一个，离开看信页就停。
final mailTranslationProvider = NotifierProvider.autoDispose.family<MailTranslator, MailTranslation, String>(
  MailTranslator.new,
  name: 'mailTranslation',
);

class MailTranslator extends Notifier<MailTranslation> {
  MailTranslator(this.mail);

  final String mail;

  late MailMessage _message;
  late MailParts _parts;
  late MailLanguage _target;
  late MailStore _store;
  Completer<void>? _cancel;

  @override
  MailTranslation build() {
    _store = ref.read(mailStoreProvider);
    ref.onDispose(() => _cancel?.complete());
    return const MailTranslation();
  }

  /// 正文变了就对不上，所以按正文存，不按哪封邮件。
  String get _file {
    final all = [_target.name, '$mailTranslateVersion', for (final p in _parts.pieces) p.source].join('\n');
    return 'translation-${sha1.convert(utf8.encode(all))}';
  }

  /// 信读出来了：译过的直接用，没译过的认一认语言。[auto] 时是外文就开始译。
  Future<void> open(MailMessage message, MailParts parts, MailLanguage target, {required bool auto}) async {
    _message = message;
    _parts = parts;
    _target = target;
    final saved = await _store.read(_file);
    if (!ref.mounted) return;
    if (saved case {'done': final Map<dynamic, dynamic> done, 'view': final String view} when done.isNotEmpty) {
      state = MailTranslation(
        foreign: true,
        started: true,
        view: MailView.values.asNameMap()[view] ?? MailView.translated,
        done: {for (final e in done.entries) int.parse('${e.key}'): '${e.value}'},
      );
      if (state.done.length < parts.pieces.length && state.shown) await translate();
      return;
    }
    final foreign = await isForeign(parts.pieces, target, ref.read(languageDetectorProvider));
    if (!ref.mounted || state.started) return;
    state = MailTranslation(foreign: foreign);
    if (!foreign || !auto) return;
    final config = await ref.read(assistantConfigProvider.future);
    if (ref.mounted && !state.started && config.llm.complete) await translate();
  }

  void show(MailView view) {
    if (view == state.view) return;
    state = state.copyWith(view: view);
    unawaited(_save(state.done, state.view));
  }

  /// 开始译，或从断的地方接着译。[again] 时全部重译。
  Future<void> translate({bool again = false}) async {
    if (state.running && !again) return;
    _cancel?.complete();
    final cancel = _cancel = Completer<void>();
    state = MailTranslation(
      foreign: state.foreign,
      started: true,
      running: true,
      view: again ? MailView.translated : state.view,
      done: again ? const {} : state.done,
    );
    bool current() => ref.mounted && identical(_cancel, cancel);
    Object? failure;
    final done = {...state.done};
    try {
      final config = (await ref.read(assistantConfigProvider.future)).llm;
      final context = await _context();
      if (!current()) return;
      await translateMail(
        // 低档思考：评测里不开会猜错日期，开高了没有更好。
        ref.read(singleModelProvider)(LlmConfig(
          baseUrl: config.baseUrl,
          apiKey: config.apiKey,
          model: config.model,
          provider: config.provider,
          thinking: ThinkingEffort.low,
          use: const ModelUse(ModelUseKind.translate),
        )),
        pieces: _parts.pieces,
        target: _target,
        context: context,
        done: {...done},
        onPiece: (id, text) {
          done[id] = text;
          if (current()) state = state.copyWith(done: {...done});
        },
        cancelled: cancel.future,
      );
    } on Object catch (error) {
      failure = error;
    }
    // 译到一半离开了页面，译好的留着，下次接着译。
    if (!ref.mounted) return _save(done, MailView.translated);
    if (!current()) return;
    _cancel = null;
    state = MailTranslation(
      foreign: state.foreign,
      started: true,
      view: state.view,
      done: state.done,
      error: failure,
    );
    await _save(state.done, state.view);
  }

  Future<void> _save(Map<int, String> done, MailView view) async {
    if (done.isEmpty) return;
    await _store.write(_file, {
      'view': view.name,
      'done': {for (final e in done.entries) '${e.key}': e.value},
    });
  }

  /// 说清楚谁写给谁：代词、称呼、中文名靠它。
  Future<String> _context() async {
    final MailMessage(:summary, :text) = _message;
    final accounts = ref.read(mailAccountsProvider).value ?? const [];
    final account = accounts.where((a) => a.id == summary.account).firstOrNull;
    String? name;
    try {
      name = await ref.read(mailDeskProvider).userName?.call();
    } on Object {
      name = null;
    }
    final own = account != null && summary.from.same(account.address);
    final sender = own && name != null ? name : summary.from.label;
    final to = summary.to.map((p) => name != null && account != null && p.same(account.address) ? name : p.label).take(5).join('、');
    final quoted = _parts.quoted.every((l) => l.piece == null) ? _parts.quoted.expand((l) => l.lines).join('\n') : '';
    return [
      '发件人：$sender',
      '收件人：${to.isEmpty ? name ?? '' : to}',
      if (!own && name != null && !to.contains(name)) '读信的人：$name',
      if (quoted.isNotEmpty) '之前的往来：\n${quoted.length > 1500 ? quoted.substring(0, 1500) : quoted}',
    ].join('\n');
  }
}

/// 助手：模型服务的设置、工具取数的口子、当前这段对话。
///
/// 对话只在内存里：关掉应用就没了，不落盘，也不上传到模型服务以外的任何地方。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../agent/agent_loop.dart';
import '../agent/assistant_data.dart';
import '../agent/chat.dart';
import '../agent/llm_client.dart';
import '../agent/prompt.dart';
import '../agent/results.dart';
import '../agent/tool.dart';
import '../systems/booking/booking.dart';
import '../systems/booking/space_catalog.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/schedule.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import '../systems/undergraduate/transcript.dart';
import 'academic.dart';
import 'booking.dart';
import 'dependencies.dart';
import 'graduate.dart';
import 'hall.dart';
import 'identity.dart';
import 'portal.dart';
import 'reserve.dart';
import 'smartcard.dart';

// ---------------------------------------------------------------------------
// 设置
// ---------------------------------------------------------------------------

/// 服务商的预设：选了就填好接口地址与常用模型。模型只是取不到服务端清单时的兜底，
/// 设置页会去拉清单（见 `modelListProvider`）。
enum LlmProvider {
  // gpt-4.1-mini 已被 OpenAI 标为弃用；GPT-6 Astra、GPT-6.1 Sol 在 Chat Completions 里不能
  // 调工具，不能当默认。
  openai('https://api.openai.com/v1', 'gpt-5.4-mini'),
  // DeepSeek 官方文档给的地址不带 /v1；deepseek-chat、deepseek-reasoner 已不在模型清单里。
  deepseek('https://api.deepseek.com', 'deepseek-flash'),
  qwen('https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-plus'),
  custom('', '');

  const LlmProvider(this.baseUrl, this.model);

  final String baseUrl;
  final String model;
}

/// 存在设置里的几项。API Key 不在这里，在系统的安全存储里。
abstract final class AssistantKeys {
  static const provider = 'assistant.provider';
  static const baseUrl = 'assistant.baseUrl';
  static const model = 'assistant.model';

  /// 安全存储里的键。
  static const apiKey = 'assistant.apiKey';

  static const all = {provider, baseUrl, model};
}

class AssistantConfig {
  const AssistantConfig({required this.provider, required this.llm});

  final LlmProvider provider;
  final LlmConfig llm;
}

/// 放 API Key 的地方。测试里换成内存里的一张表。
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class _SystemSecretStore implements SecretStore {
  const _SystemSecretStore();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String? value) =>
      value == null || value.isEmpty ? _storage.delete(key: key) : _storage.write(key: key, value: value);
}

final secretStoreProvider = Provider<SecretStore>((ref) => const _SystemSecretStore(), name: 'secretStore');

final assistantConfigProvider =
    AsyncNotifierProvider<AssistantConfigNotifier, AssistantConfig>(AssistantConfigNotifier.new, name: 'assistantConfig');

class AssistantConfigNotifier extends AsyncNotifier<AssistantConfig> {
  @override
  Future<AssistantConfig> build() async {
    final prefs = ref.watch(preferencesProvider);
    final saved = prefs.getString(AssistantKeys.provider);
    final provider = saved == null
        ? LlmProvider.deepseek
        : LlmProvider.values.firstWhere((p) => p.name == saved,
            orElse: () => throw StateError('存的模型服务商是「$saved」，不认得'));
    final key = await ref.watch(secretStoreProvider).read(AssistantKeys.apiKey);
    return AssistantConfig(
      provider: provider,
      llm: LlmConfig(
        baseUrl: prefs.getString(AssistantKeys.baseUrl) ?? provider.baseUrl,
        apiKey: key ?? '',
        model: prefs.getString(AssistantKeys.model) ?? provider.model,
      ),
    );
  }

  Future<void> save(AssistantConfig config) async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setString(AssistantKeys.provider, config.provider.name);
    await prefs.setString(AssistantKeys.baseUrl, config.llm.baseUrl.trim());
    await prefs.setString(AssistantKeys.model, config.llm.model.trim());
    await ref.read(secretStoreProvider).write(AssistantKeys.apiKey, config.llm.apiKey.trim());
    state = AsyncData(config);
  }
}

/// 按设置造一个模型客户端。测试里换成假的。
final chatModelFactoryProvider = Provider<ChatModel Function(LlmConfig)>(
  (ref) => LlmClient.new,
  name: 'chatModelFactory',
);

/// 取服务端的模型清单。测试里换成假的。
final modelListProvider = Provider<Future<List<String>> Function(LlmConfig)>(
  (ref) => (config) => LlmClient(config).models(),
  name: 'modelList',
);

// ---------------------------------------------------------------------------
// 取数
// ---------------------------------------------------------------------------

/// 社区空间所在的那个预约大厅，与服务页「社区空间」打开的是同一个。
const communitySpaceHallId = 3;

/// 给出工具取数的口子。参数是界面上「不分校区的那份部署归入的校区名」，空间预约的
/// 场馆清单拿它当键，与空间预约页取同一份。
final assistantDataProvider = Provider<AssistantData Function(String mainCampus)>(
  (ref) => (mainCampus) => ProviderAssistantData(ref.container, mainCampus: mainCampus),
  name: 'assistantData',
);

/// 工具取数转给应用里已有的 provider：与各页面共用缓存与登录态，取过的不再取。
///
/// 每次都挂一个监听再读、读完就撤：autoDispose 的那些没人监听时会在取数途中被回收。
class ProviderAssistantData implements AssistantData {
  ProviderAssistantData(this._container, {required this.mainCampus});

  final ProviderContainer _container;
  final String mainCampus;

  Future<T> _get<T>(ProviderListenable<Future<T>> provider) async {
    final sub = _container.listen(provider, (_, _) {});
    try {
      return await sub.read();
    } finally {
      sub.close();
    }
  }

  @override
  Future<StudyLevel?> studyLevel() async => (await _get(accountProvider.future)).current.level;

  @override
  Future<List<ScheduleDay>> schedule(DateTime from, DateTime to) =>
      _container.read(portalRepositoryProvider).schedule(from: from, to: to);

  @override
  Future<Map<String, ({String course, int tint})>> courseTints() => _get(scheduleCoursesProvider.future);

  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() => _get(examsProvider.future);

  @override
  Future<List<Reservation>> reservations() => _get(myReservationsProvider.future);

  @override
  Future<List<ReserveOrder>> communityOrders() => _get(reserveOrdersProvider.future);

  @override
  Future<List<(Term, List<Grade>)>> graduateGrades() => _get(gradesProvider.future);

  @override
  Future<UndergradTranscript> undergraduateTranscript() => _get(undergradTranscriptProvider.future);

  @override
  Future<NoticePage> notices(NoticeQuery query, {required int rows}) =>
      _container.read(portalRepositoryProvider).notices(rows: rows, query: query);

  @override
  Future<NoticeFilters> noticeFilters() => _get(noticeFiltersProvider.future);

  @override
  Future<NoticeDetail> noticeDetail(int id) => _get(noticeDetailProvider(id).future);

  @override
  Future<CardAccount> cardAccount() => _get(cardAccountProvider.future);

  @override
  Future<List<Trade>> monthTrades() => _get(monthTradesProvider((thisMonth(), TradeKind.all)).future);

  @override
  Future<DormPower> dormPower() => _get(dormPowerProvider.future);

  @override
  Future<SpaceCatalog> spaceCatalog() => _get(spaceCatalogProvider(mainCampus).future);

  @override
  Future<List<RoomType>> roomTypes(Venue venue) => _get(roomTypesProvider(venue).future);

  @override
  Future<List<Room>> rooms(RoomType type, DateTime date) => _get(roomsProvider((type, date)).future);

  @override
  Future<List<ReserveResource>> communityResources() => _get(reserveResourcesProvider(communitySpaceHallId).future);

  @override
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date) async {
    final byDay = await _get(reserveSlotsProvider((resource: resourceId, from: date, to: date)).future);
    return byDay[date] ?? const [];
  }

  @override
  Future<RoomTerm> roomTerm() => _get(roomTermProvider.future);

  @override
  Future<List<BuildingVacancy>> vacancies(DateTime day, int period) => _get(vacanciesProvider((day, period)).future);

  @override
  Future<List<FreeRoom>> freeRooms(DateTime day, int period, BuildingVacancy building) =>
      _get(freeRoomsProvider((day, period, building)).future);

  @override
  Future<List<HallMatter>> hallMatters() => _get(hallMattersProvider.future);

  @override
  Future<List<HallApplication>> hallApplications() => _get(hallApplicationsProvider.future);

  @override
  Future<HallCounts> hallCounts() => _get(hallCountsProvider.future);

  @override
  Future<HallMessagePage> hallMessages() => _get(hallMessagesProvider.future);
}

// ---------------------------------------------------------------------------
// 对话
// ---------------------------------------------------------------------------

/// 一次工具调用在界面上的样子。
class StepView {
  const StepView({required this.id, required this.topic, this.run, this.note});

  final String id;
  final StepTopic topic;

  /// 还在执行时为空。
  final ToolRun? run;

  /// 模型调这一步之前先说的那句话（「我先查一下明天的课」）。它不是回答，收进过程里。
  final String? note;

  StepView finish(ToolRun run) => StepView(id: id, topic: topic, run: run, note: note);
}

sealed class ChatTurn {
  const ChatTurn();
}

class UserTurn extends ChatTurn {
  const UserTurn(this.text);

  final String text;
}

enum ReplyStatus { running, done, stopped, roundLimit, failed }

class ReplyTurn extends ChatTurn {
  const ReplyTurn({
    this.text = '',
    this.steps = const [],
    this.status = ReplyStatus.running,
    this.error,
  });

  /// 回答的正文。流式显示时先放在这里；这一轮要是接着调了工具，这段话就挪进第一
  /// 步的 [StepView.note]，这里清空：只有最后一轮（不再调工具的那一轮）的话才是回答。
  final String text;
  final List<StepView> steps;
  final ReplyStatus status;

  /// [ReplyStatus.failed] 时的错误。
  final Object? error;

  /// 本次回答的结果卡，按各步完成的先后。
  List<AssistantCard> get cards => [
        for (final s in steps)
          if (s.run?.output case final ToolOutput output) ...output.cards,
      ];

  List<AppLink> get links => [
        for (final s in steps)
          if (s.run?.output case final ToolOutput output) ...output.links,
      ];

  ReplyTurn copyWith({String? text, List<StepView>? steps, ReplyStatus? status, Object? error}) => ReplyTurn(
        text: text ?? this.text,
        steps: steps ?? this.steps,
        status: status ?? this.status,
        error: error ?? this.error,
      );
}

class ChatState {
  const ChatState({this.turns = const [], this.history = const []});

  final List<ChatTurn> turns;

  /// 发给模型的历史，不含系统提示（每问一次按当时重写）。
  final List<ChatMessage> history;

  bool get busy => switch (turns.lastOrNull) {
        ReplyTurn(status: ReplyStatus.running) => true,
        _ => false,
      };
}

final assistantChatProvider = NotifierProvider<AssistantChat, ChatState>(AssistantChat.new, name: 'assistantChat');

class AssistantChat extends Notifier<ChatState> {
  /// 短编号在一段对话里一直有效：上一问查到的通知，下一问还能打开。
  RefTable _refs = RefTable();
  Completer<void>? _cancel;
  StreamSubscription<AgentEvent>? _run;

  @override
  ChatState build() {
    ref.onDispose(_abandon);
    return const ChatState();
  }

  /// 问一句。[features] 见 [AppOpenTool.features]，[mainCampus] 见 [assistantDataProvider]。
  void send(String text, {required Map<String, String> features, required String mainCampus}) {
    if (state.busy) return;
    final question = text.trim();
    if (question.isEmpty) return;
    state = ChatState(
      turns: [...state.turns, UserTurn(question), const ReplyTurn()],
      history: [...state.history, ChatMessage.user(question)],
    );
    final cancel = _cancel = Completer<void>();
    _run = _ask(features, mainCampus, cancel.future).listen(
      _apply,
      onError: (Object error) => _reply((r) => r.copyWith(status: ReplyStatus.failed, error: error)),
      cancelOnError: true,
    );
  }

  Stream<AgentEvent> _ask(Map<String, String> features, String mainCampus, Future<void> cancelled) async* {
    final config = (await ref.read(assistantConfigProvider.future)).llm;
    if (!config.complete) throw StateError('助手的模型服务没有设置完整');
    final data = ref.read(assistantDataProvider)(mainCampus);
    StudyLevel? level;
    try {
      level = await data.studyLevel();
    } on Object {
      // 身份只用来在提示里说一句「你是本科生」；取不到就写身份未知，问到成绩时由
      // 成绩工具把真实的错误报出来，不在这里拦下整个问题。
      level = null;
    }
    final now = DateTime.now();
    final loop = AgentLoop(
      model: ref.read(chatModelFactoryProvider)(config),
      tools: ToolBox(assistantTools(features), context: ToolContext(data: data, refs: _refs, now: now)),
    );
    yield* loop.run([ChatMessage.system(systemPrompt(now: now, level: level)), ...state.history], cancelled: cancelled);
  }

  void _apply(AgentEvent event) {
    switch (event) {
      case AgentText(:final text):
        _reply((r) => r.copyWith(text: r.text + text));
      case StepStarted(:final callId, :final topic):
        // 这一轮先说了话再调工具：那段话是开场白，不是回答，挪进这一步。同一轮里后面
        // 几步开始时正文已经清空，不会重复挪。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(
            text: '',
            steps: [...r.steps, StepView(id: callId, topic: topic, note: note.isEmpty ? null : note)],
          );
        });
      case StepFinished(:final callId, :final run):
        _reply((r) => r.copyWith(steps: [for (final s in r.steps) s.id == callId ? s.finish(run) : s]));
      case AgentCommitted(:final messages):
        state = ChatState(turns: state.turns, history: [...state.history, ...messages]);
      case AgentFinished(:final stopped, :final roundLimit):
        _reply((r) => r.copyWith(
            status: stopped
                ? ReplyStatus.stopped
                : roundLimit
                    ? ReplyStatus.roundLimit
                    : ReplyStatus.done));
    }
  }

  void _reply(ReplyTurn Function(ReplyTurn) update) {
    final turns = [...state.turns];
    turns[turns.length - 1] = update(turns.last as ReplyTurn);
    state = ChatState(turns: turns, history: state.history);
  }

  /// 停下这一问。已经显示的留着，循环自己收尾（见 [AgentLoop.run]）。
  void stop() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  void _abandon() {
    stop();
    _run?.cancel();
    _run = null;
  }

  /// 新对话：丢下进行中的那一问，清空记录与短编号。
  void reset() {
    _abandon();
    _refs = RefTable();
    state = const ChatState();
  }
}

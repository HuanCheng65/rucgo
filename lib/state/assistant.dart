/// 助手：模型服务的设置、工具取数的口子、当前这段对话。
///
/// 进行中的这段对话在内存里，关掉应用就没了。开着记忆时，记下的事与每一问一答的
/// 原文存在本机（见 `agent/memory.dart`），供以后查；都不上传到模型服务以外的任何地方。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:convert' show jsonDecode, jsonEncode, utf8;

import 'package:dio/dio.dart' show DioException, ResponseType;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferencesWithCache;

import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import '../miniapp/builder/build_job.dart' show JobsStarter, buildJobsProvider;
import '../l10n/l10n.dart';
import '../agent/actions.dart';
import '../agent/agent_loop.dart';
import '../agent/agent_session.dart';
import '../agent/assistant_data.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/campus/session.dart';
import '../agent/chat.dart';
import '../agent/chat_cards.dart';
import '../agent/chat_store.dart';
import 'reply_archive.dart';
import '../agent/citations.dart';
import '../agent/context_budget.dart';
import '../agent/followups.dart';
import '../agent/hall_filling.dart';
import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/mcp/mcp.dart' show McpServer;
import '../agent/memory.dart';
import '../agent/prompt.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/repair_filling.dart';
import '../agent/results.dart';
import '../agent/sse.dart';
import '../agent/tools/ask_user.dart';
import '../agent/tools/format.dart' show two;
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../agent/tool.dart';
import '../agent/views.dart';
import '../agent/terms.dart';
import '../net/page_render.dart';
import '../ui/assistant/assistant_labels.dart' show stepDone;
import '../ui/assistant/step_trace.dart' show traceHeadline;
import '../systems/booking/booking.dart';
import '../systems/booking/booking_site.dart';
import '../systems/booking/space_catalog.dart';
import '../systems/canteen/canteen.dart' as canteen;
import '../systems/course_catalog.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/graduate/study_plan.dart';
import '../systems/sports/traffic.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/graduate/timetable_source.dart';
import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/activities/activity.dart';
import '../systems/undergraduate/evaluation.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import '../systems/undergraduate/transcript.dart';
import '../systems/visitor/visitor.dart';
import 'academic.dart';
import 'activities.dart';
import 'evaluation.dart';
import 'visitor.dart';
import 'canteen.dart';
import 'chat_history.dart';
import 'mcp.dart';
import 'location.dart';
import 'places.dart';
import 'saved_places.dart';
import '../agent/places/saved_places.dart' show savedPlacesLine;
import 'sports.dart';
import 'booking.dart';
import 'dependencies.dart';
import 'term_calendar.dart';
import 'graduate.dart';
import 'hall.dart';
import 'authorization.dart';
import 'hall_history.dart';
import 'identity.dart';
import 'portal.dart';
import 'repair.dart';
import 'tasks.dart';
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
  static const thinking = 'assistant.thinking';
  static const memory = 'assistant.memory';

  /// 各模型能不能看图，一个键存整张表（见 [ImageInputStore]）。设置存储只认名单里的
  /// 键，所以不能按接口地址与模型拼键。
  static const imageInput = 'assistant.imageInput';

  /// 安全存储里的键。
  static const apiKey = 'assistant.apiKey';

  static const all = {provider, baseUrl, model, thinking, memory, imageInput};
}

class AssistantConfig {
  const AssistantConfig({required this.provider, required this.llm, this.memory = true});

  final LlmProvider provider;
  final LlmConfig llm;

  /// 使用记忆：每一问带上「关于你」索引，给模型记忆与检索对话记录的工具。关掉以后
  /// 这些都没有，已经记下的留着，再打开还在。对话记录存不存另由对话记录设置管。
  final bool memory;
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

final secretStoreProvider = Provider<SecretStore>((ref) => systemSecretStore, name: 'secretStore');

/// 系统的安全存储（安卓 Keystore）。
const SecretStore systemSecretStore = _SystemSecretStore();

/// 读存下的模型设置。后台 isolate（迷你应用调模型）没有 Riverpod，也用它。
Future<AssistantConfig> readAssistantConfig(SharedPreferencesWithCache prefs, SecretStore secrets) async {
  final saved = prefs.getString(AssistantKeys.provider);
  final provider = saved == null
      ? LlmProvider.deepseek
      : LlmProvider.values.firstWhere((p) => p.name == saved,
          orElse: () => throw StateError('存的模型服务商是「$saved」，不认得'));
  final savedThinking = prefs.getString(AssistantKeys.thinking);
  final thinking = savedThinking == null
      ? ThinkingEffort.auto
      : ThinkingEffort.values.firstWhere((e) => e.name == savedThinking,
          orElse: () => throw StateError('存的思考强度是「$savedThinking」，不认得'));
  final key = await secrets.read(AssistantKeys.apiKey);
  return AssistantConfig(
    provider: provider,
    memory: prefs.getBool(AssistantKeys.memory) ?? true,
    llm: LlmConfig(
      baseUrl: prefs.getString(AssistantKeys.baseUrl) ?? provider.baseUrl,
      apiKey: key ?? '',
      model: prefs.getString(AssistantKeys.model) ?? provider.model,
      thinking: thinking,
    ),
  );
}

final assistantConfigProvider =
    AsyncNotifierProvider<AssistantConfigNotifier, AssistantConfig>(AssistantConfigNotifier.new, name: 'assistantConfig');

class AssistantConfigNotifier extends AsyncNotifier<AssistantConfig> {
  @override
  Future<AssistantConfig> build() =>
      readAssistantConfig(ref.watch(preferencesProvider), ref.watch(secretStoreProvider));

  Future<void> save(AssistantConfig config) async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setString(AssistantKeys.provider, config.provider.name);
    await prefs.setString(AssistantKeys.baseUrl, config.llm.baseUrl.trim());
    await prefs.setString(AssistantKeys.model, config.llm.model.trim());
    await prefs.setString(AssistantKeys.thinking, config.llm.thinking.name);
    await prefs.setBool(AssistantKeys.memory, config.memory);
    await ref.read(secretStoreProvider).write(AssistantKeys.apiKey, config.llm.apiKey.trim());
    state = AsyncData(config);
  }
}

/// 记忆存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final assistantMemoryProvider = Provider<MemoryStore>(
  (ref) => throw UnimplementedError('assistantMemoryProvider 要在 AppServices 里给'),
  name: 'assistantMemory',
);

/// 全部记忆，设置页列出来用。记忆的工具改过以后由对话作废它。
final memoryEntriesProvider = FutureProvider.autoDispose<List<MemoryEntry>>(
  (ref) => ref.watch(assistantMemoryProvider).all(),
  name: 'memoryEntries',
);

/// 按设置造一个模型客户端。测试里换成假的。
final chatModelFactoryProvider = Provider<ChatModel Function(LlmConfig)>(
  (ref) => LlmClient.new,
  name: 'chatModelFactory',
);

/// 按设置造一个核对模型的客户端（见 `intent_check.dart`）。测试里换成假的。
final checkModelFactoryProvider = Provider<CheckModel Function(LlmConfig)>(
  (ref) => LlmClient.new,
  name: 'checkModelFactory',
);

/// 取设置里那个模型的上下文窗口（模型清单里没写为空）。测试里换成假的。
final contextWindowProvider = Provider<Future<int?> Function(LlmConfig)>(
  (ref) => (config) => LlmClient(config).contextWindow(),
  name: 'contextWindow',
);

/// 一个模型能不能看图（图片输入）。
enum ImageInput { unknown, supported, unsupported }

/// 各模型能不能看图，按接口地址与模型记在设置里：设置页「测试连接」时检测、可以手动改；
/// 对话里带图的请求被拒时记为不能（见 `AgentLoop`）。
class ImageInputStore {
  const ImageInputStore(this._prefs);

  final SharedPreferencesWithCache _prefs;

  /// 表里的键：接口地址与模型。
  static String _entry(LlmConfig config) => '${config.baseUrl.trim()}|${config.model.trim()}';

  /// 存的整张表。读不懂的当没存过：这只是个检测结果，丢了下次测试连接或被拒时会重记。
  Map<String, String> _table() {
    final raw = _prefs.getString(AssistantKeys.imageInput);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final MapEntry(:key, :value) in decoded.entries)
          if (key is String && value is String) key: value,
      };
    } on FormatException {
      return {};
    }
  }

  ImageInput of(LlmConfig config) {
    final saved = _table()[_entry(config)];
    return ImageInput.values.firstWhere((v) => v.name == saved && v != ImageInput.unknown,
        orElse: () => ImageInput.unknown);
  }

  Future<void> set(LlmConfig config, ImageInput value) {
    final table = _table();
    if (value == ImageInput.unknown) {
      table.remove(_entry(config));
    } else {
      table[_entry(config)] = value.name;
    }
    return table.isEmpty
        ? _prefs.remove(AssistantKeys.imageInput)
        : _prefs.setString(AssistantKeys.imageInput, jsonEncode(table));
  }

  /// 交给对话循环与工具的那一份。
  ImageSupport support(LlmConfig config) => _StoredImageSupport(this, config);
}

class _StoredImageSupport implements ImageSupport {
  _StoredImageSupport(this._store, this._config);

  final ImageInputStore _store;
  final LlmConfig _config;

  @override
  bool get sends => _store.of(_config) != ImageInput.unsupported;

  @override
  void rejected() => unawaited(_store.set(_config, ImageInput.unsupported));
}

final imageInputStoreProvider = Provider<ImageInputStore>(
  (ref) => ImageInputStore(ref.watch(preferencesProvider)),
  name: 'imageInputStore',
);

/// 取服务端的模型清单。测试里换成假的。
final modelListProvider = Provider<Future<List<String>> Function(LlmConfig)>(
  (ref) => (config) => LlmClient(config).models(),
  name: 'modelList',
);

// ---------------------------------------------------------------------------
// 取数
// ---------------------------------------------------------------------------

/// 成长空间所在的那个预约大厅，与服务页「成长空间」打开的是同一个。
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
  Future<String?> organization() async => (await _get(accountProvider.future)).current.orgName;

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
  Future<({List<Term> terms, Term? current})> timetableTerms(DateTime today) async {
    switch (await studyLevel()) {
      case StudyLevel.undergraduate:
        final repo = _container.read(undergraduateRepositoryProvider);
        final terms = await repo.terms();
        final code = repo.currentTermCode;
        return (terms: terms, current: code == null ? null : terms.firstWhere((t) => t.code == code));
      case StudyLevel.graduate:
        final repo = _container.read(graduateRepositoryProvider);
        final terms = await repo.terms();
        final current = await graduateCurrentTerm(terms, today, (t) async => (await repo.timetable(t)).timetable.firstMonday);
        return (terms: terms, current: current);
      case final level:
        throw StateError('当前身份（${level?.name ?? '未知'}）没有课表');
    }
  }

  @override
  Future<List<String>> termCourses(Term term) async {
    final TimetableSource source = switch (await studyLevel()) {
      StudyLevel.undergraduate => _container.read(undergraduateRepositoryProvider),
      StudyLevel.graduate => _container.read(graduateRepositoryProvider),
      final level => throw StateError('当前身份（${level?.name ?? '未知'}）没有课表'),
    };
    final timetable = (await source.timetable(term)).timetable;
    return {for (final c in timetable.courses) c.courseName.trim()}.toList();
  }

  @override
  Future<CurrentTerm?> cachedCurrentTerm(DateTime today) async {
    final Term? current;
    final TimetableSource source;
    final String? Function(Term) code;
    switch (await studyLevel()) {
      case StudyLevel.undergraduate:
        final repo = _container.read(undergraduateRepositoryProvider);
        final terms = (await repo.cachedTerms())?.value;
        final now = repo.currentTermCode;
        current = terms == null || now == null ? null : terms.where((t) => t.code == now).firstOrNull;
        source = repo;
        code = undergradTermCode;
      case StudyLevel.graduate:
        final repo = _container.read(graduateRepositoryProvider);
        final terms = (await repo.cachedTerms())?.value ?? const <Term>[];
        current = await graduateCurrentTerm(
            terms, today, (t) async => (await repo.cachedTimetable(t))?.value.timetable.firstMonday);
        source = repo;
        code = graduateTermCode;
      case _:
        return null;
    }
    if (current == null) return null;
    final timetable = (await source.cachedTimetable(current))?.value.timetable;
    return CurrentTerm(term: current, code: code(current), week: timetable?.weekOf(today));
  }

  @override
  Future<DateTime?> semesterEnd(DateTime today) async {
    final calendar = await _get(termCalendarProvider.future);
    final day = DateTime(today.year, today.month, today.day);
    if (!day.isBefore(calendar.breakStart)) return null;
    final last = calendar.breakStart.subtract(const Duration(days: 1));
    return DateTime(last.year, last.month, last.day, 23, 59);
  }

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
  Future<CampusResponse> campusFetch(Uri url) async {
    final (landed, response) =
        await _container.read(sessionManagerProvider).http.trace(url, responseType: ResponseType.bytes);
    return CampusResponse(
      url: landed,
      status: response.statusCode!,
      contentType: response.headers.value('content-type') ?? '',
      bytes: response.data as List<int>,
    );
  }

  @override
  Future<CampusResponse> campusRender(Uri url) async {
    final page = await renderPage(url);
    return CampusResponse(
      url: page.url,
      status: 200,
      contentType: 'text/html; charset=utf-8',
      bytes: utf8.encode(page.html),
    );
  }

  @override
  Future<CardAccount> cardAccount() => _get(cardAccountProvider.future);

  @override
  Future<List<Trade>> monthTrades() => _get(monthTradesProvider((thisMonth(), TradeKind.all)).future);

  @override
  Future<List<Trade>> tradesIn(DateTime month) => _get(monthTradesProvider((month, TradeKind.all)).future);

  @override
  Future<MonthlyBill> monthlyBill(DateTime month) =>
      _get(monthlyBillProvider('${month.year}-${two(month.month)}').future);

  @override
  Future<DormPower> dormPower() => _get(dormPowerProvider.future);

  @override
  Future<CreditProgress> creditProgress() => _get(creditProgressProvider.future);

  @override
  Future<({List<Term> terms, Term initial})> courseTerms() => _get(courseTermsProvider.future);

  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) async =>
      (await _get(courseCatalogProvider.future)).searchCourses(term, keyword, page: page);

  @override
  Future<bool> courseKeywordMatchesTeacher() async => (await _get(courseCatalogProvider.future)).keywordMatchesTeacher;

  @override
  Future<FinanceRecord> finance() => _container.read(financeRepositoryProvider).fetch();

  @override
  Future<FinanceRecord?> cachedFinance() => _container.read(financeRepositoryProvider).cached();

  @override
  Future<canteen.CanteenBoard> canteens(canteen.Campus campus) => _get(canteenCampusProvider(campus).future);

  @override
  Future<List<SiteTraffic>> venueTraffic() => _get(venueTrafficProvider.future);

  @override
  Future<SpaceCatalog> spaceCatalog() => _get(spaceCatalogProvider(mainCampus).future);

  @override
  Future<List<RoomType>> roomTypes(Venue venue) => _get(roomTypesProvider(venue).future);

  @override
  Future<List<Room>> rooms(RoomType type, DateTime date) => _get(roomsProvider((type, date)).future);

  @override
  Future<List<DateTime>> openDates(RoomType type) => _get(openDatesProvider(type).future);

  @override
  Future<List<ReserveResource>> communityResources() => _get(reserveResourcesProvider(communitySpaceHallId).future);

  @override
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date) async {
    final byDay = await _get(reserveSlotsProvider((resource: resourceId, from: date, to: date)).future);
    return byDay[date] ?? const [];
  }

  @override
  Future<Map<DateTime, List<ReserveSlot>>> communitySlotsRange(int resourceId, DateTime from, DateTime to) =>
      _get(reserveSlotsProvider((resource: resourceId, from: from, to: to)).future);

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

  // 写操作：直接用仓库，做完把各页面缓存着的那份作废，回到那些页面看到的是新的。

  @override
  Future<List<UseType>> useTypes(BookingSite site) => _container.read(bookingRepositoryProvider).useTypes(site);

  @override
  Future<List<ExtraField>> extraFields(Room room) => _container.read(bookingRepositoryProvider).extraFields(room);

  @override
  Future<({List<UseType> useTypes, List<ExtraField> extraFields})> roomForm(Room room) async {
    final repo = _container.read(bookingRepositoryProvider);
    final extra = await repo.extraFields(room);
    return (useTypes: await repo.useTypes(room.site), extraFields: extra);
  }

  @override
  Future<BookingUser> bookingUser(BookingSite site, String number) async {
    final repo = _container.read(bookingRepositoryProvider);
    final found = [for (final u in await repo.searchUsers(site, number)) if (u.username == number) u];
    if (found.isEmpty) throw ArgumentError('没有学号或工号为 $number 的人');
    if (found.length > 1) throw ArgumentError('学号或工号 $number 对应不止一人');
    return repo.verifyUser(site, found.single);
  }

  @override
  Future<void> bookRoom({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    required List<BookingUser> participants,
    required Map<String, String> extras,
  }) async {
    try {
      await _container.read(bookingRepositoryProvider).book(
            room: room,
            date: date,
            from: from,
            to: to,
            useTypeId: useTypeId,
            participants: participants,
            extras: extras,
          );
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<void> cancelReservation(Reservation reservation) async {
    try {
      await _container.read(bookingRepositoryProvider).cancel(reservation);
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<ReserveResourceDetail> communityDetail(int resourceId) => _get(reserveResourceProvider(resourceId).future);

  @override
  Future<ReserveBooked> bookCommunity(int resourceId, List<ReserveSlot> slots) async {
    try {
      return await _container.read(reserveRepositoryProvider).book(resourceId, slots);
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<void> cancelCommunity(ReserveOrder order) async {
    try {
      await _container.read(reserveRepositoryProvider).cancel(order);
    } finally {
      _bookingsChanged();
    }
  }

  /// 下单、取消之后（不论成败：失败也可能已经改了服务端）作废预约记录与可约情况。
  void _bookingsChanged() {
    _container
      ..invalidate(myReservationsProvider)
      ..invalidate(roomsProvider)
      ..invalidate(reserveOrdersProvider)
      ..invalidate(reserveSlotsProvider);
  }

  @override
  Future<HallLaunch> hallLaunch(HallFormMatter matter, {bool back = false, int? reserveId}) =>
      _container.read(hallRepositoryProvider).launch(matter, back: back, reserveId: reserveId);

  @override
  Future<HallDraft> hallDraft(HallLaunch launch) async {
    final sources = await _get(hallEngineSourcesProvider.future);
    final forms = [for (final f in launch.forms) f.form as HallForm];
    return HallDraft.start(
      await _container.read(hallEngineStarterProvider)(sources),
      forms,
      {for (final f in launch.forms) (f.form as HallForm).id: f.prefill},
      appId: launch.appId,
      // 与填写页一样：从预约进来的，数据源要凭预约号取回约下的资源与时段。
      env: {if (launch.reserveId case final int id) 'reserve_id': '$id'},
    );
  }

  @override
  Future<Map<String, Object?>> hallDataSource(DataSourceRequest request, HallLaunch launch) =>
      _container.read(hallRepositoryProvider).dataSource(request, launch);

  @override
  Future<List<Map<String, dynamic>>> hallSearchPeople(HallLaunch launch, HallForm form, String key, String keyword) =>
      _container.read(hallRepositoryProvider).searchPeople(launch, form, key, keyword);

  @override
  Future<List<RegionNode>> hallRegions() => _get(hallRegionsProvider.future);

  @override
  Future<List<Map<String, dynamic>>> hallCountries() => _get(hallCountriesProvider.future);

  @override
  Future<Map<String, Object>> hallUploadAttachment(String path, String name) =>
      _container.read(hallRepositoryProvider).uploadAttachment(path, name);

  @override
  Future<HallSubmitOutcome> hallSubmit(HallLaunch launch, Map<int, Map<String, Object?>> formData,
      {bool back = false}) async {
    try {
      return await _container.read(hallRepositoryProvider).submit(launch, formData, back: back);
    } finally {
      _container
        ..invalidate(hallApplicationsProvider)
        ..invalidate(hallCountsProvider);
    }
  }

  @override
  Future<List<ActivitySummary>> upcomingActivities() => _get(upcomingActivitiesProvider.future);

  @override
  Future<ActivityDetail> activityDetail(int id) => _get(activityDetailProvider(id).future);

  @override
  Future<RegistrationState> activityRegistration(int id) =>
      _container.read(activitiesRepositoryProvider).registration(id);

  @override
  Future<String?> activityContactPhone() => _container.read(activitiesRepositoryProvider).contactPhone();

  @override
  Future<String> registerActivity(int id) async {
    try {
      return await _container.read(activitiesRepositoryProvider).register(id);
    } finally {
      _container
        ..invalidate(activityRegistrationProvider(id))
        ..invalidate(joinedActivitiesProvider);
    }
  }

  @override
  Future<String> cancelActivityRegistration(int registrationId) async {
    try {
      return await _container.read(activitiesRepositoryProvider).cancel(registrationId);
    } finally {
      _container
        ..invalidate(activityRegistrationProvider)
        ..invalidate(joinedActivitiesProvider);
    }
  }

  @override
  Future<List<JoinedActivity>> joinedActivities() => _get(joinedActivitiesProvider.future);

  @override
  Future<ScoreBreakdown> activityScores() => _get(scoreBreakdownProvider.future);

  @override
  Future<Map<ActivityKind, String>> activityTypeNames() => _get(activityTypeNamesProvider.future);

  @override
  Future<List<VisitorCampus>> visitorCampuses() => _get(visitorCampusesProvider.future);

  @override
  Future<CampusRules> visitorRules(VisitorCampus campus) => _get(campusRulesProvider(campus).future);

  @override
  Future<List<String>> visitorPurposes() => _get(visitorPurposesProvider.future);

  @override
  Future<List<VisitorApprover>> visitorApprovers() => _get(visitorApproversProvider.future);

  @override
  Future<List<PastVisitor>> pastVisitors() => _get(pastVisitorsProvider.future);

  @override
  Future<List<VisitorBooking>> visitorBookings() => _container.read(visitorRepositoryProvider).bookings();

  @override
  Future<void> submitVisitor(VisitorRequest request) async {
    try {
      await _container.read(visitorRepositoryProvider).submit(request);
    } finally {
      _container
        ..invalidate(visitorBookingsProvider)
        ..invalidate(pastVisitorsProvider);
    }
  }

  @override
  Future<void> cancelVisitor(VisitorBooking booking) async {
    try {
      await _container.read(visitorRepositoryProvider).cancel(booking);
    } finally {
      _container.invalidate(visitorBookingsProvider);
    }
  }

  @override
  Future<CardHolder> cardHolder() => _container.read(smartcardRepositoryProvider).cardHolder();

  @override
  Future<void> reportCardLoss(CardHolder holder) async {
    try {
      await _container.read(smartcardRepositoryProvider).reportLoss(holder);
    } finally {
      _container.invalidate(cardHolderProvider);
    }
  }

  @override
  Future<void> cancelCardLoss(CardHolder holder) async {
    try {
      await _container.read(smartcardRepositoryProvider).cancelLoss(holder);
    } finally {
      _container.invalidate(cardHolderProvider);
    }
  }

  @override
  Future<List<EvaluationBatch>> evaluationBatches() => _get(evaluationBatchesProvider.future);

  @override
  Future<EvaluationRound> evaluationRound(EvaluationBatch batch) async {
    final repo = _container.read(undergraduateRepositoryProvider);
    if (await repo.evaluationForbidden(batch)) return EvaluationRound(batch: batch, forbidden: true, courses: const []);
    return EvaluationRound(batch: batch, forbidden: false, courses: await repo.evaluationCourses(batch));
  }

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) =>
      _container.read(undergraduateRepositoryProvider).evaluationForm(batch, course);

  @override
  Future<void> saveEvaluation(
      EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers) async {
    try {
      await _container.read(undergraduateRepositoryProvider).saveEvaluation(batch, course, form, answers);
    } finally {
      _container.invalidate(evaluationRoundProvider(batch));
    }
  }

  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) =>
      _container.read(undergraduateRepositoryProvider).evaluationWindowOpen(batch);

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async {
    try {
      await _container.read(undergraduateRepositoryProvider).submitEvaluations(batch, courses);
    } finally {
      _container.invalidate(evaluationRoundProvider(batch));
    }
  }

  @override
  Future<RepairForm> repairForm(RepairKind kind) => _get(repairFormProvider(kind).future);

  @override
  Future<RepairIdentity> repairIdentity() => _container.read(repairRepositoryProvider).identity();

  @override
  Future<RepairRoute> repairRoute(RepairKind kind) => _container.read(repairRepositoryProvider).route(kind);

  @override
  Future<List<RepairTicket>> repairTickets() => _container.read(repairRepositoryProvider).tickets();

  @override
  Future<void> submitRepair(RepairKind kind, Map<String, Object> body) async {
    try {
      await _container.read(repairRepositoryProvider).submit(kind, body);
    } finally {
      _container.invalidate(repairTicketsProvider);
    }
  }

  @override
  Future<void> hallRevoke(int instId) async {
    try {
      await _container.read(hallRepositoryProvider).revoke(instId);
    } finally {
      _container
        ..invalidate(hallApplicationsProvider)
        ..invalidate(hallCountsProvider);
    }
  }
}

// ---------------------------------------------------------------------------
// 对话
// ---------------------------------------------------------------------------

/// 一次回答的过程里的一条，按发生的先后排：思考、模型调工具前说的话、工具步骤。
sealed class TraceItem {
  const TraceItem();
}

/// 模型的一段思考（推理过程）。
class ThoughtItem extends TraceItem {
  const ThoughtItem({required this.text, required this.started, this.elapsed});

  final String text;
  final DateTime started;

  /// 想了多久。还在想时为空。
  final Duration? elapsed;

  bool get open => elapsed == null;

  Map<String, Object?> toJson() =>
      {'t': 'thought', 'text': text, 'started': started.toIso8601String(), 'elapsed': ?elapsed?.inMilliseconds};

  factory ThoughtItem.fromJson(Map<String, dynamic> j) => ThoughtItem(
        text: j['text'] as String,
        started: DateTime.parse(j['started'] as String),
        elapsed: switch (j['elapsed']) {
          final int ms => Duration(milliseconds: ms),
          _ => null,
        },
      );
}

/// 模型调工具之前先说的那句话（「我先查一下明天的课」）。它不是回答，收进过程里，
/// 在时间线上与思考分开画。
class NoteItem extends TraceItem {
  const NoteItem(this.text);

  final String text;

  Map<String, Object?> toJson() => {'t': 'note', 'text': text};

  factory NoteItem.fromJson(Map<String, dynamic> j) => NoteItem(j['text'] as String);
}

/// 一次工具调用在界面上的样子。
class StepView extends TraceItem {
  const StepView({
    required this.call,
    required this.topic,
    required this.retryable,
    this.run,
    this.retrying = false,
  });

  final ToolCall call;
  final StepTopic topic;

  /// 没取到时能不能在界面上重试，见 [AgentTool.writes]。
  final bool retryable;

  /// 还在执行时为空。
  final ToolRun? run;

  /// 用户按了重试，正在重新取。
  final bool retrying;

  String get id => call.id;

  /// 学校系统那边没取到（整个调用出错，或者做成了但缺了几类）：过程行上算「没查
  /// 到」，结果里给重试。参数不对、这件事办不了这类是模型自己的事，它会改了再调，不
  /// 算没查到，也不给重试（重试只会把同样的参数再发一遍）。
  bool get failed => failures > 0;

  /// 没查到的有几项：整个调用出错算一项，缺了几类就算几项。
  int get failures => switch (run) {
        null => 0,
        ToolRun(:final output?) => output.missing.length,
        ToolRun(:final error) => error == null ? 0 : 1,
      };

  StepView finish(ToolRun run) => StepView(call: call, topic: topic, retryable: retryable, run: run);

  StepView get retried => StepView(call: call, topic: topic, retryable: retryable, run: run, retrying: true);
}

/// 用户在卡片上按下以后做成的一步（撤销预约、取消预约、提交申请），接在这一问的过程
/// 后面。
class ActionItem extends TraceItem {
  const ActionItem(this.kind);

  final CardActionKind kind;

  Map<String, Object?> toJson() => {'t': 'action', 'kind': kind.name};

  factory ActionItem.fromJson(Map<String, dynamic> j) => ActionItem(CardActionKind.values.byName(j['kind'] as String));
}

/// 模型问用户的一个问题与几个选项（`ask_user`）。
class AskView {
  const AskView({required this.callId, required this.question, required this.options, this.answered = false});

  final String callId;
  final String question;
  final List<String> options;

  /// 用户已经答了（点了选项或者自己写了一句）。
  final bool answered;

  AskView get done => AskView(callId: callId, question: question, options: options, answered: true);
}

sealed class ChatTurn {
  const ChatTurn();
}

class UserTurn extends ChatTurn {
  const UserTurn(this.text);

  final String text;
}

enum ReplyStatus { running, done, stopped, failed }

class ReplyTurn extends ChatTurn {
  const ReplyTurn({
    this.text = '',
    this.trace = const [],
    this.status = ReplyStatus.running,
    this.error,
    this.suggestions = const [],
    this.ask,
    this.limit,
    this.started,
    this.elapsed,
    this.restored,
    this.groups,
  });

  /// 从对话记录重开的一问：卡片的快照，与 [toolCards] 一一对应（重建出来的卡一张对一条）。
  /// 按下一张卡时，别的卡照这里的重记。当场问的为空。
  final List<CardSnapshot>? restored;

  /// 同上，[restored] 当初按放出它们的卡怎么分组（[ChatTurnEntry.groups]），重记时照抄。
  final List<int>? groups;

  /// 回答的正文。流式显示时先放在这里；这一轮要是接着调了工具，这段话就挪进过程
  /// （[NoteItem]），这里清空：只有最后一轮（不再调工具的那一轮）的话才是回答。
  /// 例外见 [AssistantChat] 答完时的处理：模型先写完回答、再调了一个工具，最后一轮
  /// 又没写什么，那段话挪回来当回答。
  final String text;

  /// 过程，按发生的先后。
  final List<TraceItem> trace;
  final ReplyStatus status;

  /// [ReplyStatus.failed] 时的错误。
  final Object? error;

  /// 模型在回答末尾给的接着问建议，见 `followups.dart`。答完才有。
  final List<String> suggestions;

  /// 这一问停在一个问题上，等用户回答。
  final AskView? ask;

  /// 这一问碰到了防失控的兜底，回答是凭已经查到的内容整理的（见 [AgentLoop]）。
  final AgentLimit? limit;

  /// 用户发问的时刻。
  final DateTime? started;

  /// 从发问到这一问结束（答完、停下或出错）用了多久。进行中为空。
  final Duration? elapsed;

  List<StepView> get steps => trace.whereType<StepView>().toList();

  /// 这一问里各段思考加起来的时长，只算想完了的。
  Duration get thoughtTime =>
      trace.whereType<ThoughtItem>().fold(Duration.zero, (sum, t) => sum + (t.elapsed ?? Duration.zero));

  bool get hasThoughts => trace.any((i) => i is ThoughtItem);

  /// 正在想的那一段：过程的最后一条是还没结束的思考。
  ThoughtItem? get thinkingNow => switch (trace.lastOrNull) {
        final ThoughtItem t when t.open => t,
        _ => null,
      };

  /// 本次回答的结果卡，按各步完成的先后。同一份申请这一问里填了几次，只留最后
  /// 一张：前面那几张已经过时，留着只会多出「已在下方更新」的空行。
  List<AssistantCard> get cards => [for (final (card, _) in toolCards) card];

  /// 同上，连同放出每张卡的工具名（记进对话记录要用，见 [chatSnapshots]）。
  List<(AssistantCard, String)> get toolCards {
    final all = [
      for (final s in steps)
        if (s.run?.output case final ToolOutput output)
          for (final card in output.cards) (card, s.call.name),
    ];
    return [
      for (final (i, (card, tool)) in all.indexed)
        if (card is! HallFillCard ||
            !all.skip(i + 1).any((later) => switch (later.$1) {
                  HallFillCard(:final filling) => identical(filling, card.filling),
                  _ => false,
                }))
          (card, tool),
    ];
  }

  /// 本次回答里给了编号的数据，后来的覆盖先前的（同一编号再查一次是新的那份），见
  /// [mergeItems]。
  Map<String, ViewItem> get items => [
        for (final s in steps)
          if (s.run?.output case final ToolOutput output) output.items,
      ].fold(const {}, mergeItems);

  ReplyTurn copyWith({
    String? text,
    List<TraceItem>? trace,
    ReplyStatus? status,
    Object? error,
    List<String>? suggestions,
    AskView? ask,
    AgentLimit? limit,
    Duration? elapsed,
  }) =>
      ReplyTurn(
        text: text ?? this.text,
        trace: trace ?? this.trace,
        status: status ?? this.status,
        error: error ?? this.error,
        suggestions: suggestions ?? this.suggestions,
        ask: ask ?? this.ask,
        limit: limit ?? this.limit,
        started: started,
        elapsed: elapsed ?? this.elapsed,
        restored: restored,
        groups: groups,
      );

  ReplyTurn withRestored(List<CardSnapshot> snapshots) => ReplyTurn(
        text: text,
        trace: trace,
        status: status,
        error: error,
        suggestions: suggestions,
        ask: ask,
        limit: limit,
        started: started,
        elapsed: elapsed,
        restored: snapshots,
        groups: groups,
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

/// 取当前时刻，算思考了几秒用。测试里换成假的：testWidgets 的假时钟管不到 DateTime.now。
final assistantClockProvider = Provider<DateTime Function()>((ref) => DateTime.now, name: 'assistantClock');

/// 站点目录，打包在应用里。以后由更新渠道下发新版时换这里的来源。
final siteDirectoryProvider = FutureProvider<SiteDirectory>(
  (ref) async => SiteDirectory.parse(await rootBundle.loadString('assets/agent/site_directory.json')),
  name: 'siteDirectory',
);

final assistantChatProvider = NotifierProvider<AssistantChat, ChatState>(AssistantChat.new, name: 'assistantChat');

/// 一个自动任务的那段对话：后台办了什么、待确认的卡、用户接着问的，都在这里。
final taskChatProvider =
    NotifierProvider.family<AssistantChat, ChatState, String>(AssistantChat.forTask, name: 'taskChat');

/// 任务对话开头的那张任务卡。
class TaskHeadTurn extends ChatTurn {
  const TaskHeadTurn(this.card);

  final TaskCard card;
}

/// 后台唤醒的一次：时刻与「自动任务」、过程行、一段话、几张卡。
class TaskRunTurn extends ChatTurn {
  const TaskRunTurn(this.entry, this.cards);

  final TaskRunEntry entry;
  final List<AssistantCard> cards;
}

/// 各模型的上下文窗口，按地址与模型名记，一个应用进程里只取一次。
final modelWindowsProvider = Provider<ModelWindows>((ref) => ModelWindows(ref), name: 'modelWindows');

class ModelWindows {
  ModelWindows(this._ref);

  final Ref _ref;
  final _known = <String, int>{};

  /// 这个模型的上下文窗口：预设表（[presetWindows]）里有就用它，其次是模型清单里写
  /// 的，都没有按 [defaultContextWindow]。
  Future<int> of(LlmConfig config) => modelWindow(_ref, config, _known);
}

Future<int> modelWindow(Ref ref, LlmConfig config, Map<String, int> cache) async {
  if (presetWindow(config.model) case final int known) return known;
  final key = '${config.baseUrl.trim()}|${config.model.trim()}';
  if (cache[key] case final int known) return known;
  int? listed;
  try {
    listed = await ref.read(contextWindowProvider)(config);
  } on LlmError {
    // 模型清单只用来查窗口有多大。有的服务（「自定义」里填的兼容端）没有
    // /models，或者拿这个 Key 取不到清单：照样能对话，按默认窗口算。只有这一处
    // 这样兜，对话本身的错误照常报。
    listed = null;
  } on DioException {
    listed = null;
  } on FormatException {
    listed = null;
  }
  return cache[key] = listed ?? defaultContextWindow;
}

class AssistantChat extends Notifier<ChatState> {
  AssistantChat() : task = null;

  AssistantChat.forTask(String this.task);

  /// 任务对话的任务编号；主对话为空。
  final String? task;

  bool _loaded = false;

  /// 任务对话：从记录重建界面与发给模型的历史。打开任务对话时调一次。
  Future<void> loadTask(L10n l10n) async {
    final id = task;
    if (id == null || _loaded) return;
    _loaded = true;
    final store = ref.read(taskStoreProvider);
    final found = await store.get(id) ?? (throw StateError('没有编号为 $id 的自动任务'));
    // 旧格式任务的记录读不懂（也不再接着用）：只显示任务卡。
    final log = found.state == TaskState.invalid ? const <TaskLogEntry>[] : await store.log(id);
    _taskLog = (task: found, log: log);
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(_mainCampus),
      refs: _refs,
      now: ref.read(assistantClockProvider)(),
      tasks: store,
      fillings: _fillings,
      auth: ProviderAuthStore(ref),
      history: ref.read(hallHistoryProvider),
      taskId: id,
      places: ref.read(placeSourceProvider),
    );
    final head = TaskCard(TaskHandle(task: found, store: store));
    final outcomes = {for (final e in log) if (e is TaskCardEntry) (e.of, e.index): e.outcome};
    final turns = <ChatTurn>[TaskHeadTurn(head)];
    for (final e in log) {
      switch (e) {
        case TaskRunEntry(:final cards):
          final rebuilt = [
            for (final (i, record) in cards.indexed)
              await rebuildCard(record,
                  task: found, of: e.at, index: i, store: store, context: context, outcome: outcomes[(e.at, i)], l10n: l10n),
          ];
          turns.add(TaskRunTurn(e, rebuilt));
          for (final card in rebuilt) {
            // 重新打开的申请表：告诉助手它的编号，用户在这段对话里让补填时接着填这一份。
            if (card case HallFillCard(:final filling)) {
              final matter = _refs.idOf('m', 'false:${filling.matter.id}');
              _unreported.add('任务对话里放着「${filling.matter.name}」的申请卡（事项 $matter，已带着占下的那一单打开）。'
                  '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
            }
          }
        case TaskAskEntry(:final question, :final answer):
          turns.addAll([UserTurn(question), ReplyTurn(text: answer, status: ReplyStatus.done)]);
        case TaskCardEntry() || TaskMessagesEntry() || TaskCompactedEntry() || TaskDoneEntry():
          break;
        case ChatTurnEntry() || ChatCardsEntry() || ChatTitleEntry():
          throw StateError('任务记录里不该有主对话的条目');
      }
    }
    _unreported.addAll(unreportedCardNotes(log));
    _hookCards([head, for (final t in turns) if (t is TaskRunTurn) ...t.cards]);
    state = ChatState(turns: turns, history: taskHistory(log));
  }

  /// 重新打开对话记录里的一段，接着问。各问照记录还原成 [ReplyTurn]（见 `reply_archive.dart`），卡片停在最后
  /// 的样子；发给模型的历史、核对记录、用户原话由记录重建。旧编号指的东西没有存下来：
  /// 新编号跳过它们，并告诉模型旧编号已失效。
  Future<void> openChat(String id, {required L10n l10n, required String mainCampus}) async {
    if (task != null) throw StateError('任务对话不从对话记录打开');
    reset();
    final opening = _opening;
    _l10n = l10n;
    _mainCampus = mainCampus;
    final log = await ref.read(chatStoreProvider).log(id);
    final entries = [for (final e in log) if (e is ChatTurnEntry) e];
    if (entries.isEmpty) throw StateError('对话记录里没有编号为 $id 的对话');
    final history = chatHistory(log);
    // 重建要等网络（申请表重开），这期间用户可能已经问了一句、点了新对话或别的记录：
    // 编号与申请表先建在这里，确定还是这一段再换上。
    final refs = RefTable();
    final fillings = HallFillings();
    for (final m in history) {
      refs.skipPast(m.content);
      for (final c in m.toolCalls) {
        refs.skipPast(c.arguments);
      }
    }
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(mainCampus),
      refs: refs,
      now: ref.read(assistantClockProvider)(),
      fillings: fillings,
      auth: ProviderAuthStore(ref),
      history: ref.read(hallHistoryProvider),
      places: ref.read(placeSourceProvider),
    );
    final notes = ['这段对话是用户从对话记录里重新打开的。之前各问里的编号已失效，要用时重新查。'];
    final cards = latestCardState(log);
    final store = ref.read(chatStoreProvider);
    // 回答里放过的图另存着：先读出来，读不到的那张不画。
    final images = <String, Uint8List>{
      for (final e in entries)
        if (e.reply case final Map<String, dynamic> reply)
          for (final name in archivedImages(reply))
            if (await store.file(id, name) case final Uint8List bytes) name: bytes,
    };
    // 最后一问停在 Remi 的提问上、用户还没答：按历史认（见 [_pendingAsk]），重开后还能答。
    final last = history.lastOrNull;
    final pending = last != null && last.role == ChatRole.assistant
        ? last.toolCalls.where((c) => c.name == AskUserTool.toolName).firstOrNull?.id
        : null;
    // 那个问题在最后一条带着提问的记录上（之后答它的一问出错了，也还在那里）。
    final askedAt = entries.lastIndexWhere((e) => e.ask != null);
    final turns = <ChatTurn>[];
    for (final (i, e) in entries.indexed) {
      final (cards: snapshots, :groups, :acted) = cards[e.at]!;
      final rebuilt = [for (final s in snapshots) await rebuildChatCard(s, context: context, l10n: l10n)];
      for (final card in rebuilt) {
        if (card case HallFillCard(:final filling)) {
          final matter = refs.idOf('m', 'false:${filling.matter.id}');
          notes.add('「${filling.matter.name}」的申请卡已带着占下的那一单重新打开（事项 $matter）。'
              '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
        }
      }
      final ask = switch (e.ask) {
        (:final question, :final options) when pending != null && i == askedAt =>
          AskView(callId: pending, question: question, options: options),
        _ => null,
      };
      // 记着当时完整样子的：照原样还原成一问回答，与当时同一套画法。以前的记录只有文字
      // 与过程行的几句话，照旧简画。
      // 记着当时完整样子的照原样还原；以前的记录只有文字、过程行的几句话与卡片
      // （[legacyReply]）。两种都还原成 [ReplyTurn]，与当场同一套画法。
      final restored = switch ((e.reply, groups)) {
            (final Map<String, dynamic> reply, final List<int> groups) when groups.fold(0, (a, b) => a + b) == rebuilt.length =>
              restoreReply(reply, cards: _split(rebuilt, groups), images: images, acted: acted),
            _ => null,
          } ??
          legacyReply(e, rebuilt, failed: l10n.chatTurnFailed);
      final restoredGroups = e.reply != null && groups != null ? groups : [for (final _ in rebuilt) 1];
      turns.addAll([
        UserTurn(e.question),
        ReplyTurn(
          text: restored.text,
          trace: restored.trace,
          status: restored.status,
          error: restored.error,
          suggestions: restored.suggestions,
          ask: ask,
          limit: restored.limit,
          started: e.at,
          elapsed: restored.elapsed,
          restored: snapshots,
          groups: restoredGroups,
        ),
      ]);
    }
    if (opening != _opening || _conversation != null) {
      fillings.dispose();
      return;
    }
    _refs = refs;
    _fillings.dispose();
    _fillings = fillings;
    _unreported.addAll(notes);
    final restored = chatCheckRecord(log);
    _restored = restored.record;
    _words = restored.words;
    _said = [for (final w in restored.words) w.text];
    _conversation = id;
    _saving = ref.read(chatHistorySettingsProvider).save;
    // 从以前「使用记忆」的存档迁来的只有文字，发给模型的历史是拼出来的：存下来，接着问
    // 记下的消息才接得上（不然再重开只剩新问的几条）。时刻取最后一问的，列表上不挪位。
    if (!log.any((e) => e is TaskMessagesEntry || e is TaskCompactedEntry) && history.isNotEmpty) {
      _save(TaskCompactedEntry(entries.last.at, history));
    }
    _hookCards([for (final t in turns) ..._cardsOf(t)]);
    state = ChatState(turns: turns, history: history);
  }

  static List<List<AssistantCard>> _split(List<AssistantCard> cards, List<int> groups) {
    var at = 0;
    return [
      for (final n in groups) cards.sublist(at, at += n),
    ];
  }

  /// 给对话记录里的一段改名。
  Future<void> renameChat(String id, String title) async {
    final name = title.trim();
    if (name.isEmpty) throw ArgumentError.value(title, 'title', '名字不能为空');
    await ref.read(chatStoreProvider).append(id, ChatTitleEntry(ref.read(assistantClockProvider)(), name));
    ref.invalidate(chatListProvider);
  }

  /// 删掉对话记录里的一段。正开着的那段先换成新对话。
  Future<void> deleteChat(String id) async {
    if (id == _conversation) reset();
    await ref.read(chatStoreProvider).delete(id);
    ref.invalidate(chatListProvider);
  }

  /// 删掉全部对话记录（存储空间页）。开着的那段一起没了，换成新对话：接着写只会留下
  /// 一段缺了开头的记录。
  Future<void> deleteAllChats() async {
    if (_conversation != null) reset();
    await ref.read(chatStoreProvider).clear();
    ref.invalidate(chatListProvider);
    ref.invalidate(chatStorageProvider);
  }

  /// 打开任务对话时读到的任务与记录：第一问时由它重建核对记录（见 [taskAuthorizer]）。
  ({AgentTask task, List<TaskLogEntry> log})? _taskLog;

  /// 用户在待确认卡上按了「办理」的那一步：下一问建好授权关后交给它（见
  /// [Authorizer.confirmOnce]）。别的话发出去时作废。
  ({String tool, String intent})? _pressed;

  /// 按「办理」：等于用户在任务对话里说「办理：那一步」。正在回答时不接。
  bool _press(TaskConfirm confirm) {
    if (state.busy) return false;
    _pressed = (tool: confirm.tool, intent: confirm.intent);
    _send('办理：${confirm.intent}', features: const {}, mainCampus: _mainCampus);
    return true;
  }

  /// 任务对话取数时用的校区名（与主对话页给的一样，见 [assistantDataProvider]）。
  String _mainCampus = '';

  set mainCampus(String name) => _mainCampus = name;

  /// 短编号在一段对话里一直有效：上一问查到的通知，下一问还能打开。
  RefTable _refs = RefTable();

  /// 本段对话里代填的申请。换新对话时释放（每份各占一个规则引擎）。
  HallFillings _fillings = HallFillings();

  /// 本段对话里代填的报修单。
  RepairFillings _repairs = RepairFillings();

  /// 本段对话里读过的学校网页、允许读的网址。
  CampusSession _campus = CampusSession();

  /// 用户在卡片上做过、模型还不知道的事。下一问时放在问题前面一起发过去。
  final _unreported = <String>[];

  /// 这段对话的授权关：核对记录与没通过的计数跟着对话走，换新对话时换掉。
  Authorizer? _authorizer;

  /// 最近一问用的模型设置：核对模型「与助手相同」时用它。
  LlmConfig? _llm;

  /// 这段对话里用户本人说过的话，工具核对不能编的信息时用（见 [ToolContext.said]）。
  List<String> _said = [];

  /// 同上，带着时刻与回答的是哪个问题：建自动任务时逐字核对原话用（见 [ToolContext.words]）。
  List<UserWords> _words = [];
  Completer<void>? _cancel;
  StreamSubscription<AgentEvent>? _run;

  /// 最近一问用的那套工具，重试时拿它再跑一次。
  ToolBox? _box;

  /// 这段对话的名字（开始的时刻），对话记录按它存。
  String? _conversation;

  /// 开着的这段对话在对话记录里的编号；还没问过为空。
  String? get conversation => _conversation;

  /// 这段对话记不记进对话记录：第一问（或重新打开）时按设置定下，中途改了设置从下一
  /// 段起算。只记一半的记录接不上（缺了前面的消息）。
  bool _saving = false;

  /// 这段对话的工作区，第一问时建（用到文件工具时才真正起来），换对话时关掉。
  ChatWorkspace? _workspace;

  /// 工作区的 /work：任务对话用任务的（与后台共用），记进对话记录的放在记录旁边，不记的
  /// 放在内存里。
  ChatWorkspace _workspaceNow() => _workspace ??= ChatWorkspace(
        shell: loadShell,
        workDir: switch ((task, _conversation)) {
          (final String id, _) => ref.read(taskStoreProvider).workDir(id),
          (null, final String id) when _saving => ref.read(chatStoreProvider).workDir(id),
          _ => null,
        },
        apps: UserApps.sourceMounts,
      );

  /// 记过程行、卡片用的界面语言：对话记录里存的是写好的文字。主对话随每一问给。
  L10n? _l10n;

  /// 这一问用户的原话、回答的是 Remi 的哪个提问，答完时记下来。
  String? _question;
  String? _asked;

  /// 重新打开的旧对话：由记录重建的核对记录，建授权关时交给它。
  CheckRecord? _restored;

  /// 每次 [reset] 加一：[openChat] 等完记录后看它变没变，变了就是用户已经换了对话。
  int _opening = 0;

  /// 会话层：量过的历史长度、每问前的压缩、对话循环（与自动任务、写应用共用）。
  final _session = AgentSession();

  @override
  ChatState build() {
    ref.onDispose(() {
      _abandon();
      _fillings.dispose();
      _workspace?.dispose();
    });
    // 外部服务的清单先读起来，第一问时就有，问的时候不用等。
    ref.read(mcpServersProvider);
    return const ChatState();
  }

  /// 问一句。[features] 是服务页登记的功能，见 [systemPrompt]；[mainCampus] 见
  /// [assistantDataProvider]。
  void send(String text, {required Map<String, String> features, required String mainCampus, required L10n l10n}) {
    if (state.busy) return;
    _pressed = null;
    _l10n = l10n;
    _send(text, features: features, mainCampus: mainCampus);
  }

  void _send(String text, {required Map<String, String> features, required String mainCampus}) {
    final question = text.trim();
    if (question.isEmpty) return;
    // 上一问停在一个问题上：这句话就是回答，作为那次 ask_user 的结果发回去，不另起
    // 一条用户消息（带着调用、没有结果的回复后面不能直接接用户消息）。
    final pending = _pendingAsk();
    _question = question;
    _asked = pending == null ? null : _askedIn(pending);
    if (_conversation == null) {
      _conversation = _conversationName(ref.read(assistantClockProvider)());
      _saving = task == null && ref.read(chatHistorySettingsProvider).save;
    }
    state = ChatState(turns: [...state.turns, UserTurn(question), ReplyTurn(started: ref.read(assistantClockProvider)())], history: state.history);
    final cancel = _cancel = Completer<void>();
    _run = _ask(question, pending, features, mainCampus, cancel.future).listen(
      _apply,
      onError: (Object error) {
        _reply((r) => r.copyWith(trace: _closeThought(r.trace), status: ReplyStatus.failed, error: error));
        _recordTurn();
      },
      cancelOnError: true,
    );
  }

  /// 历史停在一个还没答的 ask_user 上：那次调用的标识。按历史认，不按界面上的回答
  /// 认：补上结果之前出了错（设置不全），最后一条回答是那条错误，问题却还悬着，下一
  /// 句话仍要作为它的结果发回去，否则带着调用、没有结果的那条回复会让之后每次请求都
  /// 被拒。
  String? _pendingAsk() => AgentSession.pendingAsk(state.history, AskUserTool.toolName);

  /// 悬着的那次 ask_user 问的话，从历史里的调用读：重新打开的对话里，界面上没有那一问
  /// 的提问卡。
  String _askedIn(String callId) {
    final call = state.history.last.toolCalls.singleWhere((c) => c.id == callId);
    return (jsonDecode(call.arguments) as Map<String, dynamic>)['question'] as String;
  }

  /// 用户接进来的外部服务（MCP）的工具。没加过服务时不连网、不等；清单还没读出来、
  /// 连不上的都当作没有，不挡这一问。
  Future<List<AgentTool>> _externalTools() async {
    try {
      final List<McpServer> servers = ref.read(mcpServersProvider).value ?? const [];
      if (!servers.any((s) => s.enabled)) return const [];
      return await ref.read(mcpHubProvider).agentTools(servers);
    } on Object {
      return const [];
    }
  }

  Stream<AgentEvent> _ask(
    String question,
    String? answering,
    Map<String, String> features,
    String mainCampus,
    Future<void> cancelled,
  ) async* {
    final settings = await ref.read(assistantConfigProvider.future);
    final config = settings.llm;
    if (!config.complete) throw StateError('助手的模型服务没有设置完整');
    // 任务对话不读写「关于你」：后台与前台的系统提示、工具一字不差（见 [taskPrompt]）。
    final memoryOn = settings.memory && task == null;
    final memory = memoryOn ? ref.read(assistantMemoryProvider) : null;
    final log = memoryOn ? ref.read(chatStoreProvider) : null;
    final index = memory == null ? null : memoryIndex(await memory.all()) ?? '';
    final data = ref.read(assistantDataProvider)(mainCampus);
    StudyLevel? level;
    try {
      level = await data.studyLevel();
    } on Object {
      // 身份只用来在 <context> 里写一句「本科生」；取不到就写身份未知，问到成绩时由
      // 成绩工具把真实的错误报出来，不在这里拦下整个问题。
      level = null;
    }
    String? organization;
    try {
      organization = await data.organization();
    } on Object {
      // 学院也只是 <context> 里的一行，取不到就不写。
      organization = null;
    }
    final now = ref.read(assistantClockProvider)();
    CurrentTerm? term;
    try {
      term = await data.cachedCurrentTerm(now);
    } on Object {
      // 本学期只是 <context> 里的一行，帮模型写对学期与周次；读不出缓存就不写，问到
      // 学期相关的事时由工具现取、把真实的错误报出来。
      term = null;
    }
    // 核对记录只收用户本人的话：这一问的原话，或对助手提问的回答（连同那个问题）。
    _llm = config;
    final taskLog = _taskLog;
    if (task != null && taskLog == null) throw StateError('任务对话还没有从记录载入');
    final authorizer = _authorizer ??= taskLog != null
        ? taskAuthorizer(
            task: taskLog.task,
            log: taskLog.log,
            llm: config,
            checkModel: ref.read(checkModelFactoryProvider),
            store: ProviderAuthStore(ref),
            authLog: ref.read(authLogProvider),
            tasks: ref.read(taskStoreProvider),
            now: ref.read(assistantClockProvider),
          )
        : Authorizer(
      store: ProviderAuthStore(ref),
      checker: IntentChecker(
        connect: (model) {
          final llm = _llm!;
          return ref.read(checkModelFactoryProvider)(
            model == null ? llm : LlmConfig(baseUrl: llm.baseUrl, apiKey: llm.apiKey, model: model),
          );
        },
        defaultModel: () => _llm!.model.trim(),
        record: _restored,
      ),
      now: ref.read(assistantClockProvider),
      log: ref.read(authLogProvider),
      onExecuted: (intent) => _save(TaskDoneEntry(ref.read(assistantClockProvider)(), intent)),
    );
    if (_pressed case final pressed?) {
      authorizer.confirmOnce(tool: pressed.tool, intent: pressed.intent);
    } else {
      authorizer.clearConfirmed();
    }
    _pressed = null;
    _said.add(question);
    if (answering == null) {
      _words.add(UserWords(text: question, at: now));
      authorizer.checker.record.userSaid(question, at: now);
    } else {
      // 悬着的问题由历史认出来（见 [_pendingAsk]），问的话也从那次调用里读。
      final asked = _asked!;
      _words.add(UserWords(text: question, at: now, question: asked));
      authorizer.checker.record.answered(question: asked, answer: question, at: now);
    }
    // 卡片上的操作不在对话历史里，模型不知道，随这一问一起告诉它。
    final events = [..._unreported];
    _unreported.clear();
    final ChatMessage message;
    if (answering != null) {
      message = ChatMessage.tool(
        callId: answering,
        content: encodeToolResult({'answer': question, if (events.isNotEmpty) 'app_events': events}),
      );
    } else {
      // 常用地点只给名字与地点名，坐标留在本机。取不到（没绑宿舍、电费没取到）就不写。
      String? places;
      try {
        places = savedPlacesLine(await ref.read(resolvedPlacesProvider.future));
      } on Object {
        places = null;
      }
      message = ChatMessage.user(userMessage(
          now: now, level: level, organization: organization, events: events, text: question, memory: index, term: term, places: places));
    }
    // 这条消息定下来就不再改：下一问时它是前缀的一部分。问题在结果补上的同时算答了：
    // 在那之前出错（设置不全），问题还留着，下一句话还是回答它。
    final turns = [
      for (final t in state.turns)
        switch (t) {
          ReplyTurn(:final ask?) when ask.callId == answering => t.copyWith(ask: ask.done),
          _ => t,
        },
    ];
    final prior = state.history;
    state = ChatState(turns: turns, history: [...prior, message]);
    // 回答一个问题的那条（ask_user 的结果）当场记下：没有它，那次调用悬着，之后每次
    // 请求都被拒。新起的一问才等回复一起记。
    if (answering != null) {
      _persist(message);
    } else {
      _unsaved = message;
    }
    final model = ref.read(chatModelFactoryProvider)(config);
    final directory = await ref.read(siteDirectoryProvider.future);
    // 用户接进来的外部服务（MCP）的工具，与长尾工具一起不进工具列表，排在长尾后面
    // （find_tools 找、run_code 调）。自动任务的对话不带。
    final external = task == null ? await _externalTools() : const <AgentTool>[];
    // 用户发来的学校网址可以读（campus_read 只读对话里出现过的网址）。
    if (answering == null) _campus.allowFromText(question);
    final (:system, :tools) = task == null
        ? (
            system: ChatMessage.system(systemPrompt(memory: settings.memory, features: features)),
            tools: assistantTools(memory: settings.memory, directory: directory),
          )
        : taskPrompt(directory);
    final images = ref.read(imageInputStoreProvider).support(config);
    final box = _box = ToolBox(
      tools,
      deferred: [...deferredTools(), ...external],
      apps: miniAppSource(() => ref.read(capabilityRegistryProvider)),
      authorizer: authorizer,
      codeRuntime: loadCodeRuntime,
      context: ToolContext(
        data: data,
        refs: _refs,
        now: now,
        fillings: _fillings,
        repairs: _repairs,
        campus: _campus,
        memory: memory,
        conversations: log,
        auth: authorizer.store,
        history: ref.read(hallHistoryProvider),
        said: _said,
        words: _words,
        tasks: ref.read(taskStoreProvider),
        taskId: task,
        images: images,
        places: ref.read(placeSourceProvider),
        locator: newLocator(ref, data, now),
        builds: task == null ? JobsStarter(ref.read(buildJobsProvider)) : null,
        workspace: _workspaceNow(),
      ),
    );
    // 新的一问（不是回答 ask_user）开始前，历史太长就先压缩，见 [AgentSession.run]。
    yield* _session.run(
      model: model,
      system: system,
      tools: box,
      history: state.history,
      cancelled: cancelled,
      newQuestion: answering == null,
      window: () => ref.read(modelWindowsProvider).of(config),
      withReasoning: config.echoesReasoning,
      images: images,
    );
  }

  void _apply(AgentEvent event) {
    switch (event) {
      case AgentReasoning(:final text):
        _reply((r) {
          final now = ref.read(assistantClockProvider)();
          final trace = [...r.trace];
          if (r.thinkingNow case final ThoughtItem t) {
            trace.last = ThoughtItem(text: t.text + text, started: t.started);
          } else {
            trace.add(ThoughtItem(text: text, started: now));
          }
          return r.copyWith(trace: trace);
        });
      case AgentThoughtEnded():
        _reply((r) => r.copyWith(trace: _closeThought(r.trace)));
      case AgentRetrying():
        // 连接断了，这一轮要重发：已经显示的这一轮的话作废（之前几轮的话在调工具时已挪进过程）。
        _reply((r) => r.copyWith(text: '', trace: _closeThought(r.trace)));
      case AgentText(:final text):
        _reply((r) => r.copyWith(text: r.text + text));
      case AgentRoundSkipped():
        // 与下面 StepStarted 一样：这一轮的话是开场白，挪进过程。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(text: '', trace: [...r.trace, if (note.isNotEmpty) NoteItem(note)]);
        });
      case StepStarted(:final call, :final topic):
        // 这一轮先说了话再调工具：那段话是开场白，不是回答，挪进过程，排在这一步前
        // 面。同一轮里后面几步开始时正文已经清空，不会重复挪。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(
            text: '',
            trace: [
              ...r.trace,
              if (note.isNotEmpty) NoteItem(note),
              StepView(call: call, topic: topic, retryable: _box!.retryable(call)),
            ],
          );
        });
      case StepFinished(:final callId, :final run):
        _hook(run);
        if (run.output != null && _changesMemory(callId)) ref.invalidate(memoryEntriesProvider);
        _reply((r) => r.copyWith(trace: [
              for (final i in r.trace)
                if (i is StepView && i.id == callId) i.finish(run) else i,
            ]));
      case AgentAsked(:final callId, :final question, :final options):
        // 这一轮先说的话收进过程，问题本身当作这一问的回答显示。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(
            text: question,
            trace: [..._closeThought(r.trace), if (note.isNotEmpty) NoteItem(note)],
            ask: AskView(callId: callId, question: question, options: options),
          );
        });
      case AgentCommitted(:final messages):
        state = ChatState(turns: state.turns, history: [...state.history, ...messages]);
        for (final m in [?_unsaved, ...messages]) {
          _persist(m);
        }
        _unsaved = null;
      case AgentCompacted(:final history):
        state = ChatState(turns: state.turns, history: history);
        _persistCompacted(history);
        _unsaved = null;
      case AgentFinished(:final stopped, :final limit):
        _reply((r) {
          if (stopped) return _stopped(r);
          if (r.ask case final AskView ask) {
            // 停在问题上的这一问也记进原文：以后翻得到用户当时要办的事。
            _archive(ask.question);
            return r.copyWith(trace: _closeThought(r.trace), status: ReplyStatus.done);
          }
          final (text, trace) = _recoverAnswer(r.text, _closeThought(r.trace));
          final split = splitSuggestions(text);
          _archive(stripCites(split.text));
          return r.copyWith(
            text: split.text,
            suggestions: split.suggestions,
            trace: trace,
            status: ReplyStatus.done,
            limit: limit,
          );
        });
        _recordTurn();
    }
  }

  /// 停下的这一问：还没回来的那几步不会再有结果了，从过程里拿掉，只留做完的。
  ReplyTurn _stopped(ReplyTurn r) => r.copyWith(
        trace: [
          for (final i in _closeThought(r.trace))
            if (i is! StepView || i.run != null) i,
        ],
        status: ReplyStatus.stopped,
      );

  /// 答完时认一认最后那段开场白是不是其实就是回答。
  ///
  /// 模型偶尔先把回答整个写完，再在同一轮里调一个工具（记一条记忆、放一个入口），
  /// 最后一轮就没什么可说的了。这时那段话在调工具时按开场白挪进了过程，回答反倒空着
  /// （2026-11-30 Echo 的截图：整段回答显示在思考下面）。所以：最后一轮什么都没写，
  /// 或者只写了一句短话、而那段开场白一看就是回答（带组件标签、来源标注，或者够长），
  /// 就把它挪回来当回答，短话接在后面。
  static (String, List<TraceItem>) _recoverAnswer(String text, List<TraceItem> trace) {
    final at = trace.lastIndexWhere((i) => i is NoteItem);
    if (at < 0) return (text, trace);
    final note = (trace[at] as NoteItem).text;
    final rest = text.trim();
    if (rest.isNotEmpty && !(rest.length < _shortTail && _answerLike(note))) return (text, trace);
    return (
      [note, if (rest.isNotEmpty) rest].join('\n\n'),
      [...trace]..removeAt(at),
    );
  }

  /// 答完时最后一轮这么短（字数）以内的，算「只写了一句短话」。
  static const _shortTail = 40;

  /// 开场白至少这么长（字数）就像是回答了：真开场白只有一句「我先查一下」。
  static const _answerLength = 160;

  static bool _answerLike(String note) =>
      note.length >= _answerLength ||
      citeMark.hasMatch(note) ||
      splitAnswer(note).any((s) => s is! TextSegment) ||
      note.contains('<suggestions>');

  bool _changesMemory(String callId) => switch (state.turns.last) {
        ReplyTurn(:final steps) =>
          steps.any((s) => s.id == callId && (s.topic is MemorySaveTopic || s.topic is MemoryDeleteTopic)),
        _ => false,
      };

  static String _conversationName(DateTime at) =>
      '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';

  /// 这一问发出的那条消息，随第一批定下来的回复一起记下：在那之前出错或停下，记录停在
  /// 上次的回复上，不留一条没有回复的用户消息（与下一条相连，DeepSeek 的推理模型报
  /// 400）。
  ChatMessage? _unsaved;

  /// 发给模型的消息定下一条记一条，下次原样接着发：任务对话记进任务记录（后台与前台
  /// 都接着它），主对话记进对话记录（重新打开时接着它）。写不进去交给 Zone 的错误处理
  /// 报出来。
  void _persist(ChatMessage message) {
    final entry = TaskMessagesEntry(ref.read(assistantClockProvider)(), [message]);
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else {
      _save(entry);
    }
  }

  void _persistCompacted(List<ChatMessage> history) {
    final entry = TaskCompactedEntry(ref.read(assistantClockProvider)(), history);
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else {
      _save(entry);
    }
  }

  /// 任务对话：答完的一问记进任务记录。写不进去不能挡住回答，但也不能当没发生：交给
  /// Zone 的错误处理报出来。
  void _archive(String answer) {
    final question = _question;
    if (task case final String id when question != null) {
      unawaited(ref.read(taskStoreProvider).append(
          id, TaskAskEntry(ref.read(assistantClockProvider)(), question: question, answer: answer.trim())));
    }
  }

  /// 主对话：记一条进对话记录（这段对话记的话）。写不进去同上，交给 Zone 报出来。
  void _save(TaskLogEntry entry) {
    final id = _conversation;
    if (!_saving || id == null) return;
    unawaited(ref.read(chatStoreProvider).append(id, entry));
  }

  /// 主对话：这一问结束了（答完、停在提问上、停下或出错），连同过程行与卡片记进对话
  /// 记录，列表上就有了它。
  void _recordTurn() {
    if (!_saving) return;
    final reply = state.turns.last as ReplyTurn;
    final l10n = _l10n ?? (throw StateError('主对话每一问都带着界面语言'));
    final steps = [for (final s in reply.steps) if (s.run != null) s];
    final toolCards = reply.toolCards;
    final grouped = [for (final (c, t) in toolCards) chatSnapshots([c], [t])];
    final images = <String, Uint8List>{};
    final archive = archiveReply(
      reply,
      l10n: l10n,
      cards: [for (final (c, _) in toolCards) c],
      putImage: (name, bytes) => images[name] = bytes,
    );
    final id = _conversation;
    if (id != null) {
      // 先写图，再写引用它的那条：同一个存储按先后写。
      for (final MapEntry(:key, :value) in images.entries) {
        unawaited(ref.read(chatStoreProvider).putFile(id, key, value));
      }
    }
    _save(ChatTurnEntry(
      reply.started!,
      question: _question!,
      asked: _asked,
      answer: stripCites(reply.text).trim(),
      headline: traceHeadline(l10n, steps),
      steps: [for (final s in steps) stepDone(l10n, s.topic)],
      cards: [for (final g in grouped) ...g],
      groups: [for (final g in grouped) g.length],
      reply: archive,
      status: switch (reply.status) {
        ReplyStatus.done => ChatTurnStatus.done,
        ReplyStatus.stopped => ChatTurnStatus.stopped,
        ReplyStatus.failed => ChatTurnStatus.failed,
        ReplyStatus.running => throw StateError('这一问还没结束'),
      },
      ask: switch (reply.ask) {
        AskView(:final question, :final options) => (question: question, options: options),
        null => null,
      },
    ));
    ref.invalidate(chatListProvider);
  }

  /// 卡片上能按的东西接到对话上：按下做成了，记进过程。
  void _hook(ToolRun run) => _hookCards(run.output?.cards ?? const []);

  void _hookCards(List<AssistantCard> cards) {
    for (final card in cards) {
      if (_actionOf(card) case final CardAction action) action.onActed = (acted) => _acted(action, acted);
      if (card case TaskConfirmCard(:final confirm)) confirm.onPress = _press;
      // 待确认卡片上勾了「始终允许」、办成了：记一条规则。
      if (_pendingOf(card) case final PendingConfirm pending) {
        pending.onConfirmed = (p) {
          if (p.allow && p.scope != null) unawaited(ref.read(authSettingsProvider.notifier).addRule(p.scope!));
        };
      }
    }
  }

  /// 卡片上的「始终允许」确认部分。逐类写全，不留缺省：新加一种卡要在这里决定它有没有。
  static PendingConfirm? _pendingOf(AssistantCard card) => switch (card) {
        PendingBookingCard(:final booking) => booking.confirm,
        PendingActionCard(:final action) => action.confirm,
        CancelBookingCard(:final cancellation) => cancellation.pending,
        HallFillCard(:final filling) => filling.pending,
        RepairFillCard(:final filling) => filling.pending,
        CoursesCard() ||
        GradesCard() ||
        BalanceCard() ||
        LocationOffCard() ||
        AppBuildCard() ||
        SpaceBookedCard() ||
        ActionResultCard() ||
        DeclarationCard() ||
        TaskCard() ||
        TaskConfirmCard() =>
          null,
      };

  /// 把没查到的那一步再跑一次。取到了，过程行恢复正常、结果卡补上；下一问时告诉模型
  /// 这一次取到了什么（历史里那次失败的结果不改写）。
  Future<void> retry(String stepId) async {
    if (state.busy) throw StateError('回答进行中，不能重试');
    final box = _box ?? (throw StateError('这段对话还没有调用过工具'));
    StepView? step;
    int? at;
    for (final (i, turn) in state.turns.indexed) {
      if (turn is! ReplyTurn) continue;
      for (final item in turn.steps) {
        if (item.id == stepId) (step, at) = (item, i);
      }
    }
    if (step == null || at == null) throw StateError('没有编号为 $stepId 的步骤');
    if (!step.retryable || !step.failed || step.retrying) throw StateError('这一步不能重试');
    _replace(at, stepId, step.retried);
    final run = await box.run(step.call);
    // 重试途中换了新对话：那一步已经不在了。
    if (!identical(_box, box)) return;
    _hook(run);
    final done = step.finish(run);
    _replace(at, stepId, done);
    if (!done.failed) {
      // 读到的图只在对话循环里附给模型，这里附不上：说明一句，要看再读。
      final images = run.output?.images.isNotEmpty ?? false;
      _unreported.add('用户在过程里重试了 ${step.call.name}（参数 ${step.call.arguments}），这次取到了，结果：${run.content}。'
          '${images ? '这次读到的图片没有附上，要看时再读一次它的编号。' : ''}');
    }
  }

  void _replace(int at, String stepId, StepView step) {
    final turns = [...state.turns];
    final reply = turns[at] as ReplyTurn;
    turns[at] = reply.copyWith(trace: [
      for (final i in reply.trace)
        if (i is StepView && i.id == stepId) step else i,
    ]);
    state = ChatState(turns: turns, history: state.history);
  }

  /// 把还没结束的那段思考记上时长。
  List<TraceItem> _closeThought(List<TraceItem> trace) {
    if (trace.lastOrNull case final ThoughtItem t when t.open) {
      final elapsed = ref.read(assistantClockProvider)().difference(t.started);
      return [...trace.take(trace.length - 1), ThoughtItem(text: t.text, started: t.started, elapsed: elapsed)];
    }
    return trace;
  }

  /// 卡片上的一步做成了：接到发出那张卡片的那一问的过程后面，并记下来下一问告诉模型。
  ///
  /// 同一个对象（一份申请）可能出现在几问的卡片里，接到最后一次出现它的那一问上。
  void _acted(CardAction action, CardActed acted) {
    _unreported.add(acted.modelNote);
    // 待确认卡片上按了「预约」：约成后换上的卡（能撤销、要接着填的申请）也要接上。
    if (action case ResultingAction(:final ToolOutput result)) _hookCards(result.cards);
    // 办成了的记进核对记录：之后的核对知道已经办过什么。「暂不」与确认声明不是办理。
    switch (acted.kind) {
      case CardActionKind.declined || CardActionKind.declare:
        break;
      default:
        final intent = acted.done ?? acted.modelNote;
        if (_authorizer case final authorizer?) {
          authorizer.executed(intent);
        } else {
          // 重开旧对话后、问第一句之前按的：还没有核对器，直接记进重建的核对记录与对话记录。
          _restored?.done(intent);
          _save(TaskDoneEntry(ref.read(assistantClockProvider)(), intent));
        }
    }
    int? at;
    for (final (i, turn) in state.turns.indexed) {
      if (_cardsOf(turn).any((c) => _actionsOf(c).any((a) => identical(a, action)))) at = i;
    }
    // 卡片都在对话里，找不到就是对话已经换过：那张卡片不该还能按。
    if (at == null) throw StateError('按下的卡片不在当前对话里');
    final turns = [...state.turns];
    switch (turns[at]) {
      case final ReplyTurn reply:
        var after = reply.copyWith(trace: [...reply.trace, ActionItem(acted.kind)]);
        // 卡片变了，那一问的卡在对话记录里重记一遍。任务对话与不保存的对话不记。
        if (_saving) {
          final toolCards = reply.toolCards;
          final List<CardSnapshot> snapshots;
          final List<int> groups;
          if (reply.restored case final restored?) {
            // 重开的一问：卡都是重建的，一张对一条；只重记按下的那一张。
            snapshots = [
              for (final (i, (card, _)) in toolCards.indexed)
                if (_actionsOf(card).any((a) => identical(a, action)))
                  ...chatSnapshots([card], [_toolOf(restored[i])])
                else
                  restored[i],
            ];
            groups = reply.groups!;
            after = after.withRestored(snapshots);
          } else {
            final grouped = [for (final (c, t) in toolCards) chatSnapshots([c], [t])];
            snapshots = [for (final g in grouped) ...g];
            groups = [for (final g in grouped) g.length];
          }
          _save(ChatCardsEntry(
            ref.read(assistantClockProvider)(),
            of: reply.started!,
            cards: snapshots,
            groups: groups,
            acted: [for (final i in after.trace) if (i is ActionItem) i.kind.name],
          ));
        }
        turns[at] = after;
      // 后台那几条没有过程时间线，按下的事只告诉模型、记进核对记录。
      case TaskHeadTurn() || TaskRunTurn():
        return;
      case UserTurn():
        throw StateError('用户的话里没有卡片');
    }
    state = ChatState(turns: turns, history: state.history);
    ref.invalidate(chatListProvider);
  }

  static List<AssistantCard> _cardsOf(ChatTurn turn) => switch (turn) {
        ReplyTurn(:final cards) => cards,
        TaskHeadTurn(:final card) => [card],
        TaskRunTurn(:final cards) => cards,
        UserTurn() => const <AssistantCard>[],
      };

  /// 重建的卡原来是哪个工具放的：只有待确认卡要它（见 [chatSnapshots]），重建出来的
  /// 待确认卡已过期、按不了；申请表重开后还能交，记成交表的工具。
  static String _toolOf(CardSnapshot snapshot) => switch (snapshot.record) {
        ConfirmRecord(:final tool) => tool,
        ApplicationRecord() => 'hall_fill',
        BookedRecord() || DoneRecord() => '',
      };

  /// 一张卡背后能按的东西，连同待确认的预约约成后换上的那几张卡里的。
  Iterable<CardAction> _actionsOf(AssistantCard card) sync* {
    final action = _actionOf(card);
    if (action == null) return;
    yield action;
    if (action case ResultingAction(:final ToolOutput result)) {
      for (final inner in result.cards) {
        yield* _actionsOf(inner);
      }
    }
  }

  /// 卡片背后能按的东西。逐类写全，不留缺省：新加一种卡要在这里接上，否则它的按键
  /// 到不了模型、过程与核对记录。
  CardAction? _actionOf(AssistantCard card) => switch (card) {
        SpaceBookedCard(:final booking) => booking,
        CancelBookingCard(:final cancellation) => cancellation,
        HallFillCard(:final filling) => filling,
        RepairFillCard(:final filling) => filling,
        TaskCard(:final handle) => handle,
        PendingBookingCard(:final booking) => booking,
        PendingActionCard(:final action) => action,
        ActionResultCard(:final result) => result,
        DeclarationCard(:final declaration) => declaration,
        TaskConfirmCard(:final confirm) => confirm,
        CoursesCard() || GradesCard() || BalanceCard() || LocationOffCard() || AppBuildCard() => null,
      };

  void _reply(ReplyTurn Function(ReplyTurn) update) {
    final turns = [...state.turns];
    var after = update(turns.last as ReplyTurn);
    // 这一问结束的那一下记下用了多久，过程行的标题要写。
    final from = after.started;
    if (from != null && after.status != ReplyStatus.running && after.elapsed == null) {
      after = after.copyWith(elapsed: ref.read(assistantClockProvider)().difference(from));
    }
    turns[turns.length - 1] = after;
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
    _opening++;
    _abandon();
    // 答到一半换了对话：这一问照按了停止记进对话记录。不记的话，第一问就停下的那段在
    // 列表上没有、保存期限也管不到它。
    if (state.turns.lastOrNull case ReplyTurn(status: ReplyStatus.running)) {
      _reply(_stopped);
      _recordTurn();
    }
    // 换掉的对话里还有按到一半的卡片（撤销还在路上）：做完了也不再记。
    for (final turn in state.turns) {
      if (turn is ReplyTurn) {
        for (final card in _cardsOf(turn)) {
          for (final action in _actionsOf(card)) {
            action.onActed = null;
          }
        }
      }
    }
    _refs = RefTable();
    _campus = CampusSession();
    _box = null;
    _authorizer = null;
    _said = [];
    _words = [];
    _pressed = null;
    _session.forget();
    _conversation = null;
    _saving = false;
    _workspace?.dispose();
    _workspace = null;
    _asked = null;
    _restored = null;
    _fillings.dispose();
    _fillings = HallFillings();
    _repairs = RepairFillings();
    _unreported.clear();
    state = const ChatState();
  }
}

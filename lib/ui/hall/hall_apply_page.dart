import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/page.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../agent/hall_history.dart';
import '../../net/http_client.dart';
import '../../plugins/points.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../state/hall.dart';
import '../../state/hall_history.dart';
import '../../systems/hall/engine.dart';
import '../../systems/hall/form.dart';
import '../../systems/hall/form_draft.dart';
import '../../systems/hall/hall.dart';
import '../../systems/reserve/reserve.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../booking/change_parts.dart';
import '../browser/browser.dart';
import 'guide_view.dart';
import 'hall_applications_page.dart';
import 'hall_date_field.dart';
import 'hall_person_field.dart';
import 'hall_place_fields.dart';

/// 原生办理一个表单事项：读须知、填表、提交。
///
/// 有认不全的表、分步骤的事项、或者要上传图片、搜索人员这类还没做的栏时，整个
/// 事项交给网页，不出现「一半原生、一半网页」。
class HallApplyPage extends ConsumerWidget {
  const HallApplyPage({super.key, required this.matter, this.reserveId, this.prefill = const {}});

  final HallFormMatter matter;

  /// 从预约进来的：预约号。见 [HallLaunch.reserveId]。
  final int? reserveId;

  /// 迷你应用替用户先填上的几栏：栏目名 → 文字、选项名或日期。见 [_FillingState._fillIn]。
  final Map<String, Object?> prefill;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = hallLaunchProvider((matter: matter, reserveId: reserveId));
    final value = ref.watch(provider);
    // 取发起数据失败（不是要登录）：除了重试，还给网页办理的入口——这个事项在
    // 网页上未必办不了（实测「电子签章验伪」的发起数据就是空的）。
    final failed = value.hasError && !value.isLoading;
    final (Object kind, Widget body) = switch (value.error) {
      // 分步骤的事项，这一步交上去了、下一步没取到：如实说，重试只取下一步。
      HallNextStepFailed(:final cause) when failed => (
          #next,
          _Unsupported(
            matter: matter,
            note: L10n.of(context).hallNextStepFailed,
            failure: cause,
            onRetry: ref.read(provider.notifier).loadNext,
            // 登录好了自己接着取，见 HallLaunchState.build。
            onSignIn: cause is SessionExpired ? () => signIn(context, ref, cause.system) : null,
          ),
        ),
      final Object error when failed && error is! SessionExpired => (
          #failed,
          _Unsupported(matter: matter, failure: error, onRetry: () => ref.invalidate(provider)),
        ),
      _ => (
          #form,
          RucAsyncPage(
            title: matter.name,
            longTitle: true,
            value: value,
            onRetry: () => ref.invalidate(provider),
            data: _launched,
          ),
        ),
    };
    return Scaffold(body: RucSwitcher(child: KeyedSubtree(key: ValueKey(kind), child: body)));
  }

  Widget _launched(HallLaunch launch) {
    final blockers = _blockers(launch);
    if (blockers.isNotEmpty) debugPrint('办事大厅 ${matter.id} 转网页：$blockers');
    // 交了一步换到下一步，也是整页淡入淡出。
    return RucSwitcher(
      child: blockers.isNotEmpty
          ? _Unsupported(matter: matter)
          : _DraftGate(
              // 换了一步就是另一组表：草稿、引擎、须知都重新来。键要按值相等：列表按
              // 身份比较，放进键里会让每次重建都当成换了表，须知重弹、已填的丢掉。
              key: ValueKey('${launch.step}:${[for (final f in launch.forms) (f.form as HallForm).id].join(',')}'),
              matter: matter,
              launch: launch,
              prefill: prefill,
            ),
    );
  }

  /// 原生办不了的原因。
  static List<String> _blockers(HallLaunch launch) => [
        for (final f in launch.forms)
          ...switch (f.form) {
            HallFormUnsupported(:final reasons) => reasons,
            HallForm(:final fillBlockers) => fillBlockers,
          },
      ];
}

class _Unsupported extends StatelessWidget {
  const _Unsupported({super.key, required this.matter, this.failure, this.onRetry, this.note, this.onSignIn});

  final HallFormMatter matter;

  /// 取发起数据失败时的错误；为 null 是能取到、但原生办不了。
  final Object? failure;
  final VoidCallback? onRetry;

  /// 失败之前已经办成了什么，写在最上面。
  final String? note;

  /// [failure] 是要登录时，去登录。
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucPage(
      title: matter.name,
      longTitle: true,
      children: [
        if (failure case final Object error) ...[
          if (note case final String note)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: Text(note, style: context.type.body, textAlign: TextAlign.center),
            ),
          if (error is SessionExpired)
            RucNeedsLogin(system: error.system, secondFactor: error is SecondFactorRequired, onSignIn: onSignIn)
          else
            RucFailure(error: error, onRetry: onRetry),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucButton(
              label: l10n.hallApplyWeb,
              icon: Icons.north_east_rounded,
              onPressed: () => openInApp(context, matter.entry, matter.name, refresh: [hallApplicationsProvider]),
            ),
          ),
        ] else
          RucMessage(
            text: l10n.hallApplyUnsupported,
            actionLabel: l10n.hallApplyWeb,
            onAction: () => openInApp(context, matter.entry, matter.name, refresh: [hallApplicationsProvider]),
          ),
      ],
    );
  }
}

/// 把迷你应用给的 [raw] 换成 [field] 存的样子；认不出、或这种栏不让应用填时为空。
///
/// 只有一个选项的栏（「本人承诺以上信息属实」这类）是用户的声明，不替用户勾。
@visibleForTesting
Object? prefillValue(HallFormField field, List<FieldOption> options, Object? raw) {
  final texts = [
    for (final v in raw is List ? raw : [raw])
      if (v is String || v is num) '$v'.trim(),
  ]..removeWhere((t) => t.isEmpty);
  if (texts.isEmpty) return null;
  final one = texts.length == 1 ? texts.single : null;
  switch (field.kind) {
    case FieldKind.text || FieldKind.multiline:
      return one;
    case FieldKind.number:
      return one != null && num.tryParse(one) != null ? one : null;
    case FieldKind.radio || FieldKind.select || FieldKind.checkbox:
      if (options.length < 2) return null;
      final picked = [
        for (final o in options)
          if (texts.contains(o.name)) {'name': o.name, 'value': o.value},
      ];
      if (picked.length != texts.length) return null;
      if (field.maxPicks case final max? when max > 0 && picked.length > max) return null;
      final many = field.kind == FieldKind.checkbox || field.multiple;
      if (!many && picked.length != 1) return null;
      final listed = field.kind == FieldKind.checkbox || (field.kind == FieldKind.select && field.listValued);
      return listed ? picked : picked.single;
    case FieldKind.date:
      final day = one == null ? null : DateTime.tryParse(one.replaceFirst(' ', 'T'));
      return day?.toUtc().toIso8601String();
    default:
      return null;
  }
}

/// 等草稿建好：引擎在后台起，要一会儿。草稿在状态层，跟着这次发起；这里订着它，
/// 页面卸载时订阅关掉，引擎随之释放。
class _DraftGate extends ConsumerWidget {
  const _DraftGate({super.key, required this.matter, required this.launch, required this.prefill});

  final HallFormMatter matter;
  final HallLaunch launch;
  final Map<String, Object?> prefill;

  @override
  Widget build(BuildContext context, WidgetRef ref) => RucSwitcher(
        child: switch (ref.watch(hallDraftProvider(launch))) {
          // 引擎脚本读不出来是打包出了错，不是用户能处理的，照常报错。
          AsyncValue(:final error?) => RucPage(
              key: const ValueKey(#error),
              title: matter.name,
              longTitle: true,
              children: [RucFailure(error: error)],
            ),
          AsyncValue(value: final slot?) => _Filling(
              key: const ValueKey(#form),
              matter: matter,
              launch: launch,
              forms: [for (final f in launch.forms) f.form as HallForm],
              slot: slot,
              prefill: prefill,
            ),
          _ => RucPage(
              key: const ValueKey(#loading),
              title: matter.name,
              longTitle: true,
              children: [RucMessage.loading()],
            ),
        },
      );
}

/// 流水号被占用，换新号没换成：这次没交上去。
class _SerialRenewFailed implements Exception {
  const _SerialRenewFailed(this.cause);

  final Object cause;
}

class _Filling extends ConsumerStatefulWidget {
  const _Filling({super.key, required this.matter, required this.launch, required this.forms, required this.slot, required this.prefill});

  final HallFormMatter matter;
  final HallLaunch launch;
  final List<HallForm> forms;
  final ({HallDraft? draft, Object? failure}) slot;
  final Map<String, Object?> prefill;

  @override
  ConsumerState<_Filling> createState() => _FillingState();
}

class _FillingState extends ConsumerState<_Filling> {
  late final HallDraft _draft;

  /// 规则引擎起不来（见 [hallDraftProvider]）：原生办不了，整个事项交给网页，并把
  /// 原因写上。
  Object? _engineFailure;

  bool _loggedViolations = false;

  /// 正在取数据源。取的时候不让提交：回填会改别的栏。
  bool _fetching = false;

  /// 没取成的数据源与原因。不取到就提交，回填的栏是空的，所以这时提交按钮换成
  /// 重新加载。
  final _unfetched = <DataSourceRequest>[];
  Object? _fetchError;

  /// 每栏一个键，提交前把屏幕滚到第一处问题。
  final _anchors = <String, GlobalKey>{};

  /// 控件键 → 这一栏的问题；整张表的问题（验证规则）在 [_formProblems]。
  Map<String, String> _fieldProblems = {};
  List<String> _formProblems = [];

  bool _submitting = false;

  /// 正在上传附件的栏 → 几个。
  final _uploading = <String, int>{};

  /// 附件还没传完就按了提交：提交键上方说明在等什么，传完自己消失。
  bool _submittedEarly = false;

  /// 这一步已经交上去、存过了：离开时不再存草稿。换到另一步时这一页还在淡出，也不存。
  bool _done = false;

  /// 草稿里有内容填回去了：表单顶上写一句。不用提示条，那会盖住提交键。
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    final slot = widget.slot;
    if (slot.failure case final Object failure) {
      _engineFailure = failure;
      return;
    }
    _draft = slot.draft!;
    // 须知要先读：页面一出来就弹，不读完不能填。读完再取数据源，取不成的错误
    // 才不会在须知后面一闪而过。已经读过的（页面重新挂载）不再弹。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!_draft.noticesRead) {
        if (!await _readNotices()) return;
        _draft.noticesRead = true;
        _draft.restoring.addAll(ref.read(hallDraftsProvider)[HallDrafts.keyOf(widget.launch)] ?? const []);
      }
      // 规则在加载时弹出的提示，须知读完再给。
      _showMessages();
      await _fetchDataSources();
    });
  }

  /// 离开这一页：填过的存成本机草稿，下次打开接着填；全清空了就删掉旧草稿。须知没读完
  /// 就离开的，上次的草稿还没填回来，不动它。
  void _leave() {
    if (_done || !_draft.noticesRead) return;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final drafts = ref.read(hallDraftsProvider.notifier);
    final written = _draft.written();
    if (written.isEmpty) {
      unawaited(drafts.remove(widget.launch));
      return;
    }
    unawaited(drafts.save(widget.launch, written));
    messenger.showRucSnackBar(L10n.of(context).draftSaved);
  }

  /// 把 [key] 那一栏滚到看得见的地方。
  Future<void> _reveal(String key) async {
    final target = _anchors[key]?.currentContext;
    if (target == null || !target.mounted) return;
    await Scrollable.ensureVisible(target,
        duration: Motion.of(context, Motion.page), curve: Motion.pageCurve, alignment: 0.2);
  }

  /// [key] 那一栏的附件开始传、传完了。
  void _onUploading(String key, bool started) {
    void apply() {
      final left = (_uploading[key] ?? 0) + (started ? 1 : -1);
      left > 0 ? _uploading[key] = left : _uploading.remove(key);
      if (_uploading.isEmpty) _submittedEarly = false;
    }

    mounted ? setState(apply) : apply();
  }

  /// 把规则要的数据源取回来、填回去，一个一个按顺序来；填回去或用户改了栏又引出
  /// 新的，接着取，取到没有为止。同一个数据源排着几次的只取最后一次：参数是最新
  /// 的，旧的结果晚到会把新的盖掉。取不成的留在 [_unfetched]，说明原因后停下。
  Future<void> _fetchDataSources() async {
    // 已经在取：新的请求由正在跑的那一轮接着取。
    if (_fetching) return;
    final repo = ref.read(hallRepositoryProvider);
    final queue = <DataSourceRequest>[];
    // 同一个数据源（逐行取的是同一行）只留最新的那次。
    Object? row(DataSourceRequest r) => (r.request['params'] as Map?)?['rRetableRowNum'];
    void enqueue(Iterable<DataSourceRequest> requests) {
      for (final r in requests) {
        queue
          ..removeWhere((q) => q.formId == r.formId && q.key == r.key && row(q) == row(r))
          ..add(r);
      }
    }

    enqueue(_unfetched);
    setState(() {
      _unfetched.clear();
      _fetchError = null;
      _fetching = true;
    });
    for (enqueue(_draft.takeDataSources()); queue.isNotEmpty; enqueue(_draft.takeDataSources())) {
      final request = queue.removeAt(0);
      // 登录回来接着取，不用再按一次「重新加载」。
      final result = await guardSignedIn(context, ref, () => repo.dataSource(request, widget.launch));
      if (!mounted) return;
      switch (result) {
        case AsyncData(:final value):
          await _draft.applyDataSource(request, value);
          if (!mounted) return;
          setState(() {});
          _showMessages();
        case AsyncError(:final error):
          enqueue(_draft.takeDataSources());
          setState(() {
            _unfetched.addAll([request, ...queue]);
            _fetchError = error;
            _fetching = false;
          });
          return;
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    }
    setState(() => _fetching = false);
    await _fillIn();
  }

  /// 还没填上的 [HallApplyPage.prefill]。
  late final _prefill = {...widget.prefill};

  /// 填上下一栏：先是上次的草稿，再是迷你应用给的（用户这次要办的，盖过草稿）。一次一栏：
  /// 填一栏可能引出别的栏或数据源，等那些取完（取完又会回到这里）再填下一栏。栏目找不到、
  /// 有重名、不能改、值认不出的跳过，由用户自己填。
  Future<void> _fillIn() async {
    while (_draft.restoring.isNotEmpty) {
      final saved = _draft.restoring.removeAt(0);
      final form = widget.forms.where((f) => f.id == saved.formId).firstOrNull;
      // 草稿还没填回来、用户已经自己改了的，以用户改的为准。
      if (form == null || _draft.edited.contains((form.id, saved.key)) || !_draft.accepts(form, saved)) continue;
      _restored = true;
      _draft.edited.add((form.id, saved.key));
      return _afterChanges([_draft.set(form, saved.key, saved.value)]);
    }
    while (_prefill.isNotEmpty) {
      final label = _prefill.keys.first;
      final raw = _prefill.remove(label);
      final found = [
        for (final form in widget.forms)
          for (final f in form.blocks.whereType<HallFormField>())
            if (f.label?.trim() == label.trim() && _draft.visible(form, f.key)) (form, f),
      ];
      if (found.length != 1) continue;
      final (form, field) = found.single;
      if (_draft.readonly(form, field.key)) continue;
      final value = prefillValue(field, _draft.optionsOf(form, field.key) ?? field.options, raw);
      if (value == null) continue;
      return _afterChanges([_draft.set(form, field.key, _boundDate(form, field.key, value).value)]);
    }
  }

  /// 规则弹出的提示（如「访问国家/地区最多选择3个」），与网页一样以提示条给出。
  void _showMessages() {
    _showAlerts();
    final messages = _draft.takeMessages();
    if (messages.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context).showRucSnackBar(messages.join('\n'), replace: true);
  }

  /// 正在弹的条件提示框；一次只弹一个，其余排着。
  bool _alerting = false;
  final _alertQueue = <EngineAlert>[];

  /// 条件成立时弹出的提示框（如「未关注公众号」），与网页一样要点按钮才关：继续
  /// 只是关掉，退出就离开办理。
  Future<void> _showAlerts() async {
    _alertQueue.addAll(_draft.takeAlerts());
    if (_alerting) return;
    _alerting = true;
    while (_alertQueue.isNotEmpty) {
      if (!mounted) return;
      final alert = _alertQueue.removeAt(0);
      final l10n = L10n.of(context);
      final exit = await showRucDialog<bool>(
        context,
        barrierDismissible: false,
        scrollable: true,
        title: alert.title.isEmpty ? null : alert.title,
        body: alert.content,
        actions: [
          if (alert.canExit) RucDialogAction(alert.exit.isEmpty ? l10n.hallAlertExit : alert.exit, true),
          if (alert.canProceed) RucDialogAction(alert.proceed.isEmpty ? l10n.hallOk : alert.proceed, false),
        ],
      );
      if (exit == true && mounted) {
        _alertQueue.clear();
        Navigator.of(context).pop();
      }
    }
    _alerting = false;
  }

  /// 逐条读须知；有一条不确认就退出本页，返回假。
  Future<bool> _readNotices() async {
    for (final notice in [for (final f in widget.forms) ...f.notices]) {
      final ok = await showRucSheet<bool>(
        context: context,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => HallNoticeSheet(notice: notice),
      );
      if (!mounted) return false;
      if (ok != true) {
        Navigator.of(context).pop();
        return false;
      }
    }
    return true;
  }

  /// 改一栏。用户一开始改，就把「请先完善」的提示条收起：它盖在提交按钮上，问题
  /// 已经标在各栏下面了。
  void _set(HallForm form, String key, Object? value) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final bound = _boundDate(form, key, value);
    // 新值立刻显示（见 HallDraft.set），规则的结果等引擎算完再画。
    _draft.edited
      ..add((form.id, key))
      ..addAll([if (bound.other case (final String otherKey, _)) (form.id, otherKey)]);
    final changes = [
      _draft.set(form, key, bound.value),
      if (bound.other case (final String otherKey, final String otherValue)) _draft.set(form, otherKey, otherValue),
    ];
    setState(() => _fieldProblems.remove(key));
    if (bound.message case final String message) {
      ScaffoldMessenger.of(context).showRucSnackBar(message);
    }
    unawaited(_afterChanges(changes));
  }

  /// 删掉重复表的第 [index] 行。直接删，填过东西的可以撤销，插回原来的位置。
  void _removeRow(HallForm form, FormRepeat repeat, int index) {
    final rows = _rowsOf(form, repeat.key);
    final removed = rows[index];
    _set(form, repeat.key, [...rows]..removeAt(index));
    if (HallDraft.blankRow(repeat, removed)) return;
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showRucSnackBar(
      l10n.hallRowRemoved(index + 1),
      replace: true,
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () {
          if (!mounted) return;
          final now = _rowsOf(form, repeat.key);
          _set(form, repeat.key, [...now]..insert(index.clamp(0, now.length), removed));
        },
      ),
    );
  }

  List<Map<String, Object?>> _rowsOf(HallForm form, String key) => switch (_draft.valueOf(form, key)) {
        final List rows => [for (final r in rows) (r as Map).cast<String, Object?>()],
        _ => const [],
      };

  /// 引擎算完这次改动：画出规则的结果，给出它弹的提示，取它要的数据源。
  Future<void> _afterChanges(List<Future<void>> changes) async {
    await Future.wait(changes);
    if (!mounted) return;
    setState(() {});
    _showMessages();
    await _fetchDataSources();
  }

  /// 一栏时间的值，解析不出为 null。
  DateTime? _dateOf(HallForm form, String key) => switch (_draft.valueOf(form, key)) {
        final String s when s.isNotEmpty => DateTime.parse(s),
        _ => null,
      };

  /// 起止联动，照网页 `startTimeHandle`、`endTimeHandle`（不限天数的那种）：
  /// 改了开始，结束已选且早于它，结束改成开始那天（`moment(开始).format()`）；
  /// 改了结束，早于开始就不收，清空并提示。
  ({Object? value, (String, String)? other, String? message}) _boundDate(HallForm form, String key, Object? value) {
    final field = form.blocks.whereType<HallFormField>().where((f) => f.key == key).firstOrNull;
    final bind = field?.date;
    if (bind == null || bind.bindKey == null || value is! String || value.isEmpty) {
      return (value: value, other: null, message: null);
    }
    final at = DateTime.parse(value);
    final other = _dateOf(form, bind.bindKey!);
    if (other == null) return (value: value, other: null, message: null);
    if (!bind.isEnd && other.isBefore(at)) {
      return (value: value, other: (bind.bindKey!, momentFormat(at.toLocal())), message: null);
    }
    if (bind.isEnd && other.isAfter(at)) {
      return (value: null, other: null, message: L10n.of(context).hallDateEndBeforeStart);
    }
    return (value: value, other: null, message: null);
  }

  /// 流水号被别人先用了：重取发起数据，只把各张表的流水号换成新的，已填的不动。换不成抛
  /// [_SerialRenewFailed]。网页是先存草稿再整张重取，请用户再提交一次。
  Future<void> _renewSerials(L10n l10n) async {
    final HallLaunch fresh;
    try {
      fresh = await ref.read(hallRepositoryProvider).launch(widget.matter, reserveId: widget.launch.reserveId);
    } on SessionExpired {
      rethrow;
    } on Object catch (error) {
      throw _SerialRenewFailed(error);
    }
    final serials = [
      for (final form in widget.forms)
        for (final field in form.blocks.whereType<HallFormField>())
          if (field.kind == FieldKind.serial)
            (
              form: form,
              key: field.key,
              // 提交的这会儿学校换了表，对不上号就不能接着交。
              fresh: fresh.forms.where((f) => f.form is HallForm && (f.form as HallForm).id == form.id).firstOrNull ??
                  (throw _SerialRenewFailed(StateError(l10n.hallSerialFormChanged))),
            ),
    ];
    await Future.wait([for (final s in serials) _draft.set(s.form, s.key, s.fresh.prefill[s.key])]);
  }

  /// 退回上一步。这一步填的照网页先存一下，不检查。
  Future<void> _back() async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final launch = ref.read(hallLaunchProvider((matter: widget.matter, reserveId: widget.launch.reserveId)).notifier);
    final result = await guardSignedIn(context, ref, () async {
      final payload = await _draft.payload();
      // 刚才的改动引出了数据源：等它填回来再存，不存半截的表。
      if (_fetching || _unfetched.isNotEmpty) return;
      await launch.back(payload);
      _done = true;
    });
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (result) {
      case AsyncData() || AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.hallBackFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _submit() async {
    final l10n = L10n.of(context);
    // 传到一半提交，附件不会带上。不替用户在传完之后自动提交：那时人可能已经在改别的。
    if (_uploading.keys.firstOrNull case final String waiting) {
      setState(() => _submittedEarly = true);
      return _reveal(waiting);
    }
    final problems = await _draft.problems(
      missing: l10n.hallRequiredMissing,
      missingInRow: l10n.hallRequiredMissingInRow,
      tooShort: l10n.hallTooShort,
      tooLong: l10n.hallTooLong,
    );
    // 检查排在刚才的改动后面；改动引出的数据源这时已经在取（或没取成），按钮也
    // 随之变了，这一下不再往下走。
    if (!mounted || _fetching || _unfetched.isNotEmpty) return;
    final blocking = [for (final p in problems) if (p.blocking) p];
    final warnings = [for (final p in problems) if (!p.blocking && p.message.isNotEmpty) p.message];
    setState(() {
      // 同一栏多处问题（重复表的几行）只标第一处，一次改一处。
      _fieldProblems = {};
      for (final p in blocking) {
        if (p.key != null) _fieldProblems.putIfAbsent(p.key!, () => p.message);
      }
      _formProblems = [for (final p in blocking) if (p.key == null && p.message.isNotEmpty) p.message];
    });
    if (blocking.isNotEmpty) {
      final problems = blocking;
      final first = problems.map((p) => p.key).nonNulls.where((k) => _anchors[k]?.currentContext != null).firstOrNull;
      if (first != null) await _reveal(first);
      if (!mounted) return;
      unawaited(HapticFeedback.lightImpact());
      ScaffoldMessenger.of(context).showRucSnackBar(_formProblems.firstOrNull ?? l10n.hallFixProblems, replace: true);
      return;
    }

    // 还不是最后一步时，提交只是进入下一步，不必确认；有只提醒的验证仍要给人看。
    final lastStep = widget.launch.lastStep;
    final confirmed = !lastStep && warnings.isEmpty || await showRucConfirm(
      context,
      title: lastStep ? l10n.hallSubmitConfirmTitle : null,
      // 只提醒、不拦的验证（网页的 errorlevel 1）写在确认框里，由用户决定。
      body: [...warnings, if (lastStep) l10n.hallSubmitConfirmBody].join('\n\n'),
      confirm: lastStep ? l10n.hallSubmit : l10n.hallNextStep,
      dismiss: l10n.hallCancel,
    );
    if (!confirmed || !mounted) return;
    await _send();
  }

  /// 把检查过、确认过的这一步交上去，交回结果与照着交的那一份记录。
  ///
  /// 流水号被占用就换号再交，内容用户已经确认过，换个号不是用户要管的事，不再问。换了几次还说
  /// 被占用，就不是巧合，照失败说明。
  Future<(HallSubmitOutcome, HallRecord)> _transmit(L10n l10n) async {
    final launch = ref.read(hallLaunchProvider((matter: widget.matter, reserveId: widget.launch.reserveId)).notifier);
    for (var renewals = 0;; renewals++) {
      final payload = await _draft.payload();
      // 照交上去的这一份记：交上以后本页随结果换掉。
      final record = recordOf(_draft, matter: widget.matter.id, at: DateTime.now());
      try {
        return (await launch.submit(payload), record);
      } on HallFieldErrors catch (errors) {
        if (!errors.serialUsed || renewals >= 3) rethrow;
      }
      await _renewSerials(l10n);
    }
  }

  /// 发出去，按结果收尾。换号、登录后重发都还是同一次提交：按钮一直转着，也一直不让离开。
  Future<void> _send() async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result = await guardSignedIn(context, ref, () => _transmit(l10n));
    if (!mounted) return;
    setState(() => _submitting = false);

    switch (result) {
      // 换成了下一步（或说明下一步没取到）：本页随之换掉。
      case AsyncData(value: (HallSubmitOutcome.nextStep, _)):
        _done = true;
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncData(value: (HallSubmitOutcome.done, final record)):
        // 已经交上去了，记不下不能说提交失败：不等它，出错交给 Zone 的错误处理报出来。
        unawaited(ref.read(hallHistoryProvider).record(record));
        _done = true;
        // 学校写了要看的话（去哪取、带什么）才停下来给人读；没有就不多一次点击。
        if (widget.launch.successText.isEmpty) {
          final messenger = ScaffoldMessenger.of(context);
          Navigator.of(context).pop();
          messenger.showRucSnackBar(l10n.hallSubmitDone, replace: true);
          return;
        }
        await showRucNotice(
          context,
          title: l10n.hallSubmitDone,
          body: widget.launch.successText,
          close: l10n.actionGotIt,
        );
        if (mounted) Navigator.of(context).pop();
      case AsyncError(error: final HallFieldErrors errors):
        setState(() => _formProblems = errors.texts.isEmpty ? [errors.message] : errors.texts);
        await showRucNotice(context,
            title: l10n.hallSubmitFailedTitle, body: errors.toString(), close: l10n.actionClose);
      // 服务端明确拒绝（要支付、要选外部人员、名额已满……）：原话示人，并给网页
      // 办理的入口，那几种情形网页有自己的后续步骤。
      case AsyncError(error: final ReserveRejected rejected):
        final web = await showRucConfirm(
          context,
          title: l10n.hallApplyWebTitle,
          body: l10n.hallSubmitFailed(errorReason(l10n, rejected)),
          confirm: l10n.hallApplyWeb,
          dismiss: l10n.hallCancel,
        );
        if (web && mounted) {
          await openInApp(context, widget.launch.entry, widget.launch.name, refresh: [hallApplicationsProvider]);
        }
      case AsyncError(error: _SerialRenewFailed(:final cause)):
        await showRucNotice(context,
            title: l10n.hallSubmitFailedTitle,
            body: l10n.hallSerialRenewFailed(errorReason(l10n, cause)),
            close: l10n.actionClose);
      case AsyncError(:final error) when outcomeUnknown(error):
        await showOutcomeUnknown(
          context,
          place: l10n.hallApplications,
          onCheck: () => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => AppPages.applications(const HallApplicationsPage()))),
        );
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.hallSubmitFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    if (_engineFailure case final Object failure) return _Unsupported(matter: widget.matter, failure: failure);
    // 规则碰到了替身之外的东西：照网页算不出一样的结果，整个事项交给网页。
    final broken = _draft.violations.isNotEmpty;
    // 原因不给用户看（那是实现细节），写进系统日志，排查时 `adb logcat -s flutter`。
    if (broken && !_loggedViolations) {
      _loggedViolations = true;
      debugPrint('办事大厅 ${widget.launch.appId} 转网页：规则违规 ${_draft.violations}');
    }

    return RucSwitcher(
      child: broken
          ? _Unsupported(key: const ValueKey(#web), matter: widget.matter)
          : PopScope(
              key: const ValueKey(#form),
              // 提交到一半离开，就不知道交没交上。
              canPop: !_submitting,
              onPopInvokedWithResult: (didPop, _) {
                // 正在淡出、已经交给网页的，不存。
                if (didPop && _draft.violations.isEmpty) _leave();
              },
              child: _page(context, l10n),
            ),
    );
  }

  Widget _page(BuildContext context, L10n l10n) {
    final t = context.type;
    final c = context.colors;
    final submitText = widget.launch.submitText.isEmpty ? l10n.hallSubmit : widget.launch.submitText;
    return RucPage(
      title: widget.launch.name,
      longTitle: true,
      padding: const EdgeInsets.only(bottom: Gap.xl),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      bottomBar: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RucMaybe(
            child: switch (_fetchError) {
              final Object error => Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, 0),
                  child:
                      Text(l10n.hallDataSourceFailed(errorReason(l10n, error)), style: t.body.copyWith(color: c.brand)),
                ),
              null => null,
            },
          ),
          FormHint(
            _submittedEarly ? l10n.hallUploading : null,
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
            child: Row(
              children: [
                if (widget.launch.step > 0) ...[
                  Expanded(
                    child: RucButton(
                      label: l10n.hallPrevStep,
                      onPressed: _submitting || _fetching ? null : _back,
                    ),
                  ),
                  const SizedBox(width: Gap.s),
                ],
                Expanded(
                  flex: 2,
                  child: RucButton(
                    label: _unfetched.isNotEmpty
                        ? l10n.hallDataSourceRetry
                        : widget.launch.lastStep
                            ? submitText
                            : l10n.hallNextStep,
                    primary: true,
                    busy: _submitting || _fetching,
                    onPressed: _unfetched.isEmpty ? _submit : _fetchDataSources,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      children: [
        if (widget.launch.stepNames.length > 1) _Steps(launch: widget.launch),
        RucMaybe(
          child: !_restored
              ? null
              : Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
                  child: Text(l10n.hallDraftRestored, style: t.rowMeta),
                ),
        ),
        RucMaybe(
          child: _formProblems.isEmpty
              ? null
              : Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
                  child: Text(_formProblems.join('\n'), style: t.body.copyWith(color: c.brand)),
                ),
        ),
        // 选了一项，规则会让几栏出现或消失：在原位展开、收起。
        RucColumnChanges(children: [for (final form in widget.forms) ..._form(form)]),
      ],
    );
  }

  /// 一张表：说明、连着的栏合成一块白底，重复表单独一块。每一项的 key 是它在表里排第几，
  /// 与眼下显示着哪几栏无关。
  List<Widget> _form(HallForm form) {
    final t = context.type;
    final out = <Widget>[
      if (widget.forms.length > 1)
        Padding(
          key: ValueKey((form.id, #name)),
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
          child: Text(form.name, style: t.label),
        ),
    ];
    var run = <(int, Widget)>[];
    void flush(int before) {
      for (final (i, (at, w)) in run.indexed) {
        out.add(RucGroupedItem(key: ValueKey((form.id, at)), first: i == 0, last: i == run.length - 1, child: w));
      }
      if (run.isNotEmpty) out.add(SizedBox(key: ValueKey((form.id, #gap, before)), height: Gap.m));
      run = [];
    }

    // 收起的途中还在的那一栏，改动不再作数。
    void set(String key, Object? value) {
      if (_draft.visible(form, key)) _set(form, key, value);
    }

    for (final (at, block) in form.blocks.indexed) {
      switch (block) {
        case FormNote(blocks: final note, :final key):
          if (key != null && !_draft.visible(form, key)) continue;
          flush(at);
          out.add(Padding(
            key: ValueKey((form.id, at)),
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
            child: GuideView(blocks: note, card: false, style: t.rowMeta),
          ));
        case HallFormField():
          if (!_draft.visible(form, block.key)) continue;
          run.add((
            at,
            _FieldRow(
              key: _anchors.putIfAbsent(block.key, GlobalKey.new),
              field: block.copyWith(
                access: _draft.readonly(form, block.key) ? FieldAccess.readonly : null,
                options: _draft.optionsOf(form, block.key),
                placeholder: _draft.placeholderOf(form, block.key),
              ),
              required: _draft.required(form, block.key),
              value: _draft.valueOf(form, block.key),
              problem: _fieldProblems[block.key],
              onChanged: (v) => set(block.key, v),
              onUploading: (started) => _onUploading(block.key, started),
              searchPeople: (keyword) =>
                  ref.read(hallRepositoryProvider).searchPeople(widget.launch, form, block.key, keyword),
              earliest: switch (block.date) {
                DatePick(isEnd: true, :final String bindKey) => _dateOf(form, bindKey),
                _ => null,
              },
            ),
          ));
        case FormRepeat():
          if (!_draft.visible(form, block.key)) continue;
          flush(at);
          out.add(KeyedSubtree(
            key: ValueKey((form.id, at)),
            child: _RepeatEditor(
              key: _anchors.putIfAbsent(block.key, GlobalKey.new),
              repeat: block,
              rows: _rowsOf(form, block.key),
              problem: _fieldProblems[block.key],
              onChanged: (rows) => set(block.key, rows),
              onRemove: (index) => _removeRow(form, block, index),
              onUploading: (started) => _onUploading(block.key, started),
              searchPeople: (column) => (keyword) =>
                  ref.read(hallRepositoryProvider).searchPeople(widget.launch, form, column, keyword),
            ),
          ));
      }
    }
    flush(form.blocks.length);
    return out;
  }
}

/// 一栏：标题（必填带星号）在上，填写处在下，问题在最下面。
class _FieldRow extends StatelessWidget {
  const _FieldRow({
    super.key,
    required this.field,
    required this.required,
    required this.value,
    required this.problem,
    required this.onChanged,
    required this.onUploading,
    this.searchPeople,
    this.earliest,
  });

  final HallFormField field;
  final bool required;
  final Object? value;
  final String? problem;
  final ValueChanged<Object?> onChanged;

  /// 附件开始传（真）、传完了（假）；别的栏用不到。
  final ValueChanged<bool> onUploading;

  /// 人员搜索栏怎么搜；别的栏用不到。
  final HallPeopleSearch? searchPeople;

  /// 联动里的结束时间最早能选哪天；别的栏用不到。
  final DateTime? earliest;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final editable = field.access != FieldAccess.readonly;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s + 2, Gap.l, Gap.s + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (field.label case final String label)
            Text.rich(
              TextSpan(children: [
                TextSpan(text: label),
                if (required && editable) TextSpan(text: ' *', style: TextStyle(color: c.brand)),
              ]),
              style: t.rowMeta,
            ),
          const SizedBox(height: Gap.xs),
          RucSwitcher(
            child: KeyedSubtree(
              key: ValueKey(editable),
              child: editable
                  ? _Editor(
                      field: field,
                      value: value,
                      onChanged: onChanged,
                      onUploading: onUploading,
                      searchPeople: searchPeople,
                      earliest: earliest,
                    )
                  : _ReadOnly(field: field, value: value),
            ),
          ),
          RucMaybe(
            child: switch (problem) {
              final String message => Container(
                  width: double.infinity,
                  padding: const EdgeInsets.only(top: Gap.xs),
                  child: Text(message, style: t.rowMeta.copyWith(color: c.brand)),
                ),
              null => null,
            },
          ),
        ],
      ),
    );
  }
}

class _ReadOnly extends StatelessWidget {
  const _ReadOnly({required this.field, required this.value});

  final HallFormField field;
  final Object? value;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    String? text;
    try {
      text = formValueText(field, value, images: l10n.hallImagesCount);
    } on FormatException catch (error) {
      text = errorReason(l10n, error);
    }
    final fallback = field.kind == FieldKind.serial ? l10n.hallSerialPending : '—';
    // 规则算出来、取回来的值换了：旧的淡出、新的淡入。
    return RucSwitcher(
      fast: true,
      alignment: Alignment.topLeft,
      child: Text(
        text ?? fallback,
        key: ValueKey(text),
        style: t.body.copyWith(color: text == null ? c.textTertiary : c.textSecondary),
      ),
    );
  }
}

/// 按栏的种类给填写方式。
class _Editor extends StatelessWidget {
  const _Editor({
    required this.field,
    required this.value,
    required this.onChanged,
    required this.onUploading,
    this.searchPeople,
    this.earliest,
  });

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;
  final ValueChanged<bool> onUploading;
  final HallPeopleSearch? searchPeople;
  final DateTime? earliest;

  @override
  Widget build(BuildContext context) => switch (field.kind) {
        FieldKind.text || FieldKind.number || FieldKind.multiline || FieldKind.user =>
          _TextEditor(field: field, value: value, onChanged: onChanged),
        FieldKind.radio => _Choices(field: field, picked: _pickedValues(value), multiple: false, onChanged: onChanged),
        FieldKind.checkbox => _Choices(field: field, picked: _pickedValues(value), multiple: true, onChanged: onChanged),
        FieldKind.select => _SelectEditor(field: field, value: value, onChanged: onChanged),
        FieldKind.date => HallDateEditor(field: field, value: value, onChanged: onChanged, earliest: earliest),
        FieldKind.files || FieldKind.images => _FilesEditor(field: field, value: value, onChanged: onChanged, onUploading: onUploading),
        FieldKind.person => HallPersonEditor(
            field: field,
            value: value,
            // 重复表里的人员搜索被拦着（见 HallForm.fillBlockers），能走到这里的都是
            // 顶层的栏，填写页总会给。
            search: searchPeople ?? (throw StateError('${field.key} 没有搜索方式')),
            onChanged: onChanged,
          ),
        FieldKind.region => HallRegionEditor(field: field, value: value, onChanged: onChanged),
        FieldKind.country => HallCountryEditor(field: field, value: value, onChanged: onChanged),
        FieldKind.serial || FieldKind.quote || FieldKind.count =>
          throw StateError('${field.kind} 不该在这里填，见 HallForm.fillBlockers'),
      };
}

/// 已选的选项 value。单选是一个对象，复选、下拉 V2 是数组。
Set<String> _pickedValues(Object? value) => {
      for (final item in value is List ? value : [value])
        if (item is Map && '${item['value'] ?? ''}'.isNotEmpty) '${item['value']}',
    };

Map<String, String> _optionValue(FieldOption o) => {'name': o.name, 'value': o.value};

class _TextEditor extends StatefulWidget {
  const _TextEditor({required this.field, required this.value, required this.onChanged});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  @override
  State<_TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<_TextEditor> {
  late final _controller = TextEditingController(text: widget.value == null ? '' : '${widget.value}');

  @override
  void didUpdateWidget(_TextEditor old) {
    super.didUpdateWidget(old);
    // 被规则清空时，输入框跟着清空。
    final text = widget.value == null ? '' : '${widget.value}';
    if (text != _controller.text) _controller.text = text;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final multiline = widget.field.kind == FieldKind.multiline;
    return RucTextField.inline(
      controller: _controller,
      onChanged: widget.onChanged,
      minLines: multiline ? 2 : 1,
      maxLength: widget.field.maxWords,
      maxLines: multiline ? 8 : 1,
      keyboardType: switch ((widget.field.kind, widget.field.userType)) {
        (FieldKind.number, _) => const TextInputType.numberWithOptions(decimal: true),
        (FieldKind.multiline, _) => TextInputType.multiline,
        (FieldKind.user, 'mobile') => TextInputType.phone,
        (FieldKind.text, _) when widget.field.phone => TextInputType.phone,
        (FieldKind.user, 'email') => TextInputType.emailAddress,
        _ => TextInputType.text,
      },
      hint: widget.field.placeholder ?? l10n.hallInput,
    );
  }
}

/// 选项不多，平铺成胶囊直接点；单选再点一次不取消，与网页一致。
class _Choices extends StatelessWidget {
  const _Choices({required this.field, required this.picked, required this.multiple, required this.onChanged});

  final HallFormField field;
  final Set<String> picked;
  final bool multiple;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context) {
    // 只有一个没有名字的选项（545「课程信息勾选」）：网页画成一个方框，这里也
    // 画成勾选框，不画一个空白的胶囊。
    if (multiple && field.options.length == 1 && field.options.single.name.trim().isEmpty) {
      final only = field.options.single;
      final on = picked.contains(only.value);
      return Align(
        alignment: Alignment.centerLeft,
        child: IconButton(
          tooltip: field.label,
          icon: Semantics(checked: on, child: RucTick(on: on, square: true)),
          onPressed: () {
            HapticFeedback.selectionClick();
            onChanged(on ? const <Object?>[] : [_optionValue(only)]);
          },
        ),
      );
    }
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final o in field.options)
          RucChip(
            label: o.name,
            muted: true,
            selected: picked.contains(o.value),
            onPressed: () {
              if (!multiple) return onChanged(_optionValue(o));
              final next = picked.contains(o.value)
                  ? ({...picked}..remove(o.value))
                  : {...picked, o.value};
              onChanged([
                for (final x in field.options)
                  if (next.contains(x.value)) _optionValue(x),
              ]);
            },
          ),
      ],
    );
  }
}

/// 下拉：一行显示已选，点开从底部选。下拉（`dSelect`）的值是一个选项对象，
/// 下拉 V2 是选项对象的数组。
class _SelectEditor extends StatelessWidget {
  const _SelectEditor({required this.field, required this.value, required this.onChanged});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  bool get _asList => field.listValued;

  Future<void> _pick(BuildContext context) async {
    final picked = await showRucSheet<Set<String>>(
      context: context,
      builder: (_) => _OptionSheet(field: field, picked: _pickedValues(value)),
    );
    if (picked == null) return;
    final chosen = [for (final o in field.options) if (picked.contains(o.value)) _optionValue(o)];
    onChanged(_asList ? chosen : (chosen.firstOrNull ?? const <String, String>{}));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final names = [for (final o in field.options) if (_pickedValues(value).contains(o.value)) o.name];
    return InkWell(
      onTap: () => _pick(context),
      child: Row(
        children: [
          Expanded(
            child: PickedText(
              text: names.isEmpty ? null : names.join('、'),
              hint: field.placeholder ?? l10n.hallChoose,
            ),
          ),
          Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
        ],
      ),
    );
  }
}

class _OptionSheet extends StatefulWidget {
  const _OptionSheet({required this.field, required this.picked});

  final HallFormField field;
  final Set<String> picked;

  @override
  State<_OptionSheet> createState() => _OptionSheetState();
}

class _OptionSheetState extends State<_OptionSheet> {
  late final Set<String> _picked = {...widget.picked};

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final multiple = widget.field.multiple;
    final options = widget.field.options;
    return RucSheetFrame(
      title: widget.field.label ?? l10n.hallChoose,
      // 单选点了即选中、即关闭；多选才要「完成」。
      action: multiple
          ? RucButton(
              label: l10n.actionDone,
              primary: true,
              onPressed: () => Navigator.of(context).pop(_picked),
            )
          : null,
      body: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.m),
        itemCount: options.length,
        itemBuilder: (context, i) {
          final o = options[i];
          return RucSheetGroupItem(
            first: i == 0,
            last: i == options.length - 1,
            child: RucSheetOption(
              label: o.name,
              selected: _picked.contains(o.value),
              onTap: () {
                HapticFeedback.selectionClick();
                if (!multiple) return Navigator.of(context).pop({o.value});
                if (_picked.contains(o.value)) {
                  setState(() => _picked.remove(o.value));
                } else if (widget.field.maxPicks case final int max when _picked.length >= max) {
                  // 选满了：不加，轻震一下提示。
                  HapticFeedback.heavyImpact();
                } else {
                  setState(() => _picked.add(o.value));
                }
              },
            ),
          );
        },
      ),
    );
  }
}

/// 重复表：一行一块，行首是第几行与删除，末尾「添加一行」。
class _RepeatEditor extends StatefulWidget {
  const _RepeatEditor({
    super.key,
    required this.repeat,
    required this.rows,
    required this.problem,
    required this.onChanged,
    required this.onRemove,
    required this.onUploading,
    required this.searchPeople,
  });

  final FormRepeat repeat;
  final List<Map<String, Object?>> rows;
  final String? problem;
  final ValueChanged<List<Map<String, Object?>>> onChanged;

  /// 删掉第几行（从 0 起）。
  final ValueChanged<int> onRemove;
  final ValueChanged<bool> onUploading;

  /// 某一列的人员搜索怎么搜（网页按列的键搜，与顶层的栏一样）。
  final HallPeopleSearch Function(String key) searchPeople;

  @override
  State<_RepeatEditor> createState() => _RepeatEditorState();
}

class _RepeatEditorState extends State<_RepeatEditor> {
  late final _ids = RowIds(widget.rows.length);

  /// 刚点了删除的是第几行。
  int? _removing;

  @override
  void initState() {
    super.initState();
    // 先建好：等到有一行变了再建，就数不到原来有几行了。
    _ids;
  }

  @override
  void didUpdateWidget(_RepeatEditor old) {
    super.didUpdateWidget(old);
    _ids.update(old.rows, widget.rows, removed: _removing);
    _removing = null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final repeat = widget.repeat;
    final rows = widget.rows;
    // 表只读只是不能增删行；各列能不能改看列自己的权限。网页 `isShowAddButton`
    // 只拿表的只读管增删按钮，545「课程信息」表只读而「课程信息勾选」列可勾。
    final editable = repeat.access != FieldAccess.readonly;

    // 按编号找是第几行：正在收起的那一行已经不在表里，它的改动不作数。
    void update(int id, String key, Object? value) {
      final index = _ids.indexOf(id);
      if (index < 0) return;
      final next = [for (final r in widget.rows) {...r}];
      next[index][key] = value;
      widget.onChanged(next);
    }

    void remove(int id) {
      final index = _ids.indexOf(id);
      if (index < 0) return;
      _removing = index;
      widget.onRemove(index);
    }

    // 到了最少行数就不能再删，与网页一样。
    final canDelete = editable && repeat.canDelete && rows.length > (repeat.minRows ?? 0);

    Widget rowCard(int i, Map<String, Object?> row, int id) => Padding(
          key: ValueKey(id),
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
          child: Container(
            padding: const EdgeInsets.only(bottom: Gap.s),
            decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.xs, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: RucSwitcher(
                          fast: true,
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            key: ValueKey(i),
                            width: double.infinity,
                            child: Text(l10n.hallRepeatRow(i + 1), style: t.label),
                          ),
                        ),
                      ),
                      RucSwitcher(
                        fast: true,
                        resize: true,
                        child: canDelete
                            ? IconButton(
                                key: const ValueKey(true),
                                tooltip: l10n.hallRemoveRow,
                                icon: Icon(Icons.remove_circle_outline_rounded, size: 20, color: c.textTertiary),
                                onPressed: () => remove(id),
                              )
                            : const SizedBox.shrink(key: ValueKey(false)),
                      ),
                    ],
                  ),
                ),
                for (final column in repeat.columns)
                  _FieldRow(
                    field: column,
                    required: column.access == FieldAccess.required,
                    value: row[column.key],
                    problem: null,
                    onChanged: (v) => update(id, column.key, v),
                    onUploading: widget.onUploading,
                    searchPeople: widget.searchPeople(column.key),
                  ),
              ],
            ),
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (repeat.label case final String label)
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
            child: Text(label, style: t.label),
          ),
        RucColumnChanges(children: [for (final (i, row) in rows.indexed) rowCard(i, row, _ids[i])]),
        if (editable && repeat.canAdd)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucButton(
              label: l10n.hallAddRow,
              icon: Icons.add_rounded,
              // 满了就不能再加，与网页的 `maxline` 一样。
              onPressed: rows.length >= (repeat.maxRows ?? double.infinity)
                  ? null
                  : () => widget.onChanged([...rows, {...repeat.blankRow}]),
            ),
          ),
        RucMaybe(
          child: switch (widget.problem) {
            final String message => Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, 0),
                child: Text(message, style: t.rowMeta.copyWith(color: c.brand)),
              ),
            null => null,
          },
        ),
        const SizedBox(height: Gap.m),
      ],
    );
  }
}

/// 打开表单时的须知：读完（有倒计时的等倒计时走完）、勾选确认，才能继续。
class HallNoticeSheet extends StatefulWidget {
  const HallNoticeSheet({super.key, required this.notice});

  final FormNotice notice;

  @override
  State<HallNoticeSheet> createState() => HallNoticeSheetState();
}

class HallNoticeSheetState extends State<HallNoticeSheet> {
  late int _left = widget.notice.countdown;
  bool _agreed = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (_left > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() => _left--);
        if (_left <= 0) timer.cancel();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final n = widget.notice;
    return RucSheetFrame(
      title: n.title,
      // 拖不走、点外面也不关（须知要读完才算数），所以标题行留一个文字动作：不同意就从
      // 这里退出。
      trailing: (label: l10n.hallCancel, onTap: () => Navigator.of(context).pop(false)),
      action: RucButton(
        label: _left > 0 ? l10n.hallNoticeWait(_left) : l10n.hallNoticeContinue,
        primary: true,
        onPressed: _left > 0 || (n.confirm.isNotEmpty && !_agreed) ? null : () => Navigator.of(context).pop(true),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.s),
          child: Text(n.content, style: t.body),
        ),
        if (n.confirm.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Gap.l),
            child: RucSheetGroup(children: [
              RucSheetOption(
                label: n.confirm,
                selected: _agreed,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _agreed = !_agreed);
                },
              ),
            ]),
          ),
      ],
    );
  }
}

/// 附件：已传的一行一个（文件名、删除），末尾「添加附件」。选好就传，传完才进值。
class _FilesEditor extends ConsumerStatefulWidget {
  const _FilesEditor({required this.field, required this.value, required this.onChanged, required this.onUploading});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  /// 见 [_FieldRow.onUploading]。
  final ValueChanged<bool> onUploading;

  @override
  ConsumerState<_FilesEditor> createState() => _FilesEditorState();
}

/// 附件栏与图片栏：两者传的接口、存的值不同（附件存 `{name, url, id}`，图片只存
/// 下载地址），选文件、查限制、列出、删掉的写法一样。
class _FilesEditorState extends ConsumerState<_FilesEditor> {
  /// 正在上传的几个，各带一个编号。
  final _uploading = <({int slot, String name})>[];
  int _nextSlot = 0;

  /// 这一次传上去的，沿用上传时的编号：传完在原位从转圈换成删除，不是收起一行又长出一行。
  final _slots = <Object, int>{};

  static Object _idOf(Object? item) => item is Map ? '${item['url'] ?? item['id'] ?? item['name']}' : '$item';

  bool get _images => widget.field.kind == FieldKind.images;

  /// 图片栏存的只有地址；这一次传上去的，记下文件名好列出来。
  final _imageNames = <String, String>{};

  List<Object?> get _files => [...(widget.value is List ? widget.value as List : const [])];

  String _nameOf(Object? item, int index) => switch (item) {
        final String url => _imageNames[url] ?? L10n.of(context).hallImageN(index + 1),
        final Map m => '${m['name']}',
        _ => throw FormatException('${widget.field.key} 里有一项是 ${item.runtimeType}'),
      };

  Future<void> _add() async {
    final l10n = L10n.of(context);
    final limits = widget.field.files!;
    final messenger = ScaffoldMessenger.of(context);
    final file = await FilePicker.pickFile(
      type: limits.extensions.isEmpty ? (_images ? FileType.image : FileType.any) : FileType.custom,
      allowedExtensions: limits.extensions.isEmpty ? null : limits.extensions,
    );
    final path = file?.path;
    if (file == null || path == null || !mounted) return;
    final size = file.lengthSync() ?? await file.length();
    if (!mounted) return;

    // 先在本地把限制查掉，免得传完了才被服务端拒。
    final extension = file.name.contains('.') ? file.name.split('.').last.toLowerCase() : '';
    final String? refusal = switch (file) {
      _ when limits.maxCount > 0 && _files.length >= limits.maxCount => l10n.hallFileTooMany(limits.maxCount),
      _ when limits.extensions.isNotEmpty && !limits.extensions.contains(extension) => l10n.hallFileType(extension),
      // 读不出大小就交给服务端判断，不在这里拦。
      _ when limits.maxMegabytes > 0 && size != null && size > limits.maxMegabytes * 1024 * 1024 =>
        l10n.hallFileTooLarge(limits.maxMegabytes),
      _ => null,
    };
    if (refusal != null) {
      messenger.showRucSnackBar(refusal);
      return;
    }

    await _upload(path, file.name);
  }

  Future<void> _upload(String path, String name) async {
    final l10n = L10n.of(context);
    // 传完时这一栏可能已经不在了（被规则藏起、所在的行被删掉），照样要告诉表单传完了。
    final report = widget.onUploading;
    final slot = _nextSlot++;
    setState(() => _uploading.add((slot: slot, name: name)));
    report(true);
    final repo = ref.read(hallRepositoryProvider);
    final result = await guardSignedIn<Object>(context, ref,
        () async => _images ? await repo.uploadImage(path, name) : await repo.uploadAttachment(path, name));
    if (mounted) {
      setState(() {
        _uploading.removeWhere((u) => u.slot == slot);
        if (result case AsyncData(:final value)) _slots[_idOf(value)] = slot;
      });
    }
    report(false);
    if (!mounted) return;
    switch (result) {
      case AsyncData(:final value):
        if (value is String) _imageNames[value] = name;
        widget.onChanged([..._files, value]);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.hallFileFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    Widget row(Key key, String name, {VoidCallback? onRemove}) => Padding(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Row(
            children: [
              Icon(_images ? Icons.image_outlined : Icons.description_outlined, size: 18, color: c.textTertiary),
              const SizedBox(width: Gap.s),
              Expanded(child: Text(name, style: t.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
              RucSwitcher(
                fast: true,
                alignment: Alignment.center,
                child: onRemove == null
                    // 与删除钮一样大，换过去时行高不变。
                    ? const SizedBox.square(key: ValueKey(false), dimension: 40, child: Center(child: RucSpinner()))
                    : IconButton(
                        key: const ValueKey(true),
                        tooltip: l10n.hallFileRemove,
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
                        onPressed: onRemove,
                      ),
              ),
            ],
          ),
        );
    final files = _files;
    final keys = distinctKeys([
      for (final f in files) _slots[_idOf(f)] ?? _idOf(f),
      for (final u in _uploading) u.slot,
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucColumnChanges(
          children: [
            for (final (i, f) in files.indexed)
              row(keys[i], _nameOf(f, i), onRemove: () => widget.onChanged([..._files]..removeAt(i))),
            for (final (i, u) in _uploading.indexed) row(keys[files.length + i], u.name),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: RucTextButton(label: l10n.hallFileAdd, onPressed: _add),
        ),
      ],
    );
  }
}

/// 分步骤事项的步骤条：各步名称排成一行，当前这一步突出。
class _Steps extends StatelessWidget {
  const _Steps({required this.launch});

  final HallLaunch launch;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
      child: Text.rich(
        TextSpan(children: [
          for (final (i, name) in launch.stepNames.indexed) ...[
            if (i > 0) TextSpan(text: '  ›  ', style: t.body.copyWith(color: c.textTertiary)),
            TextSpan(
              text: name,
              style: i == launch.step
                  ? t.body.copyWith(color: c.textPrimary, fontWeight: FontWeight.w700)
                  : t.body.copyWith(color: c.textTertiary),
            ),
          ],
        ]),
      ),
    );
  }
}

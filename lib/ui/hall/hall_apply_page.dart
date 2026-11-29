import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/hall.dart';
import '../../systems/hall/engine.dart';
import '../../systems/hall/form.dart';
import '../../systems/hall/form_draft.dart';
import '../../systems/hall/hall.dart';
import '../../systems/reserve/reserve.dart';
import '../async_view.dart';
import '../failure.dart';
import '../browser/browser.dart';
import 'guide_view.dart';
import 'hall_date_field.dart';
import 'hall_person_field.dart';
import 'hall_place_fields.dart';

/// 原生办理一个表单事项：读须知、填表、提交。
///
/// 有认不全的表、分步骤的事项、或者要上传图片、搜索人员这类还没做的栏时，整个
/// 事项交给网页，不出现「一半原生、一半网页」。
class HallApplyPage extends ConsumerWidget {
  const HallApplyPage({super.key, required this.matter, this.reserveId});

  final HallFormMatter matter;

  /// 从预约进来的：预约号。见 [HallLaunch.reserveId]。
  final int? reserveId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = hallLaunchProvider((matter: matter, reserveId: reserveId));
    final value = ref.watch(provider);
    final sources = ref.watch(hallEngineSourcesProvider);
    // 引擎脚本读不出来是打包出了错，不是用户能处理的，照常报错。
    if (sources.hasError) {
      return Scaffold(
        body: RucPage(
          title: matter.name,
          longTitle: true,
          children: [RucFailure(error: sources.error!)],
        ),
      );
    }
    // 取发起数据失败（不是要登录）：除了重试，还给网页办理的入口——这个事项在
    // 网页上未必办不了（实测「电子签章验伪」的发起数据就是空的）。
    if (value.hasError && !value.isLoading && value.error is! SessionExpired) {
      return Scaffold(
        body: _Unsupported(matter: matter, failure: value.error, onRetry: () => ref.invalidate(provider)),
      );
    }
    return Scaffold(
      body: RucAsyncPage(
        title: matter.name,
        longTitle: true,
        value: value,
        onRetry: () => ref.invalidate(provider),
        data: (launch) {
          final blockers = _blockers(launch);
          if (blockers.isNotEmpty) {
            debugPrint('办事大厅 ${matter.id} 转网页：$blockers');
            return _Unsupported(matter: matter);
          }
          // 草稿（见 hallDraftProvider）要等引擎脚本读好才能建。
          if (!sources.hasValue) {
            return RucPage(title: matter.name, longTitle: true, children: [RucMessage.loading()]);
          }
          return _Filling(
            // 换了一步就是另一组表：草稿、引擎、须知都重新来。键要按值相等：列表按
            // 身份比较，放进键里会让每次重建都当成换了表，须知重弹、已填的丢掉。
            key: ValueKey('${launch.step}:${[for (final f in launch.forms) (f.form as HallForm).id].join(',')}'),
            matter: matter,
            launch: launch,
            forms: [for (final f in launch.forms) f.form as HallForm],
          );
        },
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
  const _Unsupported({required this.matter, this.failure, this.onRetry});

  final HallFormMatter matter;

  /// 取发起数据失败时的错误；为 null 是能取到、但原生办不了。
  final Object? failure;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucPage(
      title: matter.name,
      longTitle: true,
      children: [
        if (failure case final Object error) ...[
          RucFailure(error: error, onRetry: onRetry),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucButton(
              label: l10n.hallApplyWeb,
              icon: Icons.north_east_rounded,
              onPressed: () => openInApp(context, matter.entry, matter.name),
            ),
          ),
        ] else
          RucMessage(
            text: l10n.hallApplyUnsupported,
            actionLabel: l10n.hallApplyWeb,
            onAction: () => openInApp(context, matter.entry, matter.name),
          ),
      ],
    );
  }
}

class _Filling extends ConsumerStatefulWidget {
  const _Filling({super.key, required this.matter, required this.launch, required this.forms});

  final HallFormMatter matter;
  final HallLaunch launch;
  final List<HallForm> forms;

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

  @override
  void initState() {
    super.initState();
    // 草稿在状态层，跟着这次发起；这里订着它，页面卸载时订阅自动关掉。
    final slot = ref.listenManual(hallDraftProvider(widget.launch), (_, _) {}).read();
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
      }
      // 规则在加载时弹出的提示，须知读完再给。
      _showMessages();
      await _fetchDataSources();
    });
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
      final result = await AsyncValue.guard(() => repo.dataSource(request, widget.launch));
      if (!mounted) return;
      switch (result) {
        case AsyncData(:final value):
          setState(() => _draft.applyDataSource(request, value));
          _showMessages();
        case AsyncError(:final error):
          enqueue(_draft.takeDataSources());
          setState(() {
            _unfetched.addAll([request, ...queue]);
            _fetchError = error;
            _fetching = false;
          });
          if (error case SessionExpired(:final system)) await signIn(context, ref, system);
          return;
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    }
    setState(() => _fetching = false);
  }

  /// 规则弹出的提示（如「访问国家/地区最多选择3个」），与网页一样以提示条给出。
  void _showMessages() {
    _showAlerts();
    final messages = _draft.takeMessages();
    if (messages.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(messages.join('\n'))));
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
      final exit = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) => AlertDialog(
          backgroundColor: context.colors.surface,
          title: alert.title.isEmpty ? null : Text(alert.title, style: context.type.heading),
          content: SingleChildScrollView(child: Text(alert.content, style: context.type.body)),
          actions: [
            if (alert.canExit)
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(true),
                child: Text(alert.exit.isEmpty ? l10n.hallAlertExit : alert.exit),
              ),
            if (alert.canProceed)
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(false),
                child: Text(alert.proceed.isEmpty ? l10n.hallOk : alert.proceed),
              ),
          ],
        ),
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
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        backgroundColor: context.colors.surface,
        builder: (_) => _NoticeSheet(notice: notice),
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
    setState(() {
      _draft.set(form, key, bound.value);
      if (bound.other case (final String otherKey, final String otherValue)) _draft.set(form, otherKey, otherValue);
      _fieldProblems.remove(key);
    });
    if (bound.message case final String message) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
    _showMessages();
    _fetchDataSources();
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

  /// 流水号被别人先用了：重取发起数据，只把各张表的流水号换成新的，已填的不动，
  /// 请用户再提交一次。网页是先存草稿再整张重取，结果一样。
  Future<void> _renewSerials() async {
    final l10n = L10n.of(context);
    final result = await AsyncValue.guard(() => ref.read(hallRepositoryProvider).launch(widget.matter));
    if (!mounted) return;
    switch (result) {
      case AsyncData(value: final fresh):
        setState(() {
          for (final form in widget.forms) {
            final prefill = fresh.forms.where((f) => (f.form as HallForm).id == form.id).single.prefill;
            for (final field in form.blocks.whereType<HallFormField>()) {
              if (field.kind == FieldKind.serial) _draft.set(form, field.key, prefill[field.key]);
            }
          }
        });
        // 已换了新号，表上其余的都检查过：问一声就直接再发。
        final again = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            backgroundColor: context.colors.surface,
            content: Text(l10n.hallSerialRenewed, style: context.type.body),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.hallCancel)),
              TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(l10n.hallSubmit)),
            ],
          ),
        );
        if (again == true && mounted) await _send();
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.hallSerialRenewFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  /// 退回上一步。这一步填的照网页先存一下，不检查。
  Future<void> _back() async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result =
        await AsyncValue.guard(() => ref.read(hallLaunchProvider((matter: widget.matter, reserveId: widget.launch.reserveId)).notifier).back(_draft.payload()));
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (result) {
      case AsyncData():
        break;
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.hallBackFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _submit() async {
    final l10n = L10n.of(context);
    final problems = _draft.problems(
      missing: l10n.hallRequiredMissing,
      missingInRow: l10n.hallRequiredMissingInRow,
      tooShort: l10n.hallTooShort,
      tooLong: l10n.hallTooLong,
    );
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
      final first = problems.map((p) => p.key).nonNulls.map((k) => _anchors[k]?.currentContext).nonNulls.firstOrNull;
      if (first != null) {
        await Scrollable.ensureVisible(first,
            duration: Motion.of(context, Motion.page), curve: Motion.pageCurve, alignment: 0.2);
      }
      if (!mounted) return;
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(_formProblems.firstOrNull ?? l10n.hallFixProblems)));
      return;
    }

    // 还不是最后一步时，提交只是进入下一步，不必确认；有只提醒的验证仍要给人看。
    final lastStep = widget.launch.lastStep;
    final confirmed = !lastStep && warnings.isEmpty || await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: lastStep ? Text(l10n.hallSubmitConfirmTitle, style: context.type.heading) : null,
        // 只提醒、不拦的验证（网页的 errorlevel 1）写在确认框里，由用户决定。
        content: Text([...warnings, if (lastStep) l10n.hallSubmitConfirmBody].join('\n\n'), style: context.type.body),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.hallCancel)),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(lastStep ? l10n.hallSubmit : l10n.hallNextStep),
          ),
        ],
      ),
    ) == true;
    if (!confirmed || !mounted) return;
    await _send();
  }

  /// 把检查过、确认过的这一步发出去，按结果收尾。
  Future<void> _send() async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result = await AsyncValue.guard(
        () => ref
            .read(hallLaunchProvider((matter: widget.matter, reserveId: widget.launch.reserveId)).notifier)
            .submit(_draft.payload()));
    if (!mounted) return;
    setState(() => _submitting = false);

    switch (result) {
      // 换成了下一步：本页随之换掉，这里不用做事。
      case AsyncData(value: HallSubmitOutcome.nextStep):
        break;
      case AsyncData(value: HallSubmitOutcome.done):
        ref
          ..invalidate(hallApplicationsProvider)
          ..invalidate(hallCountsProvider);
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            backgroundColor: context.colors.surface,
            title: Text(l10n.hallSubmitDone, style: context.type.heading),
            content: widget.launch.successText.isEmpty
                ? null
                : Text(widget.launch.successText, style: context.type.body),
            actions: [TextButton(onPressed: () => Navigator.of(dialog).pop(), child: Text(l10n.hallOk))],
          ),
        );
        if (mounted) Navigator.of(context).pop();
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(error: final HallFieldErrors errors) when errors.serialUsed:
        await _renewSerials();
      case AsyncError(error: final HallFieldErrors errors):
        setState(() => _formProblems = errors.texts.isEmpty ? [errors.message] : errors.texts);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errors.toString())));
      // 服务端明确拒绝（要支付、要选外部人员、名额已满……）：原话示人，并给网页
      // 办理的入口，那几种情形网页有自己的后续步骤。
      case AsyncError(error: final ReserveRejected rejected):
        final web = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            backgroundColor: context.colors.surface,
            content: Text(l10n.hallSubmitFailed(errorReason(l10n, rejected)), style: context.type.body),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.hallCancel)),
              TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(l10n.hallApplyWeb)),
            ],
          ),
        );
        if (web == true && mounted) {
          await openInApp(context, widget.launch.entry, widget.launch.name);
        }
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.hallSubmitFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final submitText = widget.launch.submitText.isEmpty ? l10n.hallSubmit : widget.launch.submitText;
    if (_engineFailure case final Object failure) return _Unsupported(matter: widget.matter, failure: failure);
    // 规则碰到了替身之外的东西：照网页算不出一样的结果，整个事项交给网页。
    if (_draft.violations.isNotEmpty) {
      // 原因不给用户看（那是实现细节），写进系统日志，排查时 `adb logcat -s flutter`。
      if (!_loggedViolations) {
        _loggedViolations = true;
        debugPrint('办事大厅 ${widget.launch.appId} 转网页：规则违规 ${_draft.violations}');
      }
      return _Unsupported(matter: widget.matter);
    }

    return RucPage(
      title: widget.launch.name,
      longTitle: true,
      padding: const EdgeInsets.only(bottom: Gap.xl),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      bottomBar: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_fetchError case final Object error)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, 0),
              child: Text(l10n.hallDataSourceFailed(errorReason(l10n, error)), style: t.body.copyWith(color: c.brand)),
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
        if (_formProblems.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
            child: Text(_formProblems.join('\n'), style: t.body.copyWith(color: c.brand)),
          ),
        for (final form in widget.forms) ..._form(form),
      ],
    );
  }

  /// 一张表：说明、连着的栏合成一块白底，重复表单独一块。
  List<Widget> _form(HallForm form) {
    final t = context.type;
    final out = <Widget>[
      if (widget.forms.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
          child: Text(form.name, style: t.label),
        ),
    ];
    var run = <Widget>[];
    void flush() {
      for (final (i, w) in run.indexed) {
        out.add(RucGroupedItem(first: i == 0, last: i == run.length - 1, child: w));
      }
      if (run.isNotEmpty) out.add(const SizedBox(height: Gap.m));
      run = [];
    }

    for (final block in form.blocks) {
      switch (block) {
        case FormNote(blocks: final note, :final key):
          if (key != null && !_draft.visible(form, key)) continue;
          flush();
          out.add(Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
            child: GuideView(blocks: note, card: false, style: t.rowMeta),
          ));
        case HallFormField():
          if (!_draft.visible(form, block.key)) continue;
          run.add(_FieldRow(
            key: _anchors.putIfAbsent(block.key, GlobalKey.new),
            field: block.copyWith(
              access: _draft.readonly(form, block.key) ? FieldAccess.readonly : null,
              options: _draft.optionsOf(form, block.key),
              placeholder: _draft.placeholderOf(form, block.key),
            ),
            required: _draft.required(form, block.key),
            value: _draft.valueOf(form, block.key),
            problem: _fieldProblems[block.key],
            onChanged: (v) => _set(form, block.key, v),
            searchPeople: (keyword) =>
                ref.read(hallRepositoryProvider).searchPeople(widget.launch, form, block.key, keyword),
            earliest: switch (block.date) {
              DatePick(isEnd: true, :final String bindKey) => _dateOf(form, bindKey),
              _ => null,
            },
          ));
        case FormRepeat():
          if (!_draft.visible(form, block.key)) continue;
          flush();
          out.add(_RepeatEditor(
            key: _anchors.putIfAbsent(block.key, GlobalKey.new),
            repeat: block,
            rows: switch (_draft.valueOf(form, block.key)) {
              final List rows => [for (final r in rows) (r as Map).cast<String, Object?>()],
              _ => const [],
            },
            problem: _fieldProblems[block.key],
            onChanged: (rows) => _set(form, block.key, rows),
            searchPeople: (column) => (keyword) =>
                ref.read(hallRepositoryProvider).searchPeople(widget.launch, form, column, keyword),
          ));
      }
    }
    flush();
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
    this.searchPeople,
    this.earliest,
  });

  final HallFormField field;
  final bool required;
  final Object? value;
  final String? problem;
  final ValueChanged<Object?> onChanged;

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
          editable
              ? _Editor(field: field, value: value, onChanged: onChanged, searchPeople: searchPeople, earliest: earliest)
              : _ReadOnly(field: field, value: value),
          if (problem case final String message) ...[
            const SizedBox(height: Gap.xs),
            Text(message, style: t.rowMeta.copyWith(color: c.brand)),
          ],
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
      text = '$error';
    }
    final fallback = field.kind == FieldKind.serial ? l10n.hallSerialPending : '—';
    return Text(text ?? fallback, style: t.body.copyWith(color: text == null ? c.textTertiary : c.textSecondary));
  }
}

/// 按栏的种类给填写方式。
class _Editor extends StatelessWidget {
  const _Editor({required this.field, required this.value, required this.onChanged, this.searchPeople, this.earliest});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;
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
        FieldKind.files || FieldKind.images => _FilesEditor(field: field, value: value, onChanged: onChanged),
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
    final t = context.type;
    final multiline = widget.field.kind == FieldKind.multiline;
    return TextField(
      controller: _controller,
      onChanged: widget.onChanged,
      style: t.body,
      minLines: multiline ? 2 : 1,
      maxLength: widget.field.maxWords,
      maxLengthEnforcement: MaxLengthEnforcement.enforced,
      buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
      maxLines: multiline ? 8 : 1,
      keyboardType: switch ((widget.field.kind, widget.field.userType)) {
        (FieldKind.number, _) => const TextInputType.numberWithOptions(decimal: true),
        (FieldKind.multiline, _) => TextInputType.multiline,
        (FieldKind.user, 'mobile') => TextInputType.phone,
        (FieldKind.text, _) when widget.field.phone => TextInputType.phone,
        (FieldKind.user, 'email') => TextInputType.emailAddress,
        _ => TextInputType.text,
      },
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: widget.field.placeholder ?? l10n.hallInput,
        hintStyle: t.body.copyWith(color: context.colors.textTertiary),
      ),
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
    final c = context.colors;
    final t = context.type;
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final o in field.options)
          Material(
            color: picked.contains(o.value) ? c.textPrimary : c.surfaceMuted,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                if (!multiple) return onChanged(_optionValue(o));
                final next = picked.contains(o.value) ? ({...picked}..remove(o.value)) : {...picked, o.value};
                onChanged([for (final x in field.options) if (next.contains(x.value)) _optionValue(x)]);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
                child: Text(
                  o.name,
                  style: picked.contains(o.value) ? t.button.copyWith(color: c.surface) : t.rowTitle,
                ),
              ),
            ),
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
      isScrollControlled: true,
      backgroundColor: context.colors.surface,
      builder: (_) => _OptionSheet(field: field, picked: _pickedValues(value)),
    );
    if (picked == null) return;
    final chosen = [for (final o in field.options) if (picked.contains(o.value)) _optionValue(o)];
    onChanged(_asList ? chosen : (chosen.firstOrNull ?? const <String, String>{}));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final names = [for (final o in field.options) if (_pickedValues(value).contains(o.value)) o.name];
    return InkWell(
      onTap: () => _pick(context),
      child: Row(
        children: [
          Expanded(
            child: Text(
              names.isEmpty ? (field.placeholder ?? l10n.hallChoose) : names.join('、'),
              style: t.body.copyWith(color: names.isEmpty ? c.textTertiary : c.textPrimary),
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
    final t = context.type;
    final c = context.colors;
    final multiple = widget.field.multiple;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
              child: Row(
                children: [
                  Expanded(child: Text(widget.field.label ?? l10n.hallChoose, style: t.heading)),
                  if (multiple) RucTextButton(label: l10n.hallOk, onPressed: () => Navigator.of(context).pop(_picked)),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final o in widget.field.options)
                    InkWell(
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
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                        child: Row(
                          children: [
                            Expanded(child: Text(o.name, style: t.rowTitle)),
                            if (_picked.contains(o.value)) Icon(Icons.check_rounded, size: 20, color: c.textPrimary),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 重复表：一行一块，行首是第几行与删除，末尾「添加一行」。
class _RepeatEditor extends StatelessWidget {
  const _RepeatEditor({
    super.key,
    required this.repeat,
    required this.rows,
    required this.problem,
    required this.onChanged,
    required this.searchPeople,
  });

  final FormRepeat repeat;
  final List<Map<String, Object?>> rows;
  final String? problem;
  final ValueChanged<List<Map<String, Object?>>> onChanged;

  /// 某一列的人员搜索怎么搜（网页按列的键搜，与顶层的栏一样）。
  final HallPeopleSearch Function(String key) searchPeople;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final editable = repeat.access != FieldAccess.readonly;

    void update(int index, String key, Object? value) {
      final next = [for (final r in rows) {...r}];
      next[index][key] = value;
      onChanged(next);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (repeat.label case final String label)
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
            child: Text(label, style: t.label),
          ),
        for (final (i, row) in rows.indexed) ...[
          Container(
            margin: const EdgeInsets.symmetric(horizontal: pageInset),
            padding: const EdgeInsets.only(bottom: Gap.s),
            decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.xs, 0),
                  child: Row(
                    children: [
                      Expanded(child: Text(l10n.hallRepeatRow(i + 1), style: t.label)),
                      // 到了最少行数就不能再删，与网页一样。
                      if (editable && repeat.canDelete && rows.length > (repeat.minRows ?? 0))
                        IconButton(
                          tooltip: l10n.hallRemoveRow,
                          icon: Icon(Icons.remove_circle_outline_rounded, size: 20, color: c.textTertiary),
                          onPressed: () => onChanged([...rows]..removeAt(i)),
                        ),
                    ],
                  ),
                ),
                for (final column in repeat.columns)
                  _FieldRow(
                    field: editable ? column : column.copyWith(access: FieldAccess.readonly),
                    required: column.access == FieldAccess.required,
                    value: row[column.key],
                    problem: null,
                    onChanged: (v) => update(i, column.key, v),
                    searchPeople: searchPeople(column.key),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Gap.s),
        ],
        if (editable && repeat.canAdd)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucButton(
              label: l10n.hallAddRow,
              icon: Icons.add_rounded,
              // 满了就不能再加，与网页的 `maxline` 一样。
              onPressed: rows.length >= (repeat.maxRows ?? double.infinity)
                  ? null
                  : () => onChanged([...rows, {...repeat.blankRow}]),
            ),
          ),
        if (problem case final String message)
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, 0),
            child: Text(message, style: t.rowMeta.copyWith(color: c.brand)),
          ),
        const SizedBox(height: Gap.m),
      ],
    );
  }
}

/// 打开表单时的须知：读完（有倒计时的等倒计时走完）、勾选确认，才能继续。
class _NoticeSheet extends StatefulWidget {
  const _NoticeSheet({required this.notice});

  final FormNotice notice;

  @override
  State<_NoticeSheet> createState() => _NoticeSheetState();
}

class _NoticeSheetState extends State<_NoticeSheet> {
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
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text(n.title, style: t.heading)),
                  IconButton(
                    tooltip: l10n.hallCancel,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ],
              ),
              const SizedBox(height: Gap.s),
              Flexible(child: SingleChildScrollView(child: Text(n.content, style: t.body))),
              const SizedBox(height: Gap.m),
              if (n.confirm.isNotEmpty)
                InkWell(
                  onTap: () => setState(() => _agreed = !_agreed),
                  child: Row(
                    children: [
                      Checkbox(value: _agreed, onChanged: (v) => setState(() => _agreed = v ?? false)),
                      Expanded(child: Text(n.confirm, style: t.rowTitle)),
                    ],
                  ),
                ),
              const SizedBox(height: Gap.s),
              RucButton(
                label: _left > 0 ? l10n.hallNoticeWait(_left) : l10n.hallNoticeContinue,
                primary: true,
                onPressed: _left > 0 || (n.confirm.isNotEmpty && !_agreed) ? null : () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 附件：已传的一行一个（文件名、删除），末尾「添加附件」。选好就传，传完才进值。
class _FilesEditor extends ConsumerStatefulWidget {
  const _FilesEditor({required this.field, required this.value, required this.onChanged});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  @override
  ConsumerState<_FilesEditor> createState() => _FilesEditorState();
}

/// 附件栏与图片栏：两者传的接口、存的值不同（附件存 `{name, url, id}`，图片只存
/// 下载地址），选文件、查限制、列出、删掉的写法一样。
class _FilesEditorState extends ConsumerState<_FilesEditor> {
  /// 正在上传的文件名。
  final _uploading = <String>[];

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
      messenger.showSnackBar(SnackBar(content: Text(refusal)));
      return;
    }

    setState(() => _uploading.add(file.name));
    final repo = ref.read(hallRepositoryProvider);
    final result = await AsyncValue.guard<Object>(
        () async => _images ? await repo.uploadImage(path, file.name) : await repo.uploadAttachment(path, file.name));
    if (!mounted) return;
    setState(() => _uploading.remove(file.name));
    switch (result) {
      case AsyncData(:final value):
        if (value is String) _imageNames[value] = file.name;
        widget.onChanged([..._files, value]);
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        messenger.showSnackBar(SnackBar(content: Text(l10n.hallFileFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    Widget row(String name, Widget trailing) => Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Row(
            children: [
              Icon(_images ? Icons.image_outlined : Icons.description_outlined, size: 18, color: c.textTertiary),
              const SizedBox(width: Gap.s),
              Expanded(child: Text(name, style: t.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
              trailing,
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, f) in _files.indexed)
          row(
            _nameOf(f, i),
            IconButton(
              tooltip: l10n.hallFileRemove,
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
              onPressed: () => widget.onChanged([..._files]..removeAt(i)),
            ),
          ),
        for (final name in _uploading)
          row(name, const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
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

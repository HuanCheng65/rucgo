import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../plugins/points.dart';
import '../../state/campus_actions.dart';
import '../../state/today_settings.dart';
import '../../state/visitor.dart';
import '../../systems/visitor/visitor.dart';
import '../async_view.dart';
import '../booking/change_parts.dart';
import '../failure.dart';
import '../school_action.dart';
import 'visitor_page.dart';

/// 填一张访客预约：校区、日期、校门、访客、事由。
///
/// 规则照网页（见 `systems/visitor/visitor.dart`）。提交前确认一次：提交之后访客当天
/// 就凭证件入校，约错了人或日子要去取消。
///
/// - 校区、校门、事由、审批人预填上次提交的；没约过的，校区取设置 › 今天里的。校门、审批人
///   只有一项时直接选上。
/// - 没填完按提交，滚到第一处并标出来，说明写在按钮上方；改动时跟着重新检查。
/// - 填到一半离开，内容留在内存里（[visitorDraftProvider]），下次打开接着填。「再约一次」是
///   另一回事：不读、不存、也不清那一份。
class VisitorFormPage extends ConsumerStatefulWidget {
  const VisitorFormPage({super.key, this.again});

  /// 「再约一次」：照这一条预约填好校区、访客、事由，日期与校门重选。访客的手机号
  /// 与证件号在记录里是打码的，从常用访客里按姓名找回来；找不到就只填姓名。
  final VisitorBooking? again;

  @override
  ConsumerState<VisitorFormPage> createState() => _VisitorFormPageState();
}

/// 一位访客在表单里的样子，输入框各自持有控制器。
class _VisitorDraft {
  final name = TextEditingController();
  final phone = TextEditingController();
  final number = TextEditingController();
  final plate = TextEditingController();
  final unit = TextEditingController();
  IdentityType? type = IdentityType.idCard;
  PlateColor plateColor = PlateColor.blue;

  _VisitorDraft();

  _VisitorDraft.of(VisitorDraftPerson p) {
    name.text = p.name;
    phone.text = p.phone;
    number.text = p.number;
    plate.text = p.plate;
    unit.text = p.unit;
    type = p.type;
    plateColor = p.plateColor;
  }

  VisitorDraftPerson get values => (
        name: name.text,
        phone: phone.text,
        number: number.text,
        plate: plate.text,
        unit: unit.text,
        type: type,
        plateColor: plateColor,
      );

  /// 就是常用访客里的 [v]。
  bool matches(PastVisitor v) => name.text.trim() == v.name && number.text.trim() == v.identityNumber;

  void fill(PastVisitor v) {
    name.text = v.name;
    phone.text = v.phone;
    number.text = v.identityNumber;
    type = v.identityType;
  }

  bool get blank => name.text.trim().isEmpty && phone.text.trim().isEmpty && number.text.trim().isEmpty;

  void dispose() {
    for (final c in [name, phone, number, plate, unit]) {
      c.dispose();
    }
  }

  VisitorEntry entry() => VisitorEntry(
        name: name.text.trim(),
        phone: phone.text.trim(),
        identityType: type!,
        identityNumber: number.text.trim(),
        plate: plate.text.trim().toUpperCase(),
        plateColor: plateColor,
        workUnit: unit.text.trim(),
      );
}

class _VisitorFormPageState extends ConsumerState<VisitorFormPage> {
  VisitorCampus? _campus;

  /// 校门的预填是给哪个校区做的；换了校区重做一次。
  String? _gatesFor;
  bool _approversFilled = false;

  /// 用户动过这张表。只有预填、没动过的，离开时不留草稿。
  bool _touched = false;
  final _days = <DateTime>{};
  final _gates = <String>{};
  final _visitors = [_VisitorDraft()];

  /// 移除了的访客。移除可以撤销，控制器留到离开这一页再释放。
  final _removed = <_VisitorDraft>[];
  String? _purpose;
  final _detail = TextEditingController();
  final _approvers = <String>{};
  bool _submitting = false;

  /// 已经提交成功：离开时不留草稿。
  bool _done = false;

  /// 按过提交、那时还没填对：从这时起标出没填对的几处，改动时跟着重新检查。
  bool _asked = false;

  /// 各栏的键，提交时滚过去。访客按各自的 [_VisitorDraft]，其余按 [_Spot]。
  final _keys = <Object, GlobalKey>{};

  /// 最近一次取到的校区规则。换了校区、新的还没到时表单照它画，只有校门那一栏在等：别的栏
  /// 不看校区，整张换成转圈会丢了正看着的位置。
  CampusRules? _rules;

  /// 眼下画的是不是表单，与第几次画出来。校区清单重取失败时表单会换成错误说明，重试成了再
  /// 回来，那时旧的可能还没淡完：各用各的键。
  bool _formShown = false;
  int _formTurn = 0;

  /// 「再约一次」的访客还等着从常用访客里补全手机号与证件号。
  bool _againPending = false;

  @override
  void initState() {
    super.initState();
    final again = widget.again;
    if (again == null) {
      _prefill();
      return;
    }
    _visitors.first.name.text = again.name;
    _againPending = true;
    if (again.purpose.startsWith('$otherPurpose;')) {
      _purpose = otherPurpose;
      _detail.text = again.purpose.substring(otherPurpose.length + 1);
    } else {
      _purpose = again.purpose;
    }
  }

  /// 上次没填完的；没有就预填上次提交的事由，校门与审批人等清单到了再填。
  void _prefill() {
    if (ref.read(visitorDraftProvider) case final draft?) {
      _touched = true;
      _campus = draft.campus;
      _gatesFor = draft.campus.id;
      _gates.addAll(draft.gates);
      // 隔了一天再回来，过去的日子不能约了。
      _days.addAll(draft.days.where((d) => !d.isBefore(_today)));
      _visitors.removeLast().dispose();
      _visitors.addAll(draft.people.map(_VisitorDraft.of));
      _purpose = draft.purpose;
      _detail.text = draft.detail;
      _approvers.addAll(draft.approvers);
      _approversFilled = draft.approvers.isNotEmpty;
    } else if (ref.read(visitorLastProvider) case final last?) {
      _purpose = last.purpose;
      _detail.text = last.detail;
    }
  }

  /// 没选过校区时的默认：上次的，其次是常在的校区（校区名两边是同一个写法）。
  VisitorCampus _defaultCampus(List<VisitorCampus> list) {
    final last = ref.read(visitorLastProvider)?.campus;
    final home = ref.read(todaySettingsProvider).campus.query;
    return list.where((c) => c.name == widget.again?.campus).firstOrNull ??
        list.where((c) => c.id == last).firstOrNull ??
        list.where((c) => c.name == home).firstOrNull ??
        list.first;
  }

  /// 校门、审批人的清单到了：预填上次的，只有一项的直接选上。清单里已经没有的去掉，否则
  /// 看不见却还选着。
  void _fillChoices(VisitorCampus campus, CampusRules rules, List<VisitorApprover>? approvers) {
    final last = ref.read(visitorLastProvider);
    final gates = {for (final g in rules.gates) g.id};
    if (_gatesFor != campus.id) {
      _gatesFor = campus.id;
      _gates
        ..clear()
        ..addAll([if (last?.campus == campus.id) ...last!.gates]);
      if (gates.length == 1) _gates.addAll(gates);
    }
    _gates.retainAll(gates);
    if (approvers == null) return;
    final people = {for (final a in approvers) a.id};
    if (!_approversFilled) {
      _approversFilled = true;
      _approvers.addAll(people.length == 1 ? people : last?.approvers ?? const {});
    }
    _approvers.retainAll(people);
  }

  void _edit(VoidCallback change) => setState(() {
        _touched = true;
        change();
      });

  /// 离开时：动过的留下，提交了的、清空了的丢掉。「再约一次」不碰那一份。
  void _leave() {
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    if (widget.again != null || _done || !_touched || _campus == null) return;
    final draft = ref.read(visitorDraftProvider.notifier);
    if (_days.isEmpty && _visitors.every((v) => v.blank)) return draft.clear();
    draft.keep(VisitorDraft(
      campus: _campus!,
      days: {..._days},
      gates: {..._gates},
      people: [for (final v in _visitors) v.values],
      purpose: _purpose,
      detail: _detail.text,
      approvers: {..._approvers},
    ));
    messenger.showRucSnackBar(L10n.of(context).unsavedContent);
  }

  /// 移除一位访客。直接移除，填过的可以撤销。
  void _remove(_VisitorDraft visitor) {
    final index = _visitors.indexOf(visitor);
    _edit(() {
      _visitors.removeAt(index);
      _removed.add(visitor);
      // 至少留一位的空位可填。
      if (_visitors.isEmpty) _visitors.add(_VisitorDraft());
    });
    if (visitor.blank) return;
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showRucSnackBar(
      l10n.visitorRemoved,
      replace: true,
      action: SnackBarAction(
        label: l10n.actionUndo,
        onPressed: () {
          if (!mounted) return;
          _edit(() {
            _removed.remove(visitor);
            // 顶替它的那个空位不再需要。
            if (_visitors.length == 1 && _visitors.single.blank) _removed.add(_visitors.removeLast());
            _visitors.insert(index.clamp(0, _visitors.length), visitor);
          });
        },
      ),
    );
  }

  /// 点一位常用访客：没加的加上，加过的移除。
  void _togglePast(PastVisitor v) {
    final added = _visitors.where((d) => d.matches(v)).firstOrNull;
    if (added != null) return _remove(added);
    _edit(() {
      final slot = _visitors.where((d) => d.blank).firstOrNull;
      if (slot != null) {
        slot.fill(v);
      } else {
        _visitors.add(_VisitorDraft()..fill(v));
      }
    });
  }

  void _fillAgain(List<PastVisitor> past) {
    if (!_againPending) return;
    _againPending = false;
    final match = past.where((v) => v.name == widget.again!.name).firstOrNull;
    if (match != null) setState(() => _visitors.first.fill(match));
  }

  @override
  void dispose() {
    for (final v in [..._visitors, ..._removed]) {
      v.dispose();
    }
    _detail.dispose();
    super.dispose();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// 按网页的规则检查，照页面从上到下列出不对的几处，每处一句。
  ///
  /// [waiting] 是这个校区的校门还没取到，见 [_rules]：之前选的不作数。
  List<({Object at, String text})> _check(L10n l10n, CampusRules rules, List<String> purposes,
      {required bool waiting}) {
    String? visitor(_VisitorDraft v, int n) {
      if (!RegExp(r'''^[^'/:*?"<>\\|]{1,32}$''').hasMatch(v.name.text.trim())) return l10n.visitorNeedName(n);
      if (!RegExp(r'^1\d{10}$').hasMatch(v.phone.text.trim())) return l10n.visitorNeedPhone(n);
      if (v.type == null) return l10n.visitorNeedIdType(n);
      final id = v.number.text.trim();
      if (!RegExp(r'^[0-9A-Za-z]{1,20}$').hasMatch(id)) return l10n.visitorNeedIdNumber(n);
      if (v.type == IdentityType.idCard && !RegExp(r'^\d{17}[\dXx]$').hasMatch(id)) return l10n.visitorBadIdCard(n);
      final plate = v.plate.text.trim();
      if (plate.isNotEmpty && !RegExp(r'''^[^'/:*?"<>\\|]{1,16}$''').hasMatch(plate)) return l10n.visitorBadPlate(n);
      return null;
    }

    String? purpose() {
      // 预填的事由已不在清单里（学校改过清单）时，同没选一样。
      if (_purpose == null || !(_purpose == otherPurpose || purposes.contains(_purpose))) {
        return l10n.visitorNeedPurpose;
      }
      if (_purpose != otherPurpose) return null;
      final detail = _detail.text.trim();
      if (detail.isEmpty) return l10n.visitorNeedPurposeDetail;
      return RegExp(r'''^[^'/:*?"<>\\|]*$''').hasMatch(detail) ? null : l10n.visitorBadPurposeDetail;
    }

    return [
      if (_days.isEmpty) (at: _Spot.days, text: l10n.visitorNeedDay),
      if (waiting || _gates.isEmpty) (at: _Spot.gates, text: l10n.visitorNeedGate),
      for (final (i, v) in _visitors.indexed)
        if (visitor(v, i + 1) case final text?) (at: v, text: text),
      if (purpose() case final text?) (at: _Spot.purpose, text: text),
      if (rules.needsApprover && _approvers.isEmpty) (at: _Spot.approvers, text: l10n.visitorNeedApprover),
    ];
  }

  Future<void> _submit(CampusRules rules, List<VisitorApprover> approvers, List<String> purposes,
      {required bool waiting}) async {
    final l10n = L10n.of(context);
    final problems = _check(l10n, rules, purposes, waiting: waiting);
    setState(() => _asked = problems.isNotEmpty);
    if (problems.isNotEmpty) {
      FocusScope.of(context).unfocus();
      final target = _keys[problems.first.at]?.currentContext;
      if (target != null) {
        unawaited(Scrollable.ensureVisible(target,
            alignment: 0.1, duration: Motion.of(context, Motion.page), curve: Motion.pageCurve));
      }
      return;
    }

    final campus = _campus!;
    final days = _days.toList()..sort();
    final visitors = [for (final v in _visitors) v.entry()];
    final dayText = days.map((d) => DateFormat.MMMd(l10n.localeName).format(d)).join(l10n.listSeparator);
    final ok = await showRucConfirm(
      context,
      title: l10n.visitorSubmit,
      body: l10n.visitorSubmitBody(
        visitors.map((v) => v.name).join(l10n.listSeparator),
        dayText,
        campus.name,
      ),
      confirm: l10n.visitorSubmit,
      dismiss: l10n.actionCancel,
    );
    if (!ok || !mounted) return;

    await _send(VisitorRequest(
      campus: campus,
      days: days,
      gates: [for (final g in rules.gates) if (_gates.contains(g.id)) g],
      visitors: visitors,
      purpose: _purpose!,
      purposeDetail: _detail.text.trim(),
      approvers: [for (final a in approvers) if (_approvers.contains(a.id)) a],
    ));
  }

  /// 检查过、确认过的，发出去。
  Future<void> _send(VisitorRequest request) async {
    final l10n = L10n.of(context);
    setState(() => _submitting = true);
    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).bookVisitor(request));
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (result) {
      case AsyncData():
        _done = true;
        unawaited(rememberVisitorUsed(ref));
        unawaited(rememberVisitorLast(ref, request));
        if (widget.again == null) ref.read(visitorDraftProvider.notifier).clear();
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showRucSnackBar(l10n.visitorSubmitted);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error) when outcomeUnknown(error):
        await showOutcomeUnknown(
          context,
          place: l10n.visitorTitle,
          onCheck: () => Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => AppPages.visitor(const VisitorPage()))),
        );
      case AsyncError(:final error):
        // 学校的说法原样给出：约不上的原因（同一天已约过、超出天数）只有它知道。
        await showRucNotice(context,
            title: l10n.visitorSubmitFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final campuses = ref.watch(visitorCampusesProvider);
    Widget body() {
      // 登录回来会重取：重取期间接着用手上的，表单不闪没。
      final list = campuses.showsValue ? campuses.requireValue : null;
      final campus = list == null ? null : _campus ??= _defaultCampus(list);
      final rules = campus == null ? null : ref.watch(campusRulesProvider(campus));
      if (rules != null && rules.showsValue) _rules = rules.requireValue;
      final shown = _rules;
      if (list != null && campus != null && rules != null && shown != null) {
        if (!_formShown) {
          _formShown = true;
          _formTurn++;
          _keys.clear();
        }
        return KeyedSubtree(
          key: ValueKey(_formTurn),
          child: _form(context, l10n, list, campus, shown, rules),
        );
      }
      _formShown = false;
      // 还没取到、取不到时也要有页面的框（标题、返回），不能只剩一句「加载失败」。校区与它的
      // 规则接连取，转圈是同一个。
      return RucPage(
        key: const ValueKey(#waiting),
        title: l10n.visitorNew,
        large: false,
        children: [
          RucAsync<Object?>(
            value: rules ?? campuses,
            onRetry: () => campus == null
                ? ref.invalidate(visitorCampusesProvider)
                : ref.invalidate(campusRulesProvider(campus)),
            data: (_) => const SizedBox.shrink(),
          ),
        ],
      );
    }

    return PopScope(
      // 提交到一半离开，就看不到交没交上。
      canPop: !_submitting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: Scaffold(body: RucSwitcher(child: body())),
    );
  }

  Widget _form(BuildContext context, L10n l10n, List<VisitorCampus> campuses, VisitorCampus campus,
      CampusRules rules, AsyncValue<CampusRules> fetched) {
    final t = context.type;
    final c = context.colors;
    final purposes = ref.watch(visitorPurposesProvider);
    final approvers = rules.needsApprover ? ref.watch(visitorApproversProvider) : null;
    final past = ref.watch(pastVisitorsProvider).value ?? const [];
    if (_againPending && ref.watch(pastVisitorsProvider).hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fillAgain(past));
    }

    // [rules] 还是上一个校区的：校门没得选，也就不能提交。
    final waiting = !fetched.showsValue;
    if (!waiting) {
      _fillChoices(campus, rules, approvers != null && approvers.showsValue ? approvers.requireValue : null);
    }
    final gaps = _check(l10n, rules, purposes.value ?? const [], waiting: waiting);
    // 按过提交才标出来。
    final problems = _asked ? gaps : const <({Object at, String text})>[];
    final flagged = {for (final p in problems) p.at};

    /// 一栏的名字；没填对时标红。
    Widget label(String text, [_Spot? spot]) => Padding(
          key: spot == null ? null : _keys.putIfAbsent(spot, GlobalKey.new),
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.m - 2),
          child: AnimatedDefaultTextStyle(
            style: flagged.contains(spot) ? t.label.copyWith(color: c.brand) : t.label,
            duration: Motion.press,
            curve: Motion.pressCurve,
            child: Text(text),
          ),
        );
    Widget chips(List<Widget> children) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: children),
        );
    void toggle<T>(Set<T> set, T value) => _edit(() => set.contains(value) ? set.remove(value) : set.add(value));

    final days = [for (var i = 0; i < rules.days; i++) _today.add(Duration(days: i))];

    return RucPage(
      title: l10n.visitorNew,
      large: false,
      padding: const EdgeInsets.only(bottom: Gap.l),
      bottomBar: Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FormHint(problems.firstOrNull?.text),
            RucButton(
              label: l10n.visitorSubmit,
              primary: true,
              incomplete: gaps.isNotEmpty,
              busy: _submitting,
              onPressed: () =>
                  _submit(rules, approvers?.value ?? const [], purposes.value ?? const [], waiting: waiting),
            ),
          ],
        ),
      ),
      children: [
        label(l10n.visitorCampus),
        chips([
          for (final option in campuses)
            RucChip(
              label: option.name,
              selected: option.id == campus.id,
              // 校门是按校区的，换了校区由 [_fillChoices] 重填。
              onPressed: () {
                if (option.id == campus.id) return;
                _edit(() {
                  _campus = option;
                  _gatesFor = null;
                  _gates.clear();
                });
              },
            ),
        ]),
        label(l10n.visitorDate, _Spot.days),
        chips([
          for (final (i, d) in days.indexed)
            RucChip(
              label: i == 0
                  ? l10n.visitorToday
                  : i == 1
                      ? l10n.visitorTomorrow
                      : DateFormat.MEd(l10n.localeName).format(d),
              selected: _days.contains(d),
              onPressed: () => toggle(_days, d),
            ),
        ]),
        label(l10n.visitorGates, _Spot.gates),
        RucSwitcher(
          resize: true,
          child: SizedBox(
            key: ValueKey(campus.id),
            width: double.infinity,
            child: RucAsync(
              value: fetched,
              resize: true,
              onRetry: () => ref.invalidate(campusRulesProvider(campus)),
              // 与一行选项一样高（字号放大时也是），等的时候下面不沉下去又浮上来。
              loading: chips([
                Stack(
                  alignment: Alignment.center,
                  children: [
                    Visibility(
                      visible: false,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: RucChip(label: '', selected: false, onPressed: () {}),
                    ),
                    const RucSpinner(),
                  ],
                ),
              ]),
              data: (rules) => chips([
                for (final g in rules.gates)
                  RucChip(label: g.name, selected: _gates.contains(g.id), onPressed: () => toggle(_gates, g.id)),
              ]),
            ),
          ),
        ),
        label(l10n.visitorVisitors),
        RucMaybe(
          child: past.isEmpty
              ? null
              : Container(
                  width: double.infinity,
                  padding: const EdgeInsets.only(bottom: Gap.s),
                  child: chips([
                    for (final v in past.take(6))
                      RucChip(
                        label: v.name,
                        selected: _visitors.any((d) => d.matches(v)),
                        onPressed: () => _togglePast(v),
                      ),
                  ]),
                ),
        ),
        RucColumnChanges(
          children: [
            for (final (i, v) in _visitors.indexed)
              Column(
                key: ObjectKey(v),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RucMaybe(
                    child: _visitors.length < 2
                        ? null
                        : Padding(
                            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.xs),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(l10n.visitorNth(i + 1),
                                      style: t.rowMeta.copyWith(color: c.textSecondary)),
                                ),
                                RucTextButton(
                                  label: l10n.visitorRemove,
                                  onPressed: () => _remove(v),
                                ),
                              ],
                            ),
                          ),
                  ),
                  _VisitorFields(
                    key: _keys.putIfAbsent(v, GlobalKey.new),
                    draft: v,
                    flagged: flagged.contains(v),
                    onEdited: () => _edit(() {}),
                    onType: (type) => _edit(() => v.type = type),
                    onPlateColor: (color) => _edit(() => v.plateColor = color),
                  ),
                  const SizedBox(height: Gap.s),
                ],
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Align(
            alignment: Alignment.centerLeft,
            child: RucTextButton(
              label: l10n.visitorAdd,
              onPressed: () => _edit(() => _visitors.add(_VisitorDraft())),
            ),
          ),
        ),
        label(l10n.visitorPurpose, _Spot.purpose),
        RucAsync(
          value: purposes,
          onRetry: () => ref.invalidate(visitorPurposesProvider),
          data: (list) => chips([
            for (final p in [...list, otherPurpose])
              RucChip(
                label: p == otherPurpose ? l10n.visitorOtherPurpose : p,
                selected: _purpose == p,
                onPressed: () => _edit(() => _purpose = p),
              ),
          ]),
        ),
        RucExpand(
          open: _purpose == otherPurpose,
          builder: (_) => _Group(flagged: flagged.contains(_Spot.purpose), children: [
            _Input(
              label: l10n.visitorPurposeDetail,
              controller: _detail,
              hint: l10n.visitorPurposeDetailHint,
              onEdited: () => _edit(() {}),
            ),
          ]),
        ),
        // 要不要审批人看校区：换了校区，整段展开或收起。
        RucMaybe(
          child: approvers == null
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    label(l10n.visitorApprover, _Spot.approvers),
                    RucAsync(
                      value: approvers,
                      onRetry: () => ref.invalidate(visitorApproversProvider),
                      data: (list) => chips([
                        for (final a in list)
                          RucChip(
                            label: a.name,
                            selected: _approvers.contains(a.id),
                            onPressed: () => toggle(_approvers, a.id),
                          ),
                      ]),
                    ),
                  ],
                ),
        ),
        RucMaybe(
          child: rules.notice.isEmpty
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: Gap.l),
                  child: RucGroupedItem(
                    first: true,
                    last: true,
                    child: RucListRow(
                      title: l10n.visitorNotice,
                      trailing: Icon(Icons.chevron_right_rounded, color: c.textTertiary),
                      onTap: () => showRucSheet<void>(
                        context: context,
                        builder: (_) => RucSheetFrame(
                          title: l10n.visitorNotice,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.l),
                              child: Text(rules.notice, style: t.body),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// 表单里访客以外要检查的几栏。
enum _Spot { days, gates, purpose, approvers }

/// 一块成组的输入框，行间发丝线。没填对的标红框，与报修单同一种画法。
class _Group extends StatelessWidget {
  const _Group({required this.children, this.flagged = false});

  final List<Widget> children;
  final bool flagged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        color: c.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.card),
          side: BorderSide(color: flagged ? c.brand : c.surface, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (i, child) in children.indexed) ...[
              if (i > 0) const Divider(indent: Gap.l, endIndent: Gap.l),
              child,
            ],
          ],
        ),
      ),
    );
  }
}

/// 一行输入：名称在左，输入在右。
class _Input extends StatelessWidget {
  const _Input({
    required this.label,
    required this.controller,
    required this.onEdited,
    this.hint,
    this.keyboard = TextInputType.text,
    this.formatters = const [],
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onEdited;
  final String? hint;
  final TextInputType keyboard;
  final List<TextInputFormatter> formatters;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            SizedBox(width: 84, child: Text(label, style: t.rowTitle)),
            Expanded(
              child: RucTextField.inline(
                controller: controller,
                onChanged: (_) => onEdited(),
                keyboardType: keyboard,
                inputFormatters: formatters,
                padding: const EdgeInsets.symmetric(vertical: Gap.m),
                hint: hint,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一位访客的几项：姓名、手机号、证件类型与号码、车牌、来访单位。
class _VisitorFields extends StatelessWidget {
  const _VisitorFields({
    super.key,
    required this.draft,
    required this.flagged,
    required this.onEdited,
    required this.onType,
    required this.onPlateColor,
  });

  final _VisitorDraft draft;
  final bool flagged;
  final VoidCallback onEdited;
  final ValueChanged<IdentityType> onType;
  final ValueChanged<PlateColor> onPlateColor;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    String typeName(IdentityType type) => switch (type) {
          IdentityType.idCard => l10n.visitorIdCard,
          IdentityType.passport => l10n.visitorPassport,
          IdentityType.other => l10n.visitorIdOther,
        };
    return _Group(flagged: flagged, children: [
      _Input(label: l10n.visitorName, controller: draft.name, onEdited: onEdited, hint: l10n.visitorNameHint),
      _Input(
        label: l10n.visitorPhone,
        controller: draft.phone,
        onEdited: onEdited,
        hint: l10n.visitorPhoneHint,
        keyboard: TextInputType.phone,
        formatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
        child: Row(
          children: [
            SizedBox(width: 84, child: Text(l10n.visitorIdType, style: t.rowTitle)),
            Expanded(
              child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: [
                for (final type in IdentityType.values)
                  RucChip(label: typeName(type), selected: draft.type == type, onPressed: () => onType(type)),
              ]),
            ),
          ],
        ),
      ),
      _Input(
        label: l10n.visitorIdNumber,
        controller: draft.number,
        onEdited: onEdited,
        hint: l10n.visitorRequired,
        keyboard: TextInputType.visiblePassword,
        formatters: [LengthLimitingTextInputFormatter(20)],
      ),
      // 有车牌才问颜色：学校要求车牌号存在时颜色必填。
      Column(
        children: [
          _Input(label: l10n.visitorPlate, controller: draft.plate, onEdited: onEdited, hint: l10n.visitorOptional),
          ValueListenableBuilder(
            valueListenable: draft.plate,
            builder: (context, plate, _) => RucExpand(
              open: plate.text.trim().isNotEmpty,
              builder: (_) => Column(
                children: [
                  const Divider(indent: Gap.l, endIndent: Gap.l),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
                    child: Row(
                      children: [
                        SizedBox(width: 84, child: Text(l10n.visitorPlateColor, style: t.rowTitle)),
                        Expanded(
                          child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: [
                            for (final color in PlateColor.values)
                              RucChip(
                                label: switch (color) {
                                  PlateColor.blue => l10n.visitorPlateBlue,
                                  PlateColor.yellow => l10n.visitorPlateYellow,
                                  PlateColor.white => l10n.visitorPlateWhite,
                                  PlateColor.black => l10n.visitorPlateBlack,
                                  PlateColor.green => l10n.visitorPlateGreen,
                                },
                                selected: draft.plateColor == color,
                                onPressed: () => onPlateColor(color),
                              ),
                          ]),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      _Input(label: l10n.visitorUnit, controller: draft.unit, onEdited: onEdited, hint: l10n.visitorOptional),
    ]);
  }
}

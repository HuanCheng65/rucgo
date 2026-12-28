import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../plugins/points.dart';
import '../../state/booking.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import '../browser/browser.dart';
import 'change_parts.dart';
import 'my_reservations_page.dart';
import 'room_timeline.dart';
import 'slot_picker.dart';

/// 约一间房。
///
/// 单独一页而不是一张卡片：这里要做的是一件事——挑时段、确认——而不是扫一眼。
/// 时间轴在这一页从展示物变成控件，直接点它选起止；网页那套「开始时间」「结束
/// 时间」两个下拉，要人先把图翻译成时刻、再从列表里找回来，多绕一圈。
class RoomBookingPage extends ConsumerStatefulWidget {
  const RoomBookingPage({
    super.key,
    required this.room,
    required this.date,
  });

  final Room room;
  final DateTime date;

  @override
  ConsumerState<RoomBookingPage> createState() => _RoomBookingPageState();
}

class _RoomBookingPageState extends ConsumerState<RoomBookingPage> {
  /// 用途清单与「这间房还要填什么」一起取：两者都决定这一页能不能用，分开加载
  /// 会出现按钮已经能按、但用途还没到的空档。
  ///
  /// 只属于这一页，不进共享的缓存：关掉就丢，下次打开重取。
  AsyncValue<_BookingForm> _form = const AsyncLoading();

  TimeRange? _selection;
  UseType? _useType;

  /// 参与人（不含自己），选人的面板与这一页看的是同一份。
  final _people = _People();

  /// 附加字段填好的值，按字段名存。见 [ExtraField]。
  final _extras = <String, String>{};

  /// 正在提交。挡住重复点击——下单是有副作用的，点两下就是两条记录。
  bool _submitting = false;

  /// 按过「预约」、那时还不能约：按钮上方写着还差什么，补上一项就跟着变，补齐了消失。
  bool _asked = false;

  final _slotKey = GlobalKey();
  final _extraKeys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _people.addListener(_onPeople);
    _load();
    // 在别处登录完成后跟着重取。已经取到的不动：下单时登录过期、登录回来，填好的都还在。
    ref.listenManual(signInEpochProvider, (_, _) {
      if (!_form.hasValue) _load();
    });
  }

  @override
  void dispose() {
    _people.dispose();
    super.dispose();
  }

  void _onPeople() => setState(() {});

  Future<void> _load() async {
    setState(() => _form = const AsyncLoading());
    final booking = ref.read(bookingRepositoryProvider);
    final result = await AsyncValue.guard(() async {
      final extra = await booking.extraFields(widget.room);
      // 用途清单各站不同，按这间房所在的站点取。
      final types = await booking.useTypes(widget.room.site);
      return _BookingForm(useTypes: types, extraFields: extra);
    });

    if (!mounted) return;
    setState(() {
      _form = result;
      if (result case AsyncData(value: final form)) {
        // 每次多半是同一种用途：默认上次用的那种。
        final last = ref.read(lastUseTypesProvider)[widget.room.site.bookBase.host];
        _useType = form.useTypes.where((u) => u.id == last).firstOrNull ?? form.useTypes.firstOrNull;
      }
    });
  }

  /// 这一段能不能约。[SlotPicker] 已经夹在规则以内，只有整段都不够最短时长时才会不行；
  /// 其余几条照样核对，下单前不靠界面保证。
  String? _problemWith(TimeRange range, L10n l10n) {
    final policy = widget.room.policy;
    final length = range.to - range.from;

    if (!widget.room.availability.isFree(range.from, range.to)) {
      return l10n.bookingRangeBlocked;
    }
    if (length < policy.minDuration) {
      return l10n.bookingTooShort(policy.minDuration.inMinutes);
    }
    if (length > policy.maxDuration) {
      return l10n.bookingTooLong(policy.maxDuration.inMinutes);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);

    return PopScope(
      // 下单到一半离开，就不知道约没约上。
      canPop: !_submitting,
      child: Scaffold(
        body: RucAsyncPage(
          title: widget.room.name,
          value: _form,
          onRetry: _load,
          data: (form) => form.extraFields.any((f) => f.kind == ExtraFieldKind.unsupported)
              // 这间房要填的东西里有本客户端渲染不了的（下拉、多选之类）。
              // 直接说清楚并指去网页，而不是让人选完时段才在提交时撞上一个
              // 看不懂的错。
              ? RucPage(
                  title: widget.room.name,
                  children: [
                    RucMessage(
                      text: l10n.bookingNeedsWeb,
                      actionLabel: l10n.bookingOpenInWeb,
                      onAction: _openWeb,
                    ),
                  ],
                )
              : _body(context, form),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, _BookingForm form) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final room = widget.room;
    final selection = _selection;
    final problem = selection == null ? null : _problemWith(selection, l10n);

    // 上半段是这间房的规矩与时段选择，一整块白底；下半段是表单，一组白底的行。
    // 两块分开，是「读」与「填」的分野——表单行连成一组才像可以逐项点开的字段。
    Widget padded(Widget child) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
          child: child,
        );
    Widget block(Widget child) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Material(
            color: c.surface,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        );
    Widget rule() => const Divider(indent: Gap.l, endIndent: Gap.l);

    return RucPage(
      title: room.name,
      padding: const EdgeInsets.only(bottom: Gap.l),
      bottomBar: _submitBar(context, form),
      children: [
        padded(Text(
          l10n.bookingRoomMeta(room.capacity, room.address),
          style: t.rowMeta.copyWith(color: c.textSecondary),
        )),
        const SizedBox(height: Gap.xs),
        padded(Text(
          l10n.bookingRules(
            room.policy.minDuration.inMinutes,
            room.policy.maxDuration.inMinutes,
            room.policy.minUsers,
            room.policy.maxUsers,
          ),
          style: t.rowMeta.copyWith(color: c.textSecondary),
        )),
        const SizedBox(height: Gap.l),
        block(Padding(
          key: _slotKey,
          padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.s, Gap.l + 2, Gap.l + 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SlotPicker(
                day: room.availability,
                policy: room.policy,
                selection: selection,
                onChanged: (range) => setState(() => _selection = range),
              ),
              RucMaybe(
                child: problem == null
                    ? null
                    : Padding(
                        padding: const EdgeInsets.only(top: Gap.m),
                        child: Text(problem, style: t.body.copyWith(color: c.warning)),
                      ),
              ),
            ],
          ),
        )),
        const SizedBox(height: Gap.m - 2),
        block(Column(
          children: [
            _useTypeRow(context, form),
            rule(),
            _participants(context),
            for (final field in form.extraFields) ...[
              rule(),
              _extraRow(context, field),
            ],
          ],
        )),
      ],
    );
  }

  /// 一项附加字段。与用途、参与人同样是「点开去填」的一行，排版一致。
  Widget _extraRow(BuildContext context, ExtraField field) {
    final l10n = L10n.of(context);
    return RucFieldRow(
      key: _extraKeys.putIfAbsent(field.field, GlobalKey.new),
      label: field.label,
      value: _extras[field.field] ?? '',
      // 必填的空着时给一句提示，选填的留白——留白本身就说明它可以不填。
      placeholder: field.required ? l10n.bookingExtraRequired : null,
      onTap: () => _editExtra(field),
    );
  }

  Future<void> _editExtra(ExtraField field) async {
    final value = await showRucSheet<String>(
      context: context,
      builder: (_) => _ExtraFieldSheet(
        field: field,
        initial: _extras[field.field] ?? '',
      ),
    );
    if (value == null || !mounted) return;

    setState(() {
      if (value.isEmpty) {
        _extras.remove(field.field);
      } else {
        _extras[field.field] = value;
      }
    });
  }

  /// 现在还不能约的理由，与该滚到的那一处；能约时为空。先时段、再必填的附加字段，与
  /// 页面从上到下的次序一致。
  ({String text, GlobalKey? at})? _gap(_BookingForm form, L10n l10n) {
    final selection = _selection;
    if (selection == null) return (text: l10n.bookingPickFirst, at: _slotKey);
    if (_problemWith(selection, l10n) case final String problem) return (text: problem, at: _slotKey);
    final missing = [
      for (final field in form.extraFields)
        if (field.required && (_extras[field.field] ?? '').isEmpty) field,
    ];
    if (missing.isNotEmpty) {
      return (
        text: l10n.bookingMissing(missing.map((f) => f.label).join(l10n.listSeparator)),
        at: _extraKeys[missing.first.field],
      );
    }
    if (_useType == null) return (text: l10n.bookingMissing(l10n.bookingUseType), at: null);
    // 还没换到标识的人不会算进这次预约，等他加上。
    if (_people.adding.isNotEmpty) return (text: l10n.bookingInviting, at: null);
    return null;
  }

  Widget _useTypeRow(BuildContext context, _BookingForm form) {
    final l10n = L10n.of(context);
    return RucFieldRow(
      label: l10n.bookingUseType,
      value: _useType?.name ?? '',
      onTap: form.useTypes.length > 1 ? () => _pickUseType(form) : null,
    );
  }

  /// 参与人。
  ///
  /// **自己算在里面，而且写在第一位。**服务端的 `participants` 只收别人——邀请
  /// 自己会被它拒（「不允许邀请自己为参与人」）——但界面上只列别人，人数就对不
  /// 上：房间写着「1-3 人」，字段里却是空的，看的人不知道该添几个。把自己摆在
  /// 第一位、不可移除，人数与规则就能直接对照。
  ///
  /// **不做客户端硬拦。**「3 人及以上」是否恰好等于「自己＋两位」，接口没有说明；
  /// 照自己的理解去拦，拦错了就是把本来能约的挡在门外。人数摆出来，由服务端判。
  Widget _participants(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final policy = widget.room.policy;
    final invited = _people.invited;
    final headcount = invited.length + 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RucFieldRow(
          label: l10n.bookingParticipants,
          value: [l10n.bookingSelf, for (final u in invited) u.fullName]
              .join('、'),
          onTap: _pickInvitees,
        ),
        if (policy.minUsers > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
            child: RucSwitcher(
              fast: true,
              alignment: Alignment.topLeft,
              child: Text(
                l10n.bookingHeadcount(
                    headcount, policy.minUsers, policy.maxUsers),
                key: ValueKey(headcount),
                style: t.rowMeta.copyWith(
                  color: headcount < policy.minUsers ? c.warning : c.textTertiary,
                ),
              ),
            ),
          ),
        RucMaybe(
          child: invited.isEmpty && _people.adding.isEmpty
              ? null
              : Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
                  child: WrapChanges(
                    children: [
                      for (final user in invited) _companion(user, adding: false),
                      for (final user in _people.adding) _companion(user, adding: true),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  /// 同行的一位。换到标识以后，转圈的那块原地变成可以去掉的。
  Widget _companion(BookingUser user, {required bool adding}) => RucSwitcher(
        key: ValueKey(user.username),
        fast: true,
        resize: true,
        alignment: Alignment.centerLeft,
        child: KeyedSubtree(
          key: ValueKey(adding),
          child: adding
              ? _AddingChip(name: user.fullName)
              : RucChip(label: '${user.fullName} ×', selected: true, onPressed: () => _people.remove(user)),
        ),
      );

  /// 选人的面板。点一个加一个，面板不关：约一间房常常要加好几位。
  Future<void> _pickInvitees() => showRucSheet<void>(
        context: context,
        builder: (_) => _InviteSheet(site: widget.room.site, people: _people, onToggle: _toggleInvitee),
      );

  /// 加上一个人并换成标识；已经加上的，点一下去掉。
  ///
  /// 换标识放在选完立刻做，不拖到下单时：`participants` 要的是用户标识而不是
  /// 账号，而换取是会失败的（查无此人、接口变了）。失败要在这里就说，不能等到
  /// 按下预约、时段都占好了才冒出来。
  Future<void> _toggleInvitee(BookingUser chosen) async {
    if (_people.isAdding(chosen)) return;
    if (_people.isInvited(chosen)) return _people.remove(chosen);

    // 标识是分站点发的，必须在这间房所在的站点上换。
    final booking = ref.read(bookingRepositoryProvider);
    _people.start(chosen);
    final result = await guardSignedIn(context, ref, () => booking.verifyUser(widget.room.site, chosen));
    if (!mounted) return;
    _people.finish(chosen, result.value);

    switch (result) {
      case AsyncData() || AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        final l10n = L10n.of(context);
        await showRucNotice(context,
            title: l10n.bookingInviteFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _pickUseType(_BookingForm form) async {
    final chosen = await showRucSheet<UseType>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).bookingUseType,
        children: [
          RucSheetGroup(children: [
            for (final type in form.useTypes)
              RucSheetOption(
                label: type.name,
                selected: type.id == _useType?.id,
                onTap: () => Navigator.of(sheet).pop(type),
              ),
          ]),
        ],
      ),
    );
    if (chosen != null && mounted) setState(() => _useType = chosen);
  }

  /// 还不能约时按钮淡着但按得下去：按了才说差什么，并滚到那一处。与报修单同一种写法。
  Widget _submitBar(BuildContext context, _BookingForm form) {
    final l10n = L10n.of(context);
    final gap = _gap(form, l10n);
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormHint(_asked ? gap?.text : null),
          RucButton(
            label: l10n.bookingSubmit,
            primary: true,
            incomplete: gap != null,
            busy: _submitting,
            onPressed: () {
              if (gap == null) {
                _confirm(_selection!);
                return;
              }
              setState(() => _asked = true);
              if (gap.at?.currentContext case final BuildContext target) {
                Scrollable.ensureVisible(target,
                    alignment: 0.2, duration: Motion.of(context, Motion.page), curve: Motion.pageCurve);
              }
            },
          ),
        ],
      ),
    );
  }

  /// 下单前再问一次。
  ///
  /// 这是本应用第一个真正改变外部世界的操作，而且改的是一间别人也在抢的房间。
  /// 网页那边也有这一步，照做。
  Future<void> _confirm(TimeRange selection) async {
    final l10n = L10n.of(context);
    final range = '${clockText(selection.from)}–${clockText(selection.to)}';

    final ok = await showRucConfirm(
      context,
      title: l10n.bookingConfirmTitle,
      body: l10n.bookingConfirmBody(formatDate(l10n, widget.date), range, widget.room.name),
      confirm: l10n.bookingSubmit,
      dismiss: l10n.actionCancel,
    );

    if (!ok || !mounted) return;
    await _submit(selection);
  }

  Future<void> _submit(TimeRange selection) async {
    setState(() => _submitting = true);
    final l10n = L10n.of(context);

    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).bookRoom(
          room: widget.room,
          date: widget.date,
          from: selection.from,
          to: selection.to,
          useTypeId: _useType!.id,
          participants: _people.invited,
          extras: _extras,
        ));

    if (!mounted) return;
    setState(() => _submitting = false);

    switch (result) {
      case AsyncData():
        unawaited(ref.read(lastUseTypesProvider.notifier).remember(widget.room.site, _useType!.id));
        unawaited(ref.read(companionsProvider.notifier).remember(_people.invited));
        // 退回清单并让它重取：这间房刚被自己占掉一段，留在原地会显示一份已经
        // 过时的可约情况。
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showRucSnackBar(l10n.bookingDone);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error) when outcomeUnknown(error):
        await showOutcomeUnknown(
          context,
          place: l10n.bookingMine,
          onCheck: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => AppPages.reservations(const MyReservationsPage(fromBooking: true)))),
        );
      case AsyncError(:final error):
        // 服务端拒绝的理由要原样给出来：约不上的原因五花八门（有人抢先、超出
        // 额度、被拉黑），收成一句「预约失败」等于什么也没说。
        await showRucNotice(
          context,
          title: l10n.bookingFailed,
          body: errorReason(l10n, error),
          close: l10n.actionClose,
        );
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  void _openWeb() => openInApp(
        context,
        Uri.parse('https://zwlib.ruc.edu.cn/spa-v'),
        widget.room.name, refresh: [myReservationsProvider]);
}

/// 这次预约的参与人：加上了的，与正在换标识的。
class _People extends ChangeNotifier {
  /// 都已经换到过标识。
  final invited = <BookingUser>[];
  final adding = <BookingUser>[];

  bool isInvited(BookingUser user) => invited.any((u) => u.username == user.username);
  bool isAdding(BookingUser user) => adding.any((u) => u.username == user.username);

  void start(BookingUser user) {
    adding.add(user);
    notifyListeners();
  }

  /// [verified] 是带标识的那一份，没换成为空。
  void finish(BookingUser user, BookingUser? verified) {
    adding.removeWhere((u) => u.username == user.username);
    if (verified != null) invited.add(verified);
    notifyListeners();
  }

  void remove(BookingUser user) {
    invited.removeWhere((u) => u.username == user.username);
    notifyListeners();
  }
}

/// 正在添加的一位：名字后面转圈，换到标识后变成可以去掉的那种。
class _AddingChip extends StatelessWidget {
  const _AddingChip({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => Material(
        color: context.colors.surfaceMuted,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(name, style: context.type.rowMeta),
              const SizedBox(width: Gap.s),
              const RucSpinner(size: 14),
            ],
          ),
        ),
      );
}

/// 选参与人的面板。没输入时列最近同行人；输入学号或工号搜。点一条加上，再点去掉。
///
/// **只能按学号或工号搜，姓名搜不到。**站点配置里的 `searchFullname` 是 false，
/// 传完整姓名回来的是空列表——不是「查无此人」，是这个站根本不按姓名检索。实测
/// 学号支持前缀匹配（两位就有结果，逐位收窄），所以边打边搜是有意义的。
class _InviteSheet extends ConsumerStatefulWidget {
  const _InviteSheet({required this.site, required this.people, required this.onToggle});

  /// 在哪个站点上搜。人是全校的，但标识只在本站内认。
  final BookingSite site;
  final _People people;
  final ValueChanged<BookingUser> onToggle;

  @override
  ConsumerState<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends ConsumerState<_InviteSheet> {
  final _keyword = TextEditingController();

  /// 防抖：停下打字才发请求。
  ///
  /// 通知那个搜索框是回车触发的，因为它搜的是标题、接口慢、逐字发没有意义。学号
  /// 是前缀匹配的，边打边收窄结果才有用；而每敲一个字打一次服务端又太吵。停手三
  /// 百多毫秒再发，两头都顾得上。
  ///
  /// 节流是「固定间隔最多发一次」，会在打字过程中发出一串半截的关键词；这里要的
  /// 是防抖。
  static const _idle = Duration(milliseconds: 350);
  Timer? _debounce;

  /// 服务端要求关键词至少两个字符，少于两个直接返回
  /// `code=500 关键词不能为空且不少于2个字符`。这是打字必经的一步，不是用户做错
  /// 了什么，不能让它变成屏幕上的一条错误。
  static const _minKeyword = 2;

  /// 上一次真正发出去的关键词。控件的监听器在选区变化时也会触发，不比对就会为
  /// 同一个词重复发请求。
  ///
  /// 为空表示还没搜过——那和「搜过但没找到」不是一回事，界面上要分开说。结果按
  /// 关键词各是一份（[userSearchProvider]），慢回来的旧词盖不掉新词。
  String _sent = '';

  @override
  void initState() {
    super.initState();
    _keyword.addListener(_onTyped);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _keyword.removeListener(_onTyped);
    _keyword.dispose();
    super.dispose();
  }

  void _onTyped() {
    final key = _keyword.text.trim();
    if (key == _sent) return;

    _debounce?.cancel();
    if (key.length < _minKeyword) {
      // 退回还没搜过的样子，别让上一次的搜索结果留在那儿看着像还有效。
      setState(() => _sent = '');
      return;
    }
    _debounce = Timer(_idle, () => _search(key));
  }

  /// 回车会绕过防抖直接走到这里，长度门槛因此也要在这一层把住。
  void _search(String key) {
    if (key.length < _minKeyword) return;
    setState(() => _sent = key);
  }

  /// 一位：加上了打勾，正在加的转圈。
  Widget _person(BookingUser user) => RucSheetOption(
        label: user.fullName,
        meta: user.username,
        selected: widget.people.isInvited(user),
        trailing: widget.people.isAdding(user) ? const RucDelayedSpinner(delay: Duration.zero) : null,
        onTap: () => widget.onToggle(user),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.people, builder: (context, _) => _frame(context));

  Widget _frame(BuildContext context) {
    final l10n = L10n.of(context);
    final sent = _sent;
    final recent = ref.watch(companionsProvider);

    return RucSheetFrame(
      title: l10n.bookingInvite,
      action: RucButton(label: l10n.actionDone, primary: true, onPressed: () => Navigator.of(context).pop()),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.s),
            child: RucSearchField(
              controller: _keyword,
              hint: l10n.bookingInviteHint,
              // 回车立刻搜，不必再等防抖那几百毫秒。
              onSubmitted: (value) {
                _debounce?.cancel();
                _search(value.trim());
              },
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            // 最近同行人与搜索结果之间淡入淡出；面板跟着变高变矮由 [RucSheetFrame] 管。
            child: RucSwitcher(
              child: KeyedSubtree(
                key: ValueKey(sent.isEmpty),
                child: sent.isEmpty
                    ? recent.isEmpty
                        ? RucMessage(text: l10n.bookingInvitePrompt)
                        : ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
                            children: [
                              RucSheetGroup(
                                label: l10n.bookingRecentCompanions,
                                children: [for (final user in recent) _person(user)],
                              ),
                            ],
                          )
                    : RucAsync(
                        value: ref.watch(userSearchProvider((widget.site, sent))),
                        onRetry: () => ref.invalidate(userSearchProvider((widget.site, sent))),
                        data: (users) => users.isEmpty
                            ? RucMessage(text: l10n.bookingInviteEmpty)
                            : ListView.builder(
                                shrinkWrap: true,
                                padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.m),
                                itemCount: users.length,
                                itemBuilder: (context, i) => RucSheetGroupItem(
                                  first: i == 0,
                                  last: i == users.length - 1,
                                  child: _person(users[i]),
                                ),
                              ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BookingForm {
  const _BookingForm({required this.useTypes, required this.extraFields});

  final List<UseType> useTypes;

  /// 这间房在标准字段之外还要填的东西。文字类的就地填，其余的约不了。
  final List<ExtraField> extraFields;
}

/// 填一项附加字段。
///
/// 与选用途、加参与人一样走面板，不在表单里直接嵌输入框：这一页的字段都是「点开
/// 去填」的，混两种交互会让人不知道哪些能点。
class _ExtraFieldSheet extends StatefulWidget {
  const _ExtraFieldSheet({required this.field, required this.initial});

  final ExtraField field;
  final String initial;

  @override
  State<_ExtraFieldSheet> createState() => _ExtraFieldSheetState();
}

class _ExtraFieldSheetState extends State<_ExtraFieldSheet> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(_text.text.trim());

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final field = widget.field;
    final lines = field.kind == ExtraFieldKind.paragraph ? 4 : 1;

    return RucSheetFrame(
      title: field.label,
      action: RucButton(label: l10n.actionDone, primary: true, onPressed: _done),
      children: [
        RucTextField(
          controller: _text,
          autofocus: true,
          minLines: lines,
          maxLines: lines,
          style: context.type.body.copyWith(color: context.colors.textPrimary),
          // 单行的回车即确认；多行的回车是换行，靠下面的按钮确认。
          textInputAction: lines == 1 ? TextInputAction.done : TextInputAction.newline,
          onSubmitted: lines == 1 ? (_) => _done() : null,
          hint: l10n.bookingExtraHint(field.label),
        ),
      ],
    );
  }
}

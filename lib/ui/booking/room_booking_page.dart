import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/booking.dart';
import '../../state/dependencies.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../async_view.dart';
import '../web_page.dart';
import 'room_timeline.dart';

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

  ({Duration from, Duration to})? _selection;
  UseType? _useType;

  /// 已邀请的人，都已经换到过标识。
  final _invited = <BookingUser>[];

  /// 附加字段填好的值，按字段名存。见 [ExtraField]。
  final _extras = <String, String>{};

  /// 正在提交。挡住重复点击——下单是有副作用的，点两下就是两条记录。
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _load();
    // 在别处登录完成后跟着重取。
    ref.listenManual(signInEpochProvider, (_, _) => _load());
  }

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
        _useType = form.useTypes.firstOrNull;
      }
    });
  }

  /// 点时间轴：第一下定起点，第二下把终点拉到那一格之后。
  ///
  /// 再点一次已选区间之内的格子就取消重来。没有做拖拽：半小时一格在手机上只有
  /// 十几个像素宽，拖拽的落点误差比点击大得多，而这里选错时段的代价是真实的。
  void _tap(Duration at) {
    final room = widget.room;
    final day = room.availability;
    final step = day.slice;
    final current = _selection;

    // 起点之后的任何一格都是「拉到这里」，不论它在已选区间之内还是之外——之外
    // 才是延长的常态，把它归到「重新开始」里，就等于永远延长不了。
    setState(() => _selection = switch (current) {
          null => (from: at, to: at + step),
          _ when at < current.from => (from: at, to: at + step),
          // 点回起点那一格＝取消。
          _ when at == current.from => null,
          _ => (from: current.from, to: at + step),
        });
  }

  /// 把已选区间往后拉到 [end]，检查中途没有约不了的格子，也不超过上限。
  String? _problemWith(({Duration from, Duration to}) range, L10n l10n) {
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

    final form = _form;
    return Scaffold(
      body: SafeArea(
        child: form.showsValue &&
                !form.requireValue.extraFields
                    .any((f) => f.kind == ExtraFieldKind.unsupported)
            ? _body(context, form.requireValue)
            : ListView(
                children: [
                  RucPageHeader(title: widget.room.name),
                  RucAsync(
                    value: form,
                    onRetry: _load,
                    // 这间房要填的东西里有本客户端渲染不了的（下拉、多选之类）。
                    // 直接说清楚并指去网页，而不是让人选完时段才在提交时撞上一个
                    // 看不懂的错。
                    data: (_) => RucMessage(
                      text: l10n.bookingNeedsWeb,
                      actionLabel: l10n.bookingOpenInWeb,
                      onAction: _openWeb,
                    ),
                  ),
                ],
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
    Widget block(Widget child) => Container(
          margin: const EdgeInsets.symmetric(horizontal: pageInset),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(Radii.card),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        );
    Widget rule() => Divider(
        color: c.background, height: 1, thickness: 1, indent: Gap.l + 2);

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: Gap.l),
            children: [
              RucPageHeader(title: room.name),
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
                padding: const EdgeInsets.all(Gap.l + 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.bookingSelectSlot, style: t.heading),
                    const SizedBox(height: Gap.xs),
                    Text(l10n.bookingPickHint,
                        style: t.rowMeta.copyWith(color: c.textSecondary)),
                    const SizedBox(height: Gap.m),
                    RoomTimeline(
                      day: room.availability,
                      height: 40,
                      selection: selection,
                      onTapSlice: _tap,
                    ),
                    const SizedBox(height: Gap.xs),
                    TimelineScale(day: room.availability),
                    const SizedBox(height: Gap.m),
                    _selectionLine(context, selection, problem),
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
          ),
        ),
        // 必填项没填完同样不能提交，但那句话不放在时间轴旁边——它属于下面那一行
        // 字段，行里的「必填」二字就在原地说明了。
        _submitBar(context, selection, problem ?? _missingExtra(form, l10n)),
      ],
    );
  }

  Widget _selectionLine(
    BuildContext context,
    ({Duration from, Duration to})? selection,
    String? problem,
  ) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;

    if (selection == null) {
      final free = freeIntervals(widget.room.availability);
      return Text(
        free.isEmpty
            ? l10n.bookingFullyBooked
            : l10n.bookingFreeRanges(intervalsText(free)),
        style: t.body.copyWith(
          color: free.isEmpty ? c.textTertiary : c.textSecondary,
        ),
      );
    }

    return Row(
      children: [
        Expanded(
          child: Text(
            problem ??
                l10n.bookingSelected(
                  '${clockText(selection.from)}–${clockText(selection.to)}',
                  (selection.to - selection.from).inMinutes,
                ),
            style: t.body.copyWith(color: problem == null ? c.brand : c.warning),
          ),
        ),
        RucTextButton(
          label: l10n.bookingClear,
          onPressed: () => setState(() => _selection = null),
        ),
      ],
    );
  }

  /// 一项附加字段。与用途、参与人同样是「点开去填」的一行，排版一致。
  Widget _extraRow(BuildContext context, ExtraField field) {
    final l10n = L10n.of(context);
    return RucFieldRow(
      label: field.label,
      value: _extras[field.field] ?? '',
      // 必填的空着时给一句提示，选填的留白——留白本身就说明它可以不填。
      placeholder: field.required ? l10n.bookingExtraRequired : null,
      onTap: () => _editExtra(field),
    );
  }

  Future<void> _editExtra(ExtraField field) async {
    final value = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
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

  /// 必填项里第一个还空着的。
  ///
  /// 与时段的问题走同一条路：都是「现在还不能提交」的理由，摆在同一处，按钮也由
  /// 同一个判断决定。
  String? _missingExtra(_BookingForm form, L10n l10n) {
    for (final field in form.extraFields) {
      if (field.required && (_extras[field.field] ?? '').isEmpty) {
        return l10n.bookingExtraMissing(field.label);
      }
    }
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
    final headcount = _invited.length + 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RucFieldRow(
          label: l10n.bookingParticipants,
          value: [l10n.bookingSelf, for (final u in _invited) u.fullName]
              .join('、'),
          onTap: _pickInvitee,
        ),
        if (policy.minUsers > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
            child: Text(
              l10n.bookingHeadcount(
                  headcount, policy.minUsers, policy.maxUsers),
              style: t.rowMeta.copyWith(
                color: headcount < policy.minUsers ? c.warning : c.textTertiary,
              ),
            ),
          ),
        if (_invited.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final user in _invited)
                  RucChip(
                    label: '${user.fullName} ×',
                    selected: true,
                    onPressed: () => setState(() => _invited.remove(user)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// 搜人、选一个、换成标识。
  ///
  /// 换标识放在选完立刻做，不拖到下单时：`participants` 要的是用户标识而不是
  /// 账号，而换取是会失败的（查无此人、接口变了）。失败要在这里就说，不能等到
  /// 按下预约、时段都占好了才冒出来。
  Future<void> _pickInvitee() async {
    final chosen = await showModalBottomSheet<BookingUser>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (_) => _InviteSheet(site: widget.room.site),
    );
    if (chosen == null || !mounted) return;

    if (_invited.any((u) => u.username == chosen.username)) return;

    // 标识是分站点发的，必须在这间房所在的站点上换。
    final booking = ref.read(bookingRepositoryProvider);
    final result = await AsyncValue.guard(
        () => booking.verifyUser(widget.room.site, chosen));
    if (!mounted) return;

    switch (result) {
      case AsyncData(value: final user):
        setState(() => _invited.add(user));
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _pickUseType(_BookingForm form) async {
    final c = context.colors;
    final chosen = await showModalBottomSheet<UseType>(
      context: context,
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final type in form.useTypes)
              RucListRow(
                title: type.name,
                marked: type.id == _useType?.id,
                onTap: () => Navigator.of(sheet).pop(type),
              ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) setState(() => _useType = chosen);
  }

  Widget _submitBar(
    BuildContext context,
    ({Duration from, Duration to})? selection,
    String? problem,
  ) {
    final l10n = L10n.of(context);
    final ready = selection != null &&
        problem == null &&
        _useType != null &&
        !_submitting;

    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
      child: RucPillButton(
        label: l10n.bookingSubmit,
        primary: true,
        busy: _submitting,
        onPressed: ready ? () => _confirm(selection) : null,
      ),
    );
  }

  /// 下单前再问一次。
  ///
  /// 这是本应用第一个真正改变外部世界的操作，而且改的是一间别人也在抢的房间。
  /// 网页那边也有这一步，照做。
  Future<void> _confirm(({Duration from, Duration to}) selection) async {
    final l10n = L10n.of(context);
    final range = '${clockText(selection.from)}–${clockText(selection.to)}';

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.bookingConfirmTitle, style: context.type.heading),
        content: Text(
          l10n.bookingConfirmBody(widget.date, range, widget.room.name),
          style: context.type.body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.bookingSubmit),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    await _submit(selection);
  }

  Future<void> _submit(({Duration from, Duration to}) selection) async {
    setState(() => _submitting = true);
    final l10n = L10n.of(context);

    final booking = ref.read(bookingRepositoryProvider);
    final result = await AsyncValue.guard(() => booking.book(
          room: widget.room,
          date: widget.date,
          from: selection.from,
          to: selection.to,
          useTypeId: _useType!.id,
          participants: _invited,
          extras: _extras,
        ));

    if (!mounted) return;
    setState(() => _submitting = false);

    switch (result) {
      case AsyncData():
        // 退回清单并让它重取：这间房刚被自己占掉一段，留在原地会显示一份已经
        // 过时的可约情况。
        ref
          ..invalidate(roomsProvider)
          ..invalidate(myReservationsProvider);
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.bookingDone)));
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        // 服务端拒绝的理由要原样给出来：约不上的原因五花八门（有人抢先、超出
        // 额度、被拉黑），收成一句「预约失败」等于什么也没说。
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            backgroundColor: context.colors.surface,
            title: Text(l10n.bookingFailed, style: context.type.heading),
            content: Text('$error', style: context.type.body),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: Text(l10n.actionClose),
              ),
            ],
          ),
        );
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  void _openWeb() => openInApp(
        context,
        Uri.parse('https://zwlib.ruc.edu.cn/spa-v'),
        widget.room.name,
      );
}

/// 搜人的面板。输入学号或工号，点一条选中。
///
/// **只能按学号或工号搜，姓名搜不到。**站点配置里的 `searchFullname` 是 false，
/// 传完整姓名回来的是空列表——不是「查无此人」，是这个站根本不按姓名检索。实测
/// 学号支持前缀匹配（两位就有结果，逐位收窄），所以边打边搜是有意义的。
class _InviteSheet extends ConsumerStatefulWidget {
  const _InviteSheet({required this.site});

  /// 在哪个站点上搜。人是全校的，但标识只在本站内认。
  final BookingSite site;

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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final sent = _sent;

    return Padding(
      // 键盘弹起时把面板顶上去，否则输入框被挡住。
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
              child: Text(l10n.bookingInvite, style: context.type.heading),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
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
              child: sent.isEmpty
                  ? RucMessage(text: l10n.bookingInvitePrompt)
                  : RucAsync(
                      value: ref.watch(userSearchProvider((widget.site, sent))),
                      onRetry: () => ref
                          .invalidate(userSearchProvider((widget.site, sent))),
                      data: (users) => users.isEmpty
                          ? RucMessage(text: l10n.bookingInviteEmpty)
                          : ListView(
                              shrinkWrap: true,
                              children: [
                                for (final user in users)
                                  RucListRow(
                                    title: user.fullName,
                                    meta: user.username,
                                    onTap: () => Navigator.of(context).pop(user),
                                  ),
                              ],
                            ),
                    ),
            ),
            const SizedBox(height: Gap.s),
          ],
        ),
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

    return Padding(
      // 键盘弹起时把面板顶上去，否则输入框被挡住。
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
              child: Text(field.label, style: context.type.heading),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
              child: TextField(
                controller: _text,
                autofocus: true,
                minLines: lines,
                maxLines: lines,
                style: context.type.body,
                // 单行的回车即确认；多行的回车是换行，靠下面的按钮确认。
                textInputAction:
                    lines == 1 ? TextInputAction.done : TextInputAction.newline,
                onSubmitted: lines == 1 ? (_) => _done() : null,
                decoration: InputDecoration(
                  hintText: l10n.bookingExtraHint(field.label),
                  hintStyle: context.type.body
                      .copyWith(color: context.colors.textTertiary),
                  filled: true,
                  fillColor: context.colors.surfaceMuted,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.card),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: _done,
                  style: FilledButton.styleFrom(
                    backgroundColor: context.colors.brand,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(Radii.card),
                    ),
                  ),
                  // 必须换掉颜色：action 这个样式自带品牌色，而按钮底色也是品牌
                  // 色，照搬就是红字压在红底上，看着像个没有文字的色块。
                  child: Text(
                    l10n.actionDone,
                    style: context.type.action.copyWith(color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

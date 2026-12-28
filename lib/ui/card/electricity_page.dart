import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../failure.dart';
import 'card_format.dart';
import 'fee_sheets.dart';

/// 宿舍电量。数据与校园卡页的磁贴是同一份，见 [dormPowerProvider]。
class ElectricityPage extends ConsumerWidget {
  const ElectricityPage({super.key});

  void _choose(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const DormPickerPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.cardElectricityTitle,
        onRefresh: () async {
          // 在别处换绑过宿舍的，下拉时跟上，与校园卡页一致。
          await forgetDorm(ref);
          ref.invalidate(dormPowerProvider);
          await ref.read(dormPowerProvider.future).then((_) {}, onError: (Object _) {});
        },
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucAsync(
              value: ref.watch(dormPowerProvider),
              onRetry: () => ref.invalidate(dormPowerProvider),
              // 换了一间宿舍，整块换过去；同一间只是电量变了，数字原地滚。
              data: (state) => RucSwitcher(
                child: state.dorm == null
                    ? RucButton(
                        label: l10n.dormChoose,
                        primary: true,
                        onPressed: () => _choose(context),
                      )
                    : _Power(
                        key: ValueKey(dormLabel(state.dorm!)),
                        state: state,
                        onPay: () => ElectricityPaySheet.open(
                            context, state.dorm!, state.power!),
                        onChange: () => _choose(context),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Power extends StatelessWidget {
  const _Power({
    super.key,
    required this.state,
    required this.onPay,
    required this.onChange,
  });

  final DormPower state;
  final VoidCallback onPay;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final power = state.power!;
    final worth = (power.kwh * power.pricePerKwh * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(Gap.xl + 4),
          decoration: ShapeDecoration(
            color: c.electricity,
            shape: rucShape(Radii.card),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(dormLabel(state.dorm!),
                        style: t.heading.copyWith(color: c.onElectricity)),
                  ),
                  Icon(Icons.bolt_rounded, color: c.onElectricity),
                ],
              ),
              const SizedBox(height: Gap.xxl),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: FigureWithUnit(
                  figure: kwh(power.kwh),
                  unit: l10n.unitKwh,
                  style: t.figureXL,
                  color: c.onElectricity,
                ),
              ),
              const SizedBox(height: Gap.s),
              Text(
                l10n.powerWorth(yuan(worth), power.pricePerKwh.toString()),
                style: t.body.copyWith(
                    color: c.onElectricity,
                    fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ],
          ),
        ),
        const SizedBox(height: Gap.m - 2),
        RucButton(label: l10n.powerPay, primary: true, onPressed: onPay),
        const SizedBox(height: Gap.m - 2),
        RucButton(label: l10n.dormChange, onPressed: onChange),
      ],
    );
  }
}

/// 「知行1号楼 532」。
String dormLabel(MyDorm dorm) => '${dorm.building.name} ${dorm.room.number}';

/// 选宿舍：楼 → 层 → 房间，选中房间立刻显示它的电量，确认是这间再定下来。
///
/// 确认后绑到学校那边，见 [SmartcardRepository.bindDorm]。
class DormPickerPage extends ConsumerStatefulWidget {
  const DormPickerPage({super.key});

  @override
  ConsumerState<DormPickerPage> createState() => _DormPickerPageState();
}

class _DormPickerPageState extends ConsumerState<DormPickerPage> {
  /// 已经绑着的那间先选上：换宿舍多半还在同一栋楼。
  late final MyDorm? _bound = ref.read(dormPowerProvider).value?.dorm;
  late DormBuilding? _building = _bound?.building;
  late String? _floor = _bound?.floor;
  late DormRoom? _room = _bound?.room;

  /// 绑定那一下的结果，没点过为 null。
  AsyncValue<void>? _saving;

  void _pickBuilding(DormBuilding building) => setState(() {
        _building = building;
        _floor = null;
        _room = null;
      });

  void _pickFloor(String floor) => setState(() {
        _floor = floor;
        _room = null;
      });

  void _pickRoom(DormRoom room) => setState(() => _room = room);

  /// [again]：刚登录回来接着做的，再说要登录就不再重来。
  Future<void> _save({bool again = false}) async {
    setState(() => _saving = const AsyncLoading());
    final dorm = MyDorm(building: _building!, floor: _floor!, room: _room!);
    final repo = ref.read(smartcardRepositoryProvider);
    // 不论成没成都重新问：解绑成功、绑定失败时，记着的那间也不对了。
    await forgetDorm(ref);
    final result = await AsyncValue.guard(() async {
      // 选的就是现在绑着的那间：不必动。换绑要先解绑，中途失败反而一间都没有了。
      final bound = await repo.myDorm();
      if (bound != null && bound.building == dorm.building && bound.room == dorm.room) return;
      await repo.bindDorm(dorm);
    });
    if (!mounted) return;
    setState(() => _saving = result);
    switch (result) {
      case AsyncData():
        ref.invalidate(dormPowerProvider);
        Navigator.of(context).pop();
      case AsyncError(error: SessionExpired(:final system)):
        if (await signIn(context, ref, system) && mounted && !again) await _save(again: true);
      case AsyncError(:final error):
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context).showRucSnackBar(switch (error) {
          SmartcardRefused(:final message) => message,
          SystemClosed() => closedReason(l10n, error),
          _ => l10n.stateFailed,
        });
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final building = _building;
    final floor = _floor;
    final room = _room;

    Widget section(String title, Widget child) => Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.m - 2),
                child: Text(title, style: t.label),
              ),
              child,
            ],
          ),
        );

    final preview = building != null && room != null
        ? ref.watch(roomPowerProvider((building, room)))
        : null;

    // 选好了房间才有确认那一块，固定在底下。
    final confirm = building == null || room == null
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset, Gap.s, pageInset, Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: Gap.xl, vertical: Gap.l),
                  decoration: ShapeDecoration(
                    color: c.electricity,
                    shape: rucShape(Radii.card),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: RucSwitcher(
                          fast: true,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${building.name} ${room.number}',
                            key: ValueKey((building, room)),
                            style: t.rowTitle.copyWith(color: c.onElectricity),
                          ),
                        ),
                      ),
                      RucSwitcher(
                        fast: true,
                        alignment: Alignment.centerRight,
                        child: switch (preview) {
                          // 换了一间是另一个数，淡过去，不滚。
                          AsyncValue(:final value?) => FigureWithUnit(
                              key: ValueKey((building, room)),
                              figure: kwh(value.kwh),
                              unit: l10n.unitKwh,
                              style: t.figureM,
                              color: c.onElectricity,
                            ),
                          AsyncValue(hasError: true) => Icon(
                              Icons.error_outline_rounded,
                              color: c.onElectricity),
                          _ => RucSpinner(color: c.onElectricity),
                        },
                      ),
                    ],
                  ),
                ),
                // 查不到这间的电量就没法确认是不是它，按钮是灰的：说清原因，给一个重试。
                RucMaybe(
                  child: switch (preview) {
                    AsyncValue(hasError: true, isLoading: false, hasValue: false, :final error?) => Padding(
                        padding: const EdgeInsets.only(top: Gap.s, left: Gap.xs),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(errorReason(l10n, error),
                                  style: t.rowMeta.copyWith(color: c.textSecondary)),
                            ),
                            if (error case SessionExpired(:final system))
                              RucTextButton(
                                label: l10n.actionLogin,
                                onPressed: () async {
                                  if (await signIn(context, ref, system)) {
                                    ref.invalidate(roomPowerProvider);
                                  }
                                },
                              )
                            else
                              RucTextButton(
                                label: l10n.actionRetry,
                                onPressed: () => ref.invalidate(
                                    roomPowerProvider((building, room))),
                              ),
                          ],
                        ),
                      ),
                    _ => null,
                  },
                ),
                const SizedBox(height: Gap.m),
                RucButton(
                  label: l10n.dormConfirm,
                  primary: true,
                  busy: _saving is AsyncLoading,
                  onPressed: preview is AsyncData ? _save : null,
                ),
              ],
            ),
          );

    return Scaffold(
      body: RucPage(
        title: l10n.dormTitle,
        bottomBar: confirm,
        children: [
          section(
            l10n.dormBuilding,
            RucAsync(
              resize: true,
              value: ref.watch(dormBuildingsProvider),
              onRetry: () => ref.invalidate(dormBuildingsProvider),
              data: (buildings) => Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final b in buildings)
                    _Choice(
                      label: b.name,
                      selected: b == building,
                      onTap: () => _pickBuilding(b),
                    ),
                ],
              ),
            ),
          ),
          // 选了楼才有层，选了层才有房间：下一步在这一步下面展开，改选时收起。
          RucMaybe(
            child: building == null
                ? null
                : section(
                    l10n.dormFloor,
                    RucAsync(
                      resize: true,
                      value: ref.watch(dormFloorsProvider(building)),
                      onRetry: () =>
                          ref.invalidate(dormFloorsProvider(building)),
                      data: (list) => _Grid(
                        children: [
                          for (final f in list)
                            _Choice(
                              label: f.replaceAll(RegExp(r'\D'), ''),
                              selected: f == floor,
                              onTap: () => _pickFloor(f),
                              square: true,
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
          RucMaybe(
            child: building == null || floor == null
                ? null
                : section(
                    l10n.dormRoom,
                    RucAsync(
                      resize: true,
                      value: ref.watch(dormRoomsProvider((building, floor))),
                      onRetry: () => ref
                          .invalidate(dormRoomsProvider((building, floor))),
                      data: (list) => _Grid(
                        children: [
                          for (final r in list)
                            _Choice(
                              label: r.number,
                              selected: r == room,
                              onTap: () => _pickRoom(r),
                              square: true,
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GridView.count(
        crossAxisCount: 7,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        childAspectRatio: 1.15,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: children,
      );
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.square = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// 楼层与房间号排成格子，楼名排成胶囊。
  final bool square;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    // 底色与字色一起过渡，与 [RucChip] 同一档。
    return TweenAnimationBuilder<double>(
      tween: Tween(end: selected ? 1 : 0),
      duration: Motion.press,
      curve: Motion.pressCurve,
      builder: (context, on, _) => Material(
        color: Color.lerp(c.surface, c.textPrimary, on),
        shape: square
            ? rucShape(Radii.control)
            : const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Padding(
            padding: square
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
            child: Center(
              widthFactor: square ? null : 1,
              child: Text(
                label,
                style: (square ? t.figureS : t.button)
                    .copyWith(color: Color.lerp(c.textPrimary, c.surface, on)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

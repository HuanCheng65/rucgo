import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 宿舍电量。数据与校园卡页的磁贴是同一份，见 [dormPowerProvider]。
class ElectricityPage extends ConsumerWidget {
  const ElectricityPage({super.key});

  void _choose(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const DormPickerPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            RucPageHeader(title: l10n.cardElectricityTitle),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: RucAsync(
                value: ref.watch(dormPowerProvider),
                onRetry: () => ref.invalidate(dormPowerProvider),
                data: (state) => state.dorm == null
                    ? RucPillButton(
                        label: l10n.dormChoose,
                        primary: true,
                        onPressed: () => _choose(context),
                      )
                    : _Power(
                        state: state,
                        onPay: () =>
                            openInApp(context, smartcardEntry, l10n.tabCard),
                        onChange: () => _choose(context),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Power extends StatelessWidget {
  const _Power({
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
          decoration: BoxDecoration(
            color: c.electricity,
            borderRadius: BorderRadius.circular(Radii.card),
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
              FigureWithUnit(
                figure: kwh(power.kwh),
                unit: l10n.unitKwh,
                style: t.figureXL,
                color: c.onElectricity,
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
        RucPillButton(label: l10n.powerPay, primary: true, onPressed: onPay),
        const SizedBox(height: Gap.m - 2),
        RucPillButton(label: l10n.dormChange, onPressed: onChange),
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
  DormBuilding? _building;
  String? _floor;
  DormRoom? _room;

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

  Future<void> _save() async {
    setState(() => _saving = const AsyncLoading());
    final dorm = MyDorm(building: _building!, floor: _floor!, room: _room!);
    final repo = ref.read(smartcardRepositoryProvider);
    final result = await AsyncValue.guard(() => repo.bindDorm(dorm));
    if (!mounted) return;
    setState(() => _saving = result);
    switch (result) {
      case AsyncData():
        ref.invalidate(dormPowerProvider);
        Navigator.of(context).pop();
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error is SmartcardRefused
                ? error.message
                : L10n.of(context).stateFailed)));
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

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                children: [
                  RucPageHeader(title: l10n.dormTitle),
                  section(
                    l10n.dormBuilding,
                    RucAsync(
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
                  if (building != null)
                    section(
                      l10n.dormFloor,
                      RucAsync(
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
                  if (building != null && floor != null)
                    section(
                      l10n.dormRoom,
                      RucAsync(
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
                ],
              ),
            ),
            if (building != null && room != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    pageInset, Gap.s, pageInset, Gap.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: Gap.xl, vertical: Gap.l),
                      decoration: BoxDecoration(
                        color: c.electricity,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${building.name} ${room.number}',
                              style: t.rowTitle.copyWith(color: c.onElectricity),
                            ),
                          ),
                          switch (preview) {
                            AsyncValue(:final value?) => FigureWithUnit(
                                figure: kwh(value.kwh),
                                unit: l10n.unitKwh,
                                style: t.figureM,
                                color: c.onElectricity,
                              ),
                            AsyncValue(hasError: true) => Icon(
                                Icons.error_outline_rounded,
                                color: c.onElectricity),
                            _ => SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: c.onElectricity),
                              ),
                          },
                        ],
                      ),
                    ),
                    const SizedBox(height: Gap.m - 2),
                    RucPillButton(
                      label: l10n.dormConfirm,
                      primary: true,
                      busy: _saving is AsyncLoading,
                      onPressed: preview is AsyncData ? _save : null,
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
    return Material(
      color: selected ? c.textPrimary : c.surface,
      shape: square
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.inner))
          : const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: square
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 10),
          child: Center(
            widthFactor: square ? null : 1,
            child: Text(
              label,
              style: (square ? t.figureS : t.button)
                  .copyWith(color: selected ? c.surface : c.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

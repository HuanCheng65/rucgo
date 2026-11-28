import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 宿舍电量。
class ElectricityPage extends StatefulWidget {
  const ElectricityPage({super.key, required this.app});

  final AppContext app;

  @override
  State<ElectricityPage> createState() => _ElectricityPageState();
}

/// 没选过宿舍时 [power] 为 null。
class DormPower {
  const DormPower(this.dorm, this.power);

  final MyDorm? dorm;
  final Electricity? power;
}

/// 读学校那边绑定的宿舍并查它的电量。校园卡页的磁贴也用这一份。
Future<DormPower> loadDormPower(AppContext app) async {
  final dorm = await app.smartcard.myDorm();
  if (dorm == null) return const DormPower(null, null);
  return DormPower(dorm, await app.smartcard.electricity(dorm.building, dorm.room));
}

class _ElectricityPageState extends State<ElectricityPage> {
  Loadable<DormPower> _state = const Loading();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _state = const Loading());
    final next = await loadInto(() => loadDormPower(widget.app));
    if (mounted) setState(() => _state = next);
  }

  Future<void> _choose() async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => DormPickerPage(app: widget.app),
    ));
    if (changed == true && mounted) await _load();
  }

  Future<void> _signIn(NeedsLogin<DormPower> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            RucPageHeader(title: l10n.cardElectricityTitle),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: switch (_state) {
                Loading() => RucMessage.loading(),
                NeedsLogin() && final state => RucNeedsLogin(
                    system: state.system, onSignIn: () => _signIn(state)),
                Failed(error: final error) =>
                  RucFailure(error: error, onRetry: _load),
                Ready(value: DormPower(dorm: null)) => RucPillButton(
                    label: l10n.dormChoose,
                    primary: true,
                    onPressed: _choose,
                  ),
                Ready(value: final state) => _Power(
                    state: state,
                    onPay: () => openInApp(
                        context, widget.app, smartcardEntry, l10n.tabCard),
                    onChange: _choose,
                  ),
              },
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
class DormPickerPage extends StatefulWidget {
  const DormPickerPage({super.key, required this.app});

  final AppContext app;

  @override
  State<DormPickerPage> createState() => _DormPickerPageState();
}

class _DormPickerPageState extends State<DormPickerPage> {
  Loadable<List<DormBuilding>> _buildings = const Loading();
  DormBuilding? _building;
  Loadable<List<String>>? _floors;
  String? _floor;
  Loadable<List<DormRoom>>? _rooms;
  DormRoom? _room;
  Loadable<Electricity>? _preview;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadBuildings();
  }

  Future<void> _loadBuildings() async {
    setState(() => _buildings = const Loading());
    final next = await loadInto(widget.app.smartcard.buildings);
    if (mounted) setState(() => _buildings = next);
  }

  Future<void> _pickBuilding(DormBuilding building) async {
    setState(() {
      _building = building;
      _floor = null;
      _room = null;
      _rooms = null;
      _preview = null;
      _floors = const Loading();
    });
    final next = await loadInto(() => widget.app.smartcard.floors(building));
    if (mounted && _building == building) setState(() => _floors = next);
  }

  Future<void> _pickFloor(String floor) async {
    final building = _building!;
    setState(() {
      _floor = floor;
      _room = null;
      _preview = null;
      _rooms = const Loading();
    });
    final next =
        await loadInto(() => widget.app.smartcard.rooms(building, floor));
    if (mounted && _floor == floor) setState(() => _rooms = next);
  }

  Future<void> _pickRoom(DormRoom room) async {
    final building = _building!;
    setState(() {
      _room = room;
      _preview = const Loading();
    });
    final next =
        await loadInto(() => widget.app.smartcard.electricity(building, room));
    if (mounted && _room == room) setState(() => _preview = next);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final dorm = MyDorm(building: _building!, floor: _floor!, room: _room!);
    final result = await loadInto(() => widget.app.smartcard.bindDorm(dorm));
    if (!mounted) return;
    switch (result) {
      case Ready():
        Navigator.of(context).pop(true);
      case NeedsLogin() && final state:
        setState(() => _saving = false);
        await _signIn(state);
      case Failed(error: final error):
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
            error is SmartcardRefused ? error.message : L10n.of(context).stateFailed)));
      case Loading():
        throw StateError('loadInto 不会返回 Loading');
    }
  }

  Future<void> _signIn(NeedsLogin<Object?> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _loadBuildings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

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

    Widget states<T>(Loadable<T> state, Widget Function(T) ready,
            VoidCallback retry) =>
        switch (state) {
          Loading() => RucMessage.loading(),
          NeedsLogin() && final s =>
            RucNeedsLogin(system: s.system, onSignIn: () => _signIn(s)),
          Failed(error: final error) => RucFailure(error: error, onRetry: retry),
          Ready(value: final value) => ready(value),
        };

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
                    states(_buildings, (buildings) => Wrap(
                          spacing: Gap.s,
                          runSpacing: Gap.s,
                          children: [
                            for (final b in buildings)
                              _Choice(
                                label: b.name,
                                selected: b == _building,
                                onTap: () => _pickBuilding(b),
                              ),
                          ],
                        ), _loadBuildings),
                  ),
                  if (_floors case final floors?)
                    section(
                      l10n.dormFloor,
                      states(floors, (list) => _Grid(
                            children: [
                              for (final floor in list)
                                _Choice(
                                  label: floor.replaceAll(RegExp(r'\D'), ''),
                                  selected: floor == _floor,
                                  onTap: () => _pickFloor(floor),
                                  square: true,
                                ),
                            ],
                          ), () => _pickBuilding(_building!)),
                    ),
                  if (_rooms case final rooms?)
                    section(
                      l10n.dormRoom,
                      states(rooms, (list) => _Grid(
                            children: [
                              for (final room in list)
                                _Choice(
                                  label: room.number,
                                  selected: room.id == _room?.id,
                                  onTap: () => _pickRoom(room),
                                  square: true,
                                ),
                            ],
                          ), () => _pickFloor(_floor!)),
                    ),
                ],
              ),
            ),
            if (_room case final room?)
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
                              '${_building!.name} ${room.number}',
                              style: t.rowTitle.copyWith(color: c.onElectricity),
                            ),
                          ),
                          switch (_preview) {
                            Ready(value: final power) => FigureWithUnit(
                                figure: kwh(power.kwh),
                                unit: l10n.unitKwh,
                                style: t.figureM,
                                color: c.onElectricity,
                              ),
                            Failed() || NeedsLogin() => Icon(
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
                      busy: _saving,
                      onPressed: _preview is Ready ? _save : null,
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

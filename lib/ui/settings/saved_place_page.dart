import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/places/saved_places.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/places.dart';
import '../../state/saved_places.dart';
import 'settings_widgets.dart';

/// 常用地点的图标。
IconData placeIconData(PlaceIcon icon) => switch (icon) {
      PlaceIcon.home => Icons.home_rounded,
      PlaceIcon.lab => Icons.science_rounded,
      PlaceIcon.book => Icons.menu_book_rounded,
      PlaceIcon.ball => Icons.sports_basketball_rounded,
      PlaceIcon.work => Icons.work_rounded,
      PlaceIcon.cafe => Icons.local_cafe_rounded,
      PlaceIcon.star => Icons.star_rounded,
      PlaceIcon.pin => Icons.place_rounded,
    };

/// 常用地点的颜色，按序号取自主题令牌 [RucColors.placeHues]。
Color placeHue(BuildContext context, int i) {
  final hues = context.colors.placeHues;
  return hues[i.clamp(0, hues.length - 1)];
}

/// 列表里的方底图标。
Widget placeBadge(BuildContext context, SavedPlace place) =>
    SettingsCategoryIcon(color: placeHue(context, place.hue), icon: placeIconData(place.icon));

/// 右边那一列：地点名与备注，「立德楼 7 层」。
String placeSummary(SavedPlace place) =>
    [?place.spot?.name, if (place.note case final n? when n.isNotEmpty) n].join(' ');

/// 添加或修改一项常用地点。宿舍那一项只改外观，地点跟着电费绑定的房间。
class SavedPlacePage extends ConsumerStatefulWidget {
  const SavedPlacePage({super.key, this.initial, this.dormRoom});

  /// 改哪一项；添加时为空。
  final SavedPlace? initial;

  /// 宿舍那一项：绑定的房间整串（「知行3号楼-532」）。
  final String? dormRoom;

  @override
  ConsumerState<SavedPlacePage> createState() => _SavedPlacePageState();
}

/// 搜出来的一个候选。
class _Candidate {
  const _Candidate(this.spot, this.sub);

  final SavedSpot spot;
  final String? sub;
}

class _SavedPlacePageState extends ConsumerState<SavedPlacePage> {
  late final _label = TextEditingController(text: widget.initial?.label ?? '');
  late final _query = TextEditingController();
  late final _note = TextEditingController(text: widget.initial?.note ?? '');
  late PlaceIcon _icon = widget.initial?.icon ?? PlaceIcon.pin;
  late int _hue = widget.initial?.hue ?? 5;

  /// 用户自己挑过图标或颜色以后，改名字不再换默认外观。
  late bool _picked = widget.initial != null;
  late SavedSpot? _spot = widget.initial?.spot;
  List<_Candidate> _results = const [];
  Timer? _debounce;
  var _searching = 0;

  bool get _dorm => widget.initial?.isDorm ?? false;

  @override
  void dispose() {
    _debounce?.cancel();
    _label.dispose();
    _query.dispose();
    _note.dispose();
    super.dispose();
  }

  void _named(String label) {
    if (_picked) return setState(() {});
    final (icon, hue) = defaultLook(label);
    setState(() {
      _icon = icon;
      _hue = hue;
    });
  }

  /// 先查校内地点表（本机），填了高德 Key 再接高德的输入提示。停手 400 ms 才查高德，
  /// 输入提示每月有额度。
  void _search(String text) {
    _debounce?.cancel();
    final q = text.trim();
    if (q.isEmpty) return setState(() => _results = const []);
    final run = ++_searching;
    () async {
      final table = await ref.read(campusPlacesProvider.future);
      if (!mounted || run != _searching) return;
      final l10n = L10n.of(context);
      final local = [
        for (final p in table.match(q, limit: 5))
          _Candidate(SavedSpot(name: p.name, location: p.location, campusId: p.id), l10n.savedPlaceCampus(p.category)),
      ];
      setState(() => _results = local);
      _debounce = Timer(const Duration(milliseconds: 400), () async {
        final key = ref.read(amapKeyProvider).value;
        if (key == null) return;
        try {
          final tips = await ref.read(amapClientFactoryProvider)(key).inputTips(q, near: table.center);
          if (!mounted || run != _searching) return;
          final names = {for (final c in local) c.spot.name};
          setState(() => _results = [
                ...local,
                for (final t in tips.take(6))
                  if (!names.contains(t.name))
                    _Candidate(SavedSpot(name: t.name, location: t.location, poiId: t.id.isEmpty ? null : t.id), t.address),
              ]);
        } on Object {
          // 高德查不到（没网、Key 不对）就只给校内的。
        }
      });
    }();
  }

  bool get _ready => _dorm || (_label.text.trim().isNotEmpty && _spot != null);

  Future<void> _save() async {
    final notifier = ref.read(savedPlacesProvider.notifier);
    final note = _note.text.trim();
    final place = SavedPlace(
      id: widget.initial?.id ?? notifier.nextId(),
      label: _dorm ? SavedPlace.dormLabel : _label.text.trim(),
      icon: _icon,
      hue: _hue,
      spot: _dorm ? null : _spot,
      note: _dorm || note.isEmpty ? null : note,
    );
    await notifier.save(place);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final l10n = L10n.of(context);
    final place = widget.initial!;
    final go = await showRucConfirm(
      context,
      title: l10n.savedPlaceDelete,
      body: l10n.savedPlaceDeleteBody(place.label),
      confirm: l10n.savedPlaceDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!go || !mounted) return;
    await ref.read(savedPlacesProvider.notifier).delete(place.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final hue = placeHue(context, _hue);
    final hasKey = ref.watch(amapKeyProvider).value != null;
    final suggestions = l10n.savedPlaceSuggest.split(',');
    final taken = {for (final p in ref.watch(savedPlacesProvider)) p.label};
    final dormBound = ref.watch(resolvedPlacesProvider).value?.any((p) => p.isDorm) ?? false;

    Widget field(TextEditingController controller, String hint, {ValueChanged<String>? onChanged, Widget? leading}) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Row(
              children: [
                if (leading != null) ...[leading, const SizedBox(width: Gap.s)],
                Expanded(
                  child: TextField(
                    controller: controller,
                    onChanged: onChanged,
                    style: t.body.copyWith(color: c.textPrimary),
                    decoration: InputDecoration.collapsed(hintText: hint, hintStyle: t.body.copyWith(color: c.textTertiary)),
                  ),
                ),
              ],
            ),
          ),
        );

    Widget check() => Icon(Icons.check_rounded, size: 22, color: c.textPrimary);

    return Scaffold(
      body: RucPage(
        title: widget.initial?.label ?? l10n.savedPlaceAdd,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: RucButton(label: l10n.savedPlaceSave, primary: true, onPressed: _ready ? _save : null),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          // 大图标与名称。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: Motion.of(context, Motion.press),
                  curve: Motion.pressCurve,
                  width: 56,
                  height: 56,
                  decoration: ShapeDecoration(color: hue, shape: rucShape(Radii.control)),
                  child: Icon(placeIconData(_icon), size: 30, color: SettingsHues.glyph, fill: 1),
                ),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Container(
                    decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.control)),
                    child: _dorm
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 15),
                            child: Text(SavedPlace.dormLabel, style: t.body.copyWith(color: c.textPrimary)),
                          )
                        : field(_label, l10n.savedPlaceNameHint, onChanged: _named),
                  ),
                ),
              ],
            ),
          ),
          if (widget.initial == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final s in suggestions)
                    // 绑了宿舍的，宿舍那一项已经有了，不再给「宿舍」。
                    if (!taken.contains(s) && !(s == SavedPlace.dormLabel && dormBound))
                      RucChip(
                        label: s,
                        selected: _label.text.trim() == s,
                        onPressed: () {
                          _label.text = s;
                          _named(s);
                        },
                      ),
                ],
              ),
            ),
          // 图标与颜色。
          SettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.s, Gap.xs),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final icon in PlaceIcon.values)
                      Expanded(
                        child: Semantics(
                          selected: icon == _icon,
                          label: l10n.savedPlaceIcon,
                          child: InkResponse(
                            radius: 22,
                            onTap: () => setState(() {
                              _icon = icon;
                              _picked = true;
                            }),
                            child: SizedBox(
                              height: 44,
                              child: Center(
                                child: AnimatedContainer(
                                  duration: Motion.of(context, Motion.press),
                                  curve: Motion.pressCurve,
                                  width: 36,
                                  height: 36,
                                  decoration: ShapeDecoration(
                                    color: icon == _icon ? c.surfaceMuted : Colors.transparent,
                                    shape: rucShape(Radii.inner),
                                  ),
                                  child: Icon(placeIconData(icon), size: 22, color: icon == _icon ? hue : c.textSecondary, fill: 1),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.s),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var i = 0; i < placeHueCount; i++)
                      Expanded(
                        child: Semantics(
                          selected: i == _hue,
                          label: l10n.savedPlaceColor,
                          child: RucPressScale(
                            scale: 0.90,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                if (i != _hue) HapticFeedback.selectionClick();
                                setState(() {
                                  _hue = i;
                                  _picked = true;
                                });
                              },
                              child: SizedBox(
                                height: 44,
                                child: Center(
                                  child: AnimatedContainer(
                                    duration: Motion.of(context, Motion.press),
                                    curve: Motion.pressCurve,
                                    width: 32,
                                    height: 32,
                                    padding: const EdgeInsets.all(2.5),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: i == _hue ? placeHue(context, i) : Colors.transparent,
                                        width: 2,
                                      ),
                                    ),
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: placeHue(context, i),
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (_dorm)
            SettingsGroup(
              label: l10n.savedPlaceWhere,
              footer: widget.dormRoom == null ? null : l10n.savedPlaceDormFrom(widget.dormRoom!),
              children: [
                SettingsTile(title: widget.initial?.spot?.name ?? '', trailing: check()),
              ],
            )
          else ...[
            SettingsGroup(
              label: l10n.savedPlaceWhere,
              footer: hasKey ? null : l10n.savedPlaceNoKey,
              children: [
                field(
                  _query,
                  l10n.savedPlaceSearchHint,
                  onChanged: _search,
                  leading: Icon(Icons.search_rounded, size: 20, color: c.textTertiary),
                ),
                // 已选的那一个不在搜索结果里时，放在最上面。
                if (_spot case final spot? when !_results.any((r) => r.spot.name == spot.name))
                  SettingsTile(title: spot.name, trailing: check()),
                for (final r in _results)
                  SettingsTile(
                    title: r.spot.name,
                    subtitle: r.sub,
                    trailing: _spot?.name == r.spot.name ? check() : const SizedBox(width: 20),
                    onTap: () => setState(() => _spot = r.spot),
                  ),
              ],
            ),
            SettingsGroup(
              children: [field(_note, l10n.savedPlaceNoteHint, leading: Text(l10n.savedPlaceNote, style: t.rowTitle))],
            ),
            if (widget.initial != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, 0),
                child: RucButton(label: l10n.savedPlaceDelete, onPressed: _delete),
              ),
          ],
        ],
      ),
    );
  }
}

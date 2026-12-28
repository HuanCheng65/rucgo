import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mailbox.dart';
import '../../state/mailbox.dart';
import 'mail_tile.dart';

/// 光标前面垫的一个看不见的字：输入框空着时按退格，系统才会告诉我们。
const _pad = '\u200b';

/// 一栏收件人：填好的各是一个小块，后面接着打字；打字时下面列出常来往的人。
///
/// 打完按空格、逗号、回车或离开这一栏就成为小块。[pending] 是还没成块的字。
class MailPeopleField extends ConsumerStatefulWidget {
  const MailPeopleField({
    super.key,
    required this.label,
    required this.people,
    required this.onChanged,
    this.trailing,
    this.autofocus = false,
  });

  final String label;
  final List<MailPerson> people;
  final ValueChanged<List<MailPerson>> onChanged;
  final Widget? trailing;
  final bool autofocus;

  @override
  ConsumerState<MailPeopleField> createState() => MailPeopleFieldState();
}

/// 一个小块和它的进出：1 是在那里，倒着放是离开。
class _Chip {
  _Chip(this.person, this.shown);

  MailPerson person;
  final AnimationController shown;
  bool leaving = false;
}

class MailPeopleFieldState extends ConsumerState<MailPeopleField> with TickerProviderStateMixin {
  final _text = TextEditingController(text: _pad);
  final _focus = FocusNode();
  final _link = LayerLink();
  final _overlay = OverlayPortalController();
  double _width = 300;

  /// 建议那张单子的进出，与它最后列着的几个人：收起的途中照原样画。
  late final _drop = AnimationController(vsync: this, duration: Motion.press);
  late final _dropped = CurvedAnimation(parent: _drop, curve: Motion.pressCurve, reverseCurve: Motion.pressCurve.flipped);
  bool _open = false;
  List<MailPerson> _hits = const [];

  /// 画着的小块，刚删掉的还在里面收着。
  late var _chips = [for (final p in widget.people) _Chip(p, _shown(1))];

  AnimationController _shown(double value) =>
      AnimationController(vsync: this, duration: Motion.enter, reverseDuration: Motion.exit, value: value);

  String get pending => _text.text.replaceAll(_pad, '').trim();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
    _drop.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && !_open) _overlay.hide();
    });
  }

  @override
  void didUpdateWidget(MailPeopleField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final reduced = Motion.reduced(context);
    final next = <_Chip>[];
    final rest = [..._chips];
    for (final p in widget.people) {
      final i = rest.indexWhere((x) => x.person.same(p.address));
      if (i < 0) {
        next.add(_Chip(p, _shown(0)..forward()));
        continue;
      }
      // 前面剩下的是删掉的，留在原来的位置收起。
      next.addAll(rest.take(i));
      final kept = rest[i]..person = p;
      if (kept.leaving) {
        kept.leaving = false;
        kept.shown.forward();
      }
      next.add(kept);
      rest.removeRange(0, i + 1);
    }
    next.addAll(rest);
    final here = {for (final p in widget.people) p.address.toLowerCase()};
    for (final chip in [...next]) {
      if (chip.leaving || here.contains(chip.person.address.toLowerCase())) continue;
      if (reduced) {
        next.remove(chip);
        chip.shown.dispose();
        continue;
      }
      chip.leaving = true;
      chip.shown.reverse().whenCompleteOrCancel(() {
        if (!mounted || !chip.leaving) return;
        setState(() => _chips.remove(chip));
        chip.shown.dispose();
      });
    }
    _chips = next;
  }

  @override
  void dispose() {
    for (final chip in _chips) {
      chip.shown.dispose();
    }
    _dropped.dispose();
    _drop.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocus() {
    // 点建议也会让这一栏失去焦点，等点击落定再收。
    if (!_focus.hasFocus) {
      Future<void>.delayed(const Duration(milliseconds: 150), () {
        if (mounted && !_focus.hasFocus) commit();
      });
    }
    setState(() {});
    _sync();
  }

  void _clear() => _text.value = const TextEditingValue(text: _pad, selection: TextSelection.collapsed(offset: 1));

  /// 把打着的字变成小块。写得不完整的留着，返回假。
  bool commit() {
    final text = pending;
    if (text.isEmpty) return true;
    final people = parseMailPeople(text, ref.read(mailContactsProvider));
    if (people == null) return false;
    _clear();
    _add(people);
    return true;
  }

  void _add(List<MailPerson> people) {
    final fresh = [for (final p in people) if (!widget.people.any((x) => x.same(p.address))) p];
    if (fresh.isNotEmpty) widget.onChanged([...widget.people, ...fresh]);
    _sync();
  }

  void _onText(String value) {
    if (!value.startsWith(_pad)) {
      // 退到了最前面：删掉前一个人。
      final rest = value.replaceAll(_pad, '');
      _text.value = TextEditingValue(text: '$_pad$rest', selection: const TextSelection.collapsed(offset: 1));
      if (rest.isEmpty && widget.people.isNotEmpty) {
        HapticFeedback.selectionClick();
        widget.onChanged(widget.people.sublist(0, widget.people.length - 1));
      }
    } else if (RegExp(r'[,，;；\s]$').hasMatch(value)) {
      commit();
    }
    setState(() {});
    _sync();
  }

  List<MailPerson> get _matches => [
        for (final p in ref.read(mailContactsProvider))
          if (matchesPerson(p, pending) && !widget.people.any((x) => x.same(p.address))) p,
      ].take(4).toList();

  void _sync() {
    final show = _focus.hasFocus && pending.isNotEmpty && _matches.isNotEmpty;
    if (show) _hits = _matches;
    if (show == _open) return;
    _open = show;
    if (show) {
      _overlay.show();
      _drop.forward();
    } else {
      _drop.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _width = constraints.maxWidth;
          return CompositedTransformTarget(
            link: _link,
            child: OverlayPortal(
              controller: _overlay,
              overlayChildBuilder: (context) => _suggestions(context),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 52,
                    height: 48,
                    child: Align(alignment: AlignmentDirectional.centerStart, child: Text(widget.label, style: t.label)),
                  ),
                  const SizedBox(width: Gap.s),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _focus.requestFocus,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: RucResize(
                          alignment: Alignment.topLeft,
                          child: Wrap(
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final chip in _chips)
                                _ChipEntry(
                                  key: ObjectKey(chip),
                                  chip: chip,
                                  child: _PersonChip(
                                    person: chip.person,
                                    onRemove: () => widget.onChanged([
                                      for (final x in widget.people) if (!x.same(chip.person.address)) x,
                                    ]),
                                  ),
                                ),
                              IntrinsicWidth(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(minWidth: _focus.hasFocus ? 48 : 8, minHeight: 36),
                                  child: Center(
                                    child: Semantics(
                                      label: widget.label,
                                      child: TextField(
                                        controller: _text,
                                        focusNode: _focus,
                                        autofocus: widget.autofocus,
                                        style: t.rowTitle,
                                        keyboardType: TextInputType.emailAddress,
                                        autocorrect: false,
                                        textInputAction: TextInputAction.next,
                                        onChanged: _onText,
                                        onSubmitted: (_) => commit(),
                                        decoration: const InputDecoration.collapsed(hintText: null),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  ?widget.trailing,
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _suggestions(BuildContext context) {
    final reduced = Motion.reduced(context);
    final c = context.colors;
    final t = context.type;
    return CompositedTransformFollower(
      link: _link,
      targetAnchor: Alignment.bottomLeft,
      offset: const Offset(-Gap.s, Gap.s),
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: _width + Gap.l,
          child: AnimatedBuilder(
            animation: _dropped,
            builder: (context, child) {
              final v = _dropped.value;
              return IgnorePointer(
                ignoring: !_open,
                child: Opacity(
                  opacity: v,
                  child: Transform.translate(offset: Offset(0, reduced ? 0 : (v - 1) * 6), child: child),
                ),
              );
            },
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: rucShape(Radii.card),
                shadows: [BoxShadow(color: c.textPrimary.withValues(alpha: 0.12), blurRadius: 24, offset: const Offset(0, 8))],
              ),
              child: Material(
                color: c.surface,
                shape: rucShape(Radii.card),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                  // 一边打字一边变长变短，外框快快跟上。
                  child: RucResize(
                    fast: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final p in _hits)
                          InkWell(
                            key: ValueKey(p.address),
                            canRequestFocus: false,
                            onTap: () {
                              _clear();
                              _add([p]);
                              _focus.requestFocus();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s),
                              child: Row(
                                children: [
                                  MailAvatar(person: p, size: 34),
                                  const SizedBox(width: Gap.m),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(p.label, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                                        if (p.name.isNotEmpty)
                                          Text(p.address, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 小块的进出：来的时候从小长出来，走的时候收窄、淡掉，后面的跟上来。右边的间距算在里面，
/// 一起收掉。
class _ChipEntry extends StatefulWidget {
  const _ChipEntry({super.key, required this.chip, required this.child});

  final _Chip chip;
  final Widget child;

  @override
  State<_ChipEntry> createState() => _ChipEntryState();
}

class _ChipEntryState extends State<_ChipEntry> {
  late final _curve = CurvedAnimation(
    parent: widget.chip.shown,
    curve: Motion.enterCurve,
    reverseCurve: Motion.backCurve,
  );

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _curve,
        builder: (context, child) {
          final t = _curve.value;
          final leaving = widget.chip.leaving;
          return IgnorePointer(
            ignoring: leaving,
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: leaving ? t : 1,
              heightFactor: 1,
              child: Opacity(
                opacity: t,
                child: Transform.scale(
                  scale: Motion.reduced(context) ? 1 : 0.92 + 0.08 * t,
                  alignment: Alignment.centerLeft,
                  child: child,
                ),
              ),
            ),
          );
        },
        child: Padding(padding: const EdgeInsets.only(right: 6), child: widget.child),
      );
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({required this.person, required this.onRemove});

  final MailPerson person;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: person.address,
      child: Material(
        color: c.surface,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.only(left: Gap.m),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(person.label, style: context.type.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              Semantics(
                button: true,
                label: L10n.of(context).mailRemovePerson(person.label),
                child: RucPressScale(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onRemove,
                    child: SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(Icons.close_rounded, size: 15, color: c.textTertiary),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

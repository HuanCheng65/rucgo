import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/repair.dart';
import '../../state/smartcard.dart';
import '../../systems/repair/repair.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../card/electricity_page.dart' show dormLabel;
import '../failure.dart';
import 'repair_common.dart';
import 'repair_detail_page.dart';

/// 填一张报修表。栏目、选项、必填与提示都照学校的表单定义现画，见 [RepairForm]。
///
/// - 学工号、姓名不显示，提交时照个人信息带上；手机、邮箱等预填、可改，放在最后一块。
/// - 地点栏给两个现成的地点（电费里绑定的宿舍、上次报修的地点），描述栏按所选的
///   类型给几句常用说法。对不上就不给，那一栏照常可填。
/// - 没填完时提交键变淡；按下滚到第一项没填的并标红。填完了先确认一次：提交后撤不回。
/// - 中途返回存为本机草稿，提交成功后删掉。
/// - 表里有不认识的控件时，整张表交给网页（[UnsupportedRepairForm]）。
class RepairFormPage extends ConsumerStatefulWidget {
  const RepairFormPage({super.key, required this.kind});

  final RepairKind kind;

  @override
  ConsumerState<RepairFormPage> createState() => _RepairFormPageState();
}

class _RepairFormPageState extends ConsumerState<RepairFormPage> {
  late final RepairValues _values;
  final _controllers = <String, TextEditingController>{};
  final _keys = <String, GlobalKey>{};

  /// 按过提交以后还没填的那几栏，画红框。用户填了哪一栏就去掉哪一栏。
  final _flagged = <String>{};

  /// 正在上传的照片数，按栏。
  final _uploading = <String, int>{};
  bool _submitting = false;

  /// 按过提交后还差的那几栏，写在提交键上方：提示条会盖住提交键。
  String? _missing;

  /// 已经提交成功：返回时不再存草稿。
  bool _done = false;

  /// 联系方式只在第一次拿到个人信息时预填，之后以用户改过的为准。
  bool _prefilled = false;

  @override
  void initState() {
    super.initState();
    final draft = ref.read(repairDraftsProvider)[widget.kind];
    _values = draft == null
        ? RepairValues()
        : RepairValues(text: {...draft.text}, photos: {for (final e in draft.photos.entries) e.key: [...e.value]});
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controller(RepairField field) => _controllers.putIfAbsent(field.name, () {
        final c = TextEditingController(text: _values.textOf(field));
        c.addListener(() {
          if (_values.textOf(field) == c.text) return;
          setState(() => _set(field, c.text));
        });
        return c;
      });

  GlobalKey _key(RepairField field) => _keys.putIfAbsent(field.name, GlobalKey.new);

  void _set(RepairField field, String value) {
    _values.text[field.name] = value;
    if (value.trim().isNotEmpty) _unflag(field);
  }

  /// 那一栏填上了：去掉红框，「还差」里也去掉它。
  void _unflag(RepairField field) {
    if (!_flagged.remove(field.name)) return;
    final l10n = L10n.of(context);
    final form = ref.read(repairSetupProvider(widget.kind)).requireValue.form;
    final left = [for (final f in form.fields) if (_flagged.contains(f.name)) f.label];
    _missing = left.isEmpty ? null : l10n.repairMissing(left.join(l10n.listSeparator));
  }

  /// 选项与建议改了值：输入框也跟着换。
  void _fill(RepairField field, String value) {
    setState(() => _set(field, value));
    final c = _controllers[field.name];
    if (c != null && c.text != value) {
      c.value = TextEditingValue(text: value, selection: TextSelection.collapsed(offset: value.length));
    }
  }

  void _prefill(RepairSetup setup) {
    if (_prefilled) return;
    _prefilled = true;
    for (final f in setup.form.contacts) {
      final key = switch (f.control) {
        'MobilePhone' => 'mobilePhone',
        'OfficePhone' => 'officePhone',
        'Email' => 'email',
        _ => throw StateError('${f.control} 不是联系方式'),
      };
      _values.text.putIfAbsent(f.name, () => setup.identity.contacts[key]!);
    }
  }

  /// 返回时：填过东西就存草稿，没填过的删掉旧草稿。
  void _leave(RepairForm form) {
    if (_done) return;
    final drafts = ref.read(repairDraftsProvider.notifier);
    if (_values.touched(form)) {
      drafts.save(widget.kind, _values.withoutContacts(form));
      ScaffoldMessenger.of(context).showRucSnackBar(L10n.of(context).repairDraftSaved);
    } else {
      drafts.remove(widget.kind);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final setup = ref.watch(repairSetupProvider(widget.kind));
    final title = repairFormTitle(l10n, widget.kind);

    // 表里有本应用不认识的控件：整张表交给网页，不做半套。
    ref.listen(repairSetupProvider(widget.kind), (_, next) {
      if (next case AsyncError(error: UnsupportedRepairForm())) {
        final navigator = Navigator.of(context);
        navigator.pop();
        openInApp(navigator.context, widget.kind.webUrl, title, refresh: [repairTicketsProvider]);
      }
    });

    return Scaffold(
      body: RucAsyncPage(
        title: title,
        value: setup,
        // 表定义取失败时那个错误留在缓存里，要连它一起作废，重试才会再取。
        onRetry: () => ref
          ..invalidate(repairFormProvider(widget.kind))
          ..invalidate(repairSetupProvider(widget.kind)),
        data: (setup) {
          _prefill(setup);
          return PopScope(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) _leave(setup.form);
            },
            child: _form(context, setup),
          );
        },
      ),
    );
  }

  Widget _form(BuildContext context, RepairSetup setup) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final form = setup.form;
    final complete = missingFields(form, _values).isEmpty && _uploading.values.every((n) => n == 0);

    return RucPage(
      title: repairFormTitle(l10n, widget.kind),
      padding: const EdgeInsets.only(bottom: Gap.l),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      bottomBar: Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 报修还没用真实账号提交过：只在提交这一步提醒一句，平时浏览看不到。
            Padding(
              padding: const EdgeInsets.only(bottom: Gap.xs),
              child: Text(
                l10n.repairTesting,
                style: t.rowMeta.copyWith(color: c.textTertiary),
                textAlign: TextAlign.center,
              ),
            ),
            // 平时写受理时间；按过提交、还有没填的，换成还差哪几项。
            if (_missing != null || form.department.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.s + 2),
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
                  child: Text(
                    _missing ?? l10n.repairOfficeHours(form.department),
                    key: ValueKey(_missing),
                    style: t.rowMeta.copyWith(color: _missing == null ? c.textTertiary : c.brand),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            // 没填完也能按：按了才知道还差什么。所以不交 null 给按钮，自己淡下去。
            AnimatedOpacity(
              opacity: complete || _submitting ? 1 : 0.4,
              duration: Motion.press,
              curve: Motion.pressCurve,
              child: RucButton(
                label: l10n.repairSubmit,
                primary: true,
                busy: _submitting,
                onPressed: () => _submit(setup),
              ),
            ),
          ],
        ),
      ),
      children: [
        for (final field in form.body) _card(context, form, field),
        if (form.contacts.isNotEmpty) _contacts(context, form),
      ],
    );
  }

  /// 一栏一张白卡片：名字（选填的标「选填」）、学校的提示、控件。没填的标红框。
  Widget _card(BuildContext context, RepairForm form, RepairField field) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final flagged = _flagged.contains(field.name);
    if (field.type == RepairFieldType.dateTime) return _timeCard(context, field, flagged);

    return AnimatedContainer(
      key: _key(field),
      duration: Motion.enter,
      curve: Motion.enterCurve,
      margin: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s + 2),
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m + 2, Gap.l, Gap.l),
      decoration: ShapeDecoration(
        color: c.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.card),
          side: BorderSide(color: flagged ? c.brand : c.surface, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(field.label, style: t.label)),
              if (!field.required) Text(l10n.repairOptional, style: t.rowMeta.copyWith(color: c.textTertiary)),
            ],
          ),
          if (field.help.isNotEmpty) ...[
            const SizedBox(height: Gap.xs),
            Text(field.help, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ],
          const SizedBox(height: Gap.m - 2),
          switch (field.type) {
            RepairFieldType.choice => Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final o in field.options)
                    RucChip(
                      label: o.label,
                      muted: true,
                      selected: _values.textOf(field) == o.value,
                      onPressed: () => _fill(field, o.value),
                    ),
                ],
              ),
            RepairFieldType.text => _textInput(context, form, field),
            RepairFieldType.longText => _longInput(context, form, field),
            RepairFieldType.files => _photos(context, field),
            RepairFieldType.identity || RepairFieldType.contact || RepairFieldType.dateTime =>
              throw StateError('${field.type} 不画成卡片'),
          },
        ],
      ),
    );
  }

  InputDecoration _decoration(BuildContext context, RepairField field) => InputDecoration.collapsed(
        hintText: field.placeholder.isEmpty ? null : field.placeholder,
        hintStyle: context.type.body.copyWith(color: context.colors.textTertiary),
      );

  Widget _suggestions(List<String> items, void Function(String) onTap) => Container(
        width: double.infinity,
        padding: const EdgeInsets.only(top: Gap.m - 2),
        child: Wrap(
          spacing: Gap.s - 2,
          runSpacing: Gap.s - 2,
          children: [
            for (final item in items) RucChip(label: item, muted: true, selected: false, onPressed: () => onTap(item)),
          ],
        ),
      );

  Widget _textInput(BuildContext context, RepairForm form, RepairField field) {
    final input = TextField(
      controller: _controller(field),
      style: context.type.body.copyWith(color: context.colors.textPrimary),
      decoration: _decoration(context, field),
      textInputAction: TextInputAction.next,
    );
    if (!isPlaceField(field)) return input;
    // 地点建议：电费里绑定的宿舍、上次报修的地点。取不到电费的就只给上次的。
    final dorm = ref.watch(dormPowerProvider).value?.dorm;
    final current = _values.textOf(field).trim();
    final places = <String>{?(dorm == null ? null : dormLabel(dorm)), ?ref.watch(repairLastPlaceProvider)}
      ..removeWhere((p) => p.trim().isEmpty || p == current);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        input,
        if (places.isNotEmpty) _suggestions(places.toList(), (p) => _fill(field, p)),
      ],
    );
  }

  Widget _longInput(BuildContext context, RepairForm form, RepairField field) {
    final l10n = L10n.of(context);
    final choice = form.body.where((f) => f.type == RepairFieldType.choice).firstOrNull;
    final phrases = choice == null ? const <String>[] : repairPhrases(l10n, widget.kind, _values.textOf(choice));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _controller(field),
          style: context.type.body.copyWith(color: context.colors.textPrimary),
          decoration: _decoration(context, field),
          minLines: 3,
          maxLines: null,
          keyboardType: TextInputType.multiline,
        ),
        RucExpand(
          open: phrases.isNotEmpty,
          builder: (_) => _suggestions(phrases, (p) {
            // 接在已写的后面，用逗号隔开。
            final before = _values.textOf(field).replaceAll(RegExp(r'[，。,.\s]+$'), '');
            _fill(field, before.isEmpty ? p : '$before，$p');
          }),
        ),
      ],
    );
  }

  /// 日期时间：一行，名字在左，取值在右，点开选日子再选时刻。
  Widget _timeCard(BuildContext context, RepairField field, bool flagged) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final value = parseRepairTime(_values.textOf(field));
    Future<void> pick() async {
      final now = DateTime.now();
      final initial = value ?? now;
      final day = await showRucDatePicker(
        context,
        initialDate: initial.isAfter(now) ? now : initial,
        firstDate: DateTime(now.year - 1),
        lastDate: now,
        confirm: l10n.hallNextStep,
        dismiss: l10n.actionCancel,
      );
      if (day == null || !context.mounted) return;
      final time = await showRucTimePicker(
        context,
        initialTime: TimeOfDay.fromDateTime(initial),
        confirm: l10n.actionDone,
        dismiss: l10n.actionCancel,
      );
      if (time == null) return;
      _fill(field, formatRepairTime(DateTime(day.year, day.month, day.day, time.hour, time.minute)));
    }

    return Container(
      key: _key(field),
      margin: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s + 2),
      child: Material(
        color: c.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.card),
          side: BorderSide(color: flagged ? c.brand : c.surface, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: RucFieldRow(
          label: field.label,
          value: value == null ? '' : _values.textOf(field),
          placeholder: field.required ? l10n.repairPickTime : l10n.repairOptional,
          onTap: pick,
        ),
      ),
    );
  }

  Widget _photos(BuildContext context, RepairField field) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final photos = _values.photosOf(field);
    final pending = _uploading[field.name] ?? 0;
    const size = 72.0;
    Widget tile({required Widget child}) => SizedBox.square(
          dimension: size,
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(Radii.control),
            child: ColoredBox(color: c.surfaceMuted, child: child),
          ),
        );
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final photo in photos)
          Stack(
            clipBehavior: Clip.none,
            children: [
              tile(child: Image.file(File(photo.path), fit: BoxFit.cover, width: size, height: size, cacheWidth: 216)),
              Positioned(
                top: -Gap.s,
                right: -Gap.s,
                child: Semantics(
                  button: true,
                  label: l10n.repairRemovePhoto,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _values.photos[field.name] = [...photos]..remove(photo)),
                    child: SizedBox.square(
                      dimension: 44,
                      child: Center(
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(color: c.scrim, shape: BoxShape.circle),
                          child: Icon(Icons.close_rounded, size: 14, color: c.surface),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        for (var i = 0; i < pending; i++)
          tile(child: const Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
        Semantics(
          button: true,
          label: l10n.repairAddPhoto,
          child: RucPressScale(
            child: GestureDetector(
              onTap: () => _addPhoto(field),
              child: tile(child: Icon(Icons.photo_camera_outlined, size: 24, color: c.textSecondary)),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _addPhoto(RepairField field) async {
    final l10n = L10n.of(context);
    final source = await showRucSheet<ImageSource>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: l10n.repairAddPhoto,
        children: [
          RucSheetGroup(children: [
            RucSheetOption(
              label: l10n.repairFromGallery,
              icon: Icons.photo_library_outlined,
              onTap: () => Navigator.of(sheet).pop(ImageSource.gallery),
            ),
            RucSheetOption(
              label: l10n.repairTakePhoto,
              icon: Icons.photo_camera_outlined,
              onTap: () => Navigator.of(sheet).pop(ImageSource.camera),
            ),
          ]),
        ],
      ),
    );
    if (source == null || !mounted) return;
    // 手机照片动辄十几兆，压到长边 2048、JPEG 85 再传。
    final picked = await ImagePicker().pickImage(source: source, maxWidth: 2048, maxHeight: 2048, imageQuality: 85);
    if (picked == null || !mounted) return;

    final name = picked.name;
    final dot = name.lastIndexOf('.');
    final ext = dot < 0 ? '' : name.substring(dot).toLowerCase();
    final images = [for (final e in field.accept) if (const ['.jpg', '.jpeg', '.png', '.gif'].contains(e)) e];
    if (!field.accept.contains(ext)) {
      await showRucNotice(context,
          title: l10n.repairUploadFailed,
          body: l10n.repairPhotoType(images.map((e) => e.substring(1).toUpperCase()).join(l10n.listSeparator)),
          close: l10n.actionClose);
      return;
    }
    final max = field.maxBytes;
    if (max != null && await picked.length() > max) {
      if (!mounted) return;
      await showRucNotice(context,
          title: l10n.repairUploadFailed, body: l10n.repairPhotoTooLarge('${max >> 20} MB'), close: l10n.actionClose);
      return;
    }

    setState(() => _uploading.update(field.name, (n) => n + 1, ifAbsent: () => 1));
    final result = await AsyncValue.guard(() => ref.read(repairRepositoryProvider).upload(picked.path, name));
    if (!mounted) return;
    setState(() => _uploading.update(field.name, (n) => n - 1));
    switch (result) {
      case AsyncData(:final value):
        setState(() {
          _values.photos[field.name] = [..._values.photosOf(field), RepairPhoto(path: picked.path, stored: value)];
          _unflag(field);
        });
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        await showRucNotice(context, title: l10n.repairUploadFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  /// 联系方式：一块，名字在左、输入在右。
  Widget _contacts(BuildContext context, RepairForm form) {
    final c = context.colors;
    final t = context.type;
    final fields = form.contacts;
    return Container(
      margin: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s + 2),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        children: [
          for (final (i, f) in fields.indexed) ...[
            if (i > 0) Divider(height: 0.5, thickness: 0.5, color: c.border, indent: Gap.l),
            AnimatedContainer(
              key: _key(f),
              duration: Motion.enter,
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(Radii.card),
                  side: BorderSide(color: _flagged.contains(f.name) ? c.brand : Colors.transparent, width: 2),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: Gap.l),
              constraints: const BoxConstraints(minHeight: 52),
              child: Row(
                children: [
                  SizedBox(width: 84, child: Text(f.label, style: t.rowTitle.copyWith(color: c.textSecondary))),
                  Expanded(
                    child: TextField(
                      controller: _controller(f),
                      textAlign: TextAlign.end,
                      style: t.body.copyWith(color: c.textPrimary),
                      keyboardType: f.control == 'Email' ? TextInputType.emailAddress : TextInputType.phone,
                      inputFormatters: f.control == 'Email' ? const [] : [FilteringTextInputFormatter.allow(RegExp(r'[0-9\-+ ]'))],
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: Gap.m),
                        hintText: f.required ? null : L10n.of(context).repairOptional,
                        hintStyle: t.body.copyWith(color: c.textTertiary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _submit(RepairSetup setup) async {
    final l10n = L10n.of(context);
    final form = setup.form;
    if (_uploading.values.any((n) => n > 0)) return;
    final missing = missingFields(form, _values);
    if (missing.isNotEmpty) {
      setState(() {
        _flagged
          ..clear()
          ..addAll([for (final f in missing) f.name]);
        _missing = l10n.repairMissing([for (final f in missing) f.label].join(l10n.listSeparator));
      });
      FocusScope.of(context).unfocus();
      final target = _keys[missing.first.name]?.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target,
            alignment: 0.2, duration: Motion.reduced(context) ? Duration.zero : Motion.page, curve: Motion.pageCurve);
      }
      return;
    }

    final ok = await showRucConfirm(
      context,
      title: l10n.repairSubmit,
      body: l10n.repairSubmitBody(form.department),
      confirm: l10n.repairSubmit,
      dismiss: l10n.repairBackToEdit,
    );
    if (!ok || !mounted) return;

    setState(() => _submitting = true);
    final submittedAt = DateTime.now();
    final repo = ref.read(repairRepositoryProvider);
    final result = await AsyncValue.guard(() async {
      await repo.submit(
        widget.kind,
        startBody(form: form, values: _values, identity: setup.identity, route: setup.route),
      );
    });
    if (!mounted) return;
    switch (result) {
      case AsyncData():
        _done = true;
        await rememberRepairSubmitted(ref);
        await ref.read(repairDraftsProvider.notifier).remove(widget.kind);
        final place = form.body.where(isPlaceField).firstOrNull;
        if (place != null) await rememberRepairPlace(ref, _values.textOf(place).trim());
        // 提交接口不回单号：重取我的报修，找刚交的这一单推进详情页。
        final tickets = await AsyncValue.guard(() => ref.refresh(repairTicketsProvider.future));
        if (!mounted) return;
        final mine = tickets.value
            ?.where((t) => t.kind == widget.kind && !t.created.isBefore(submittedAt.subtract(const Duration(minutes: 5))))
            .firstOrNull;
        final navigator = Navigator.of(context);
        if (mine != null) {
          navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => RepairDetailPage(ticket: mine)));
        } else {
          final messenger = ScaffoldMessenger.of(context);
          navigator.pop();
          messenger.showRucSnackBar(l10n.repairSubmitted);
        }
      case AsyncError(error: SessionExpired(:final system)):
        setState(() => _submitting = false);
        await signIn(context, ref, system);
      case AsyncError(:final error):
        setState(() => _submitting = false);
        // 学校的说法原样给出。
        await showRucNotice(context,
            title: l10n.repairSubmitFailed,
            body: error is RepairRejected ? error.message : errorReason(l10n, error),
            close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }
}

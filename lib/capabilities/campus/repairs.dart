/// 提交报修。栏目、选项、必填都按学校此刻的表来，见 systems/repair/repair.dart。
library;

import 'dart:io';

import '../../actions/statement.dart';
import '../../state/campus_actions.dart';
import '../../state/repair.dart';
import '../../systems/repair/repair.dart';
import '../capability.dart';
import 'common.dart';

/// [photo] 按编号取应用选过的图（media.pick），不是它的为空。
List<Capability> repairCapabilities(CampusData data, Future<File?> Function(String caller, String id) photo) {
  RepairKind kindOf(Map<String, Object?> a) {
    final name = a.need<String>('kind');
    return RepairKind.values.where((k) => k.name == name).firstOrNull ??
        (throw invalid('kind 只能是 ${[for (final k in RepairKind.values) k.name].join('、')}'));
  }

  // 应用给的值按表核对：文字、选项存进 text，图的编号单放（确认之后才上传）。
  (Map<String, String> text, Map<String, List<String>> photos) read(RepairSetup setup, Map<String, Object?> given) {
    final fields = {for (final f in setup.form.fields) if (f.type != RepairFieldType.identity) f.name: f};
    final unknown = [for (final k in given.keys) if (!fields.containsKey(k)) k];
    if (unknown.isNotEmpty) throw invalid('表里没有 ${unknown.join('、')} 这一栏');
    // 联系方式没给的用学校登记的。
    final text = {
      for (final f in setup.form.contacts)
        if ((setup.identity.contacts[f.name] ?? '').isNotEmpty) f.name: setup.identity.contacts[f.name]!,
    };
    final photos = <String, List<String>>{};
    for (final MapEntry(:key, :value) in given.entries) {
      final f = fields[key]!;
      if (value == null) continue;
      if (f.type == RepairFieldType.files) {
        photos[key] = textsArg(given, key);
        continue;
      }
      if (value is! String) throw invalid('「${f.label}」要是文字');
      final v = value.trim();
      if (v.isEmpty) continue;
      if (f.type == RepairFieldType.choice && !f.options.any((o) => o.value == v)) {
        throw invalid('「${f.label}」的可选值是 ${[for (final o in f.options) '${o.value}（${o.label}）'].join('、')}');
      }
      if (f.type == RepairFieldType.dateTime && parseRepairTime(v) == null) {
        throw invalid('「${f.label}」要写成 YYYY-MM-DD HH:mm');
      }
      text[key] = v;
    }
    final missing = [
      for (final f in fields.values)
        if (f.required && (f.type == RepairFieldType.files ? (photos[f.name] ?? const []).isEmpty : !text.containsKey(f.name)))
          '${f.name}（${f.label}）',
    ];
    if (missing.isNotEmpty) throw invalid('还有必填的栏没给：${missing.join('、')}');
    return (text, photos);
  }

  return [
    Capability(
      name: 'repair.form.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'repair:read',
      description: '一张报修表 {kind}（network 网络、card 校园卡、billing 网费）要填什么：{name, description, department, '
          'fields: [{name, label, type, required, help, options: [{label, value}], filled}]}。type 是 choice、text、longText、'
          'dateTime、files 或 contact（手机等联系方式）；filled 为 true 的联系方式学校已有登记，提交时不给就用登记的。',
      run: (caller, a) {
        final kind = kindOf(a);
        return school(() async {
          final setup = await data.get(repairSetupProvider(kind).future);
          return {
            'name': setup.form.name,
            'description': setup.form.description,
            'department': setup.form.department,
            'fields': [
              for (final f in setup.form.fields)
                if (f.type != RepairFieldType.identity)
                  {
                    'name': f.name,
                    'label': f.label,
                    'type': f.type.name,
                    'required': f.required,
                    'help': f.help.isEmpty ? f.placeholder : f.help,
                    'options': [
                      for (final o in f.options) {'label': o.label, 'value': o.value},
                    ],
                    'filled': f.type == RepairFieldType.contact && (setup.identity.contacts[f.name] ?? '').isNotEmpty,
                  },
            ],
          };
        });
      },
    ),
    Capability(
      name: 'repair.submit',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'repair:submit',
      verb: '提交',
      description: '提交报修 {kind, values}，用户在确认卡上点头才提交，提交后不能撤回。values 按 repair.form.get 的 name 给：'
          'choice 给选项的 value，dateTime 写 YYYY-MM-DD HH:mm，files 给 media.pick 的 id 数组。',
      summarize: (a) {
        final kind = kindOf(a);
        final given = objectArg(a, 'values');
        return school(() async {
          final setup = await data.get(repairSetupProvider(kind).future);
          final (text, photos) = read(setup, given);
          final department = setup.form.department;
          return [
            '提交「${setup.form.name}」${department.isEmpty ? '' : '给$department'}',
            for (final f in setup.form.fields)
              if (f.type == RepairFieldType.files)
                if (photos[f.name] case final list? when list.isNotEmpty) '${f.label}：${list.length} 张' else ...[]
              else if (text[f.name] case final v?)
                '${f.label}：${clipText(switch (f.type) {
                  RepairFieldType.choice => f.options.firstWhere((o) => o.value == v).label,
                  _ => v,
                }, 500)}',
          ].join('\n');
        });
      },
      run: (caller, a) async {
        final kind = kindOf(a);
        final given = objectArg(a, 'values');
        final (setup, repo, files, text) = await school(() async {
          final setup = await data.get(repairSetupProvider(kind).future);
          final (text, photos) = read(setup, given);
          final files = <String, List<File>>{};
          for (final MapEntry(:key, :value) in photos.entries) {
            final field = setup.form.fields.firstWhere((f) => f.name == key);
            for (final id in value) {
              final file = await photo(caller.id, id) ?? (throw invalid('没有图片 $id'));
              // 选的图都存成 JPEG。
              if (field.accept.isNotEmpty && !field.accept.any((e) => e == '.jpg' || e == '.jpeg')) {
                throw CapabilityError(CapabilityError.notAvailable, '「${field.label}」只收 ${field.accept.join('、')}');
              }
              if (field.maxBytes case final max? when await file.length() > max) throw invalid('图片 $id 太大');
              (files[key] ??= []).add(file);
            }
          }
          return (setup, await data.read(repairRepositoryProvider), files, text);
        });
        final actions = await data.read(campusActionsProvider);
        await data.change(() async {
          final photos = <String, List<RepairPhoto>>{};
          for (final MapEntry(:key, :value) in files.entries) {
            for (final f in value) {
              final stored = await repo.upload(f.path, f.uri.pathSegments.last);
              (photos[key] ??= []).add(RepairPhoto(path: f.path, stored: stored));
            }
          }
          await actions.submitRepair(
            kind,
            startBody(
              form: setup.form,
              values: RepairValues(text: text, photos: photos),
              identity: setup.identity,
              route: setup.route,
            ),
          );
        });
        return null;
      },
    ),
  ];
}

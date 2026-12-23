import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/repair/repair.dart';

String _read(String name) => File('test/fixtures/repair/$name').readAsStringSync();
Object? _data(String name) => unwrapEasyform(asJsonObject(_read(name)));

RepairForm _form(int id) => RepairForm.fromPage(_read('page_$id.html'));

void main() {
  group('表单定义', () {
    test('网络报修：身份栏不显示，联系方式在最后一块，正文四栏', () {
      final form = _form(281);
      expect(form.id, 281);
      expect(form.kind, RepairKind.network);
      expect(form.department, '信息技术中心');
      expect([for (final f in form.fields) f.type], [
        RepairFieldType.identity,
        RepairFieldType.identity,
        RepairFieldType.contact,
        RepairFieldType.contact,
        RepairFieldType.choice,
        RepairFieldType.text,
        RepairFieldType.longText,
        RepairFieldType.files,
      ]);
      expect([for (final f in form.body) f.name], ['field_u9pw', 'field_q189', 'field_xgtd', 'field_k0m6']);
      expect([for (final f in form.contacts) f.name], ['officePhone', 'mobilePhone']);

      final type = form.body.first;
      expect(type.label, '故障类型');
      expect(type.required, isTrue);
      expect([for (final o in type.options) o.value], ['有线网络', '无线网络']);

      final place = form.body[1];
      expect(isPlaceField(place), isTrue);
      expect(place.help, '请注明楼名、楼层及房间号，如明德商学楼-2层-201。');

      final files = form.body.last;
      expect(files.required, isFalse);
      expect(files.accept, containsAll(['.jpg', '.png', '.pdf']));
      expect(files.maxBytes, 50 << 20);

      // 办公电话没写 required：选填。
      expect(form.contacts.first.required, isFalse);
      expect(form.contacts.last.required, isTrue);
    });

    test('校园卡报修：下拉选项照学校原值，日期时间的格式认得', () {
      final form = _form(250);
      final type = form.body.first;
      expect(type.control, 'Select');
      expect([for (final o in type.options) o.value], contains('浴室/热水刷卡'));
      final when = form.body.firstWhere((f) => f.type == RepairFieldType.dateTime);
      expect(when.format, RepairField.dateTimeFormat);
      expect(when.required, isFalse);
      // 没有写 showHelpText 的栏没有提示。
      expect(form.body.last.help, '');
      expect(form.body.any(isPlaceField), isFalse);
    });

    test('计费报修：邮箱必填，照片必填', () {
      final form = _form(280);
      expect([for (final f in form.contacts) f.name], ['mobilePhone', 'email']);
      expect(form.contacts.every((f) => f.required), isTrue);
      expect(form.body.last.required, isTrue);
      expect(form.body.last.accept, isNot(contains('.ppt')));
    });

    test('有不认识的控件，整张表不做', () {
      final json = jsonDecode(_read('page_281.html').split('var PAGE_JSON = ')[1].split('</script>')[0]);
      (json['pageDefine']['componentsTree'] as List).add({
        'name': 'UploadSignature',
        'formItemProps': {'name': 'field_sign', 'label': '签名'},
      });
      expect(() => RepairForm.fromJson(json), throwsA(isA<UnsupportedRepairForm>()));
    });

    test('日期时间换了格式，也不做', () {
      final json = jsonDecode(_read('page_250.html').split('var PAGE_JSON = ')[1].split('</script>')[0]);
      final tree = json['pageDefine']['componentsTree'] as List;
      tree.firstWhere((n) => n['name'] == 'DateTime')['props']['format'] = 'YYYY-MM-DD';
      expect(() => RepairForm.fromJson(json), throwsA(isA<UnsupportedRepairForm>()));
    });

    test('门户条目的地址认得是哪一张表', () {
      expect(RepairKind.ofUrl(Uri.parse('https://my.ruc.edu.cn/easyform3/api/page/static/281')), RepairKind.network);
      expect(RepairKind.ofUrl(Uri.parse('https://my.ruc.edu.cn/easyform3/api/page/static/274')), isNull);
      expect(RepairKind.ofUrl(Uri.parse('https://v.ruc.edu.cn/servcenter/front/form/draw/7797')), isNull);
    });
  });

  group('校验与提交体', () {
    final form = _form(281);
    final identity = RepairIdentity.fromJson(asJsonObject(_data('user_info.json')));
    final route = RepairRoute.parse(
      asJsonObject(_data('context_281.json')),
      _data('participants_281.json')! as List,
    );

    RepairValues filled() => RepairValues(
          text: {
            'mobilePhone': '13800138000',
            'field_u9pw': '无线网络',
            'field_q189': '知行1号楼 532',
            'field_xgtd': '连上但上不了网',
          },
        );

    test('个人信息取学工号、姓名与联系方式', () {
      expect(identity.idCode, '2099000001');
      expect(identity.fullName, '测试同学');
      expect(identity.contacts['mobilePhone'], '13800138000');
      expect(identity.contacts['officePhone'], '');
    });

    test('去向是填写环节通往受理环节的那条线，受理人照参与人顺序', () {
      expect(route.flowId, 't2');
      expect([for (final a in route.assignees) a.code], ['90000001', '90000002', '90000003']);
    });

    test('缺的必填栏按表单顺序给出，选填的不算', () {
      final values = RepairValues(text: {'field_q189': '  '});
      expect([for (final f in missingFields(form, values)) f.label], ['移动电话', '故障类型', '故障地点', '故障描述']);
      expect(missingFields(form, filled()), isEmpty);
    });

    test('提交体：bizData 带身份栏与填了的栏，nextFlow 带受理人', () {
      final values = filled()
        ..photos['field_k0m6'] = [const RepairPhoto(path: '/tmp/a.jpg', stored: 'abc.jpg')];
      final body = startBody(form: form, values: values, identity: identity, route: route);
      expect(body['bizData'], {
        'idCode': '2099000001',
        'fullName': '测试同学',
        'mobilePhone': '13800138000',
        'field_u9pw': '无线网络',
        'field_q189': '知行1号楼 532',
        'field_xgtd': '连上但上不了网',
        'field_k0m6': ['abc.jpg'],
      });
      expect(body['nextFlow'], [
        {
          'nextSequenceFlowId': 't2',
          'assignees': [
            {'type': 'user', 'code': '90000001', 'name': '受理人1'},
            {'type': 'user', 'code': '90000002', 'name': '受理人2'},
            {'type': 'user', 'code': '90000003', 'name': '受理人3'},
          ],
        },
      ]);
      // 没填的办公电话、没传的照片不带。
      expect((body['bizData']! as Map).containsKey('officePhone'), isFalse);
      expect(body.containsKey('presetApprovers'), isFalse);
    });

    test('还有没填的必填栏就不组装', () {
      expect(
        () => startBody(form: form, values: RepairValues(), identity: identity, route: route),
        throwsArgumentError,
      );
    });

    test('选项不在表里的值不提交', () {
      final values = filled()..text['field_u9pw'] = '有线';
      expect(() => startBody(form: form, values: values, identity: identity, route: route), throwsArgumentError);
    });

    test('日期时间按学校的格式写', () {
      expect(formatRepairTime(DateTime(2026, 11, 3, 9, 5)), '2026-11-03 09:05');
      expect(parseRepairTime('2026-11-03 09:05'), DateTime(2026, 11, 3, 9, 5));
      expect(parseRepairTime('2026/11/03'), isNull);
    });

    test('草稿存取前后一致', () {
      final values = filled()..photos['field_k0m6'] = [const RepairPhoto(path: '/p.jpg', stored: 's.jpg')];
      final back = RepairValues.fromJson(jsonDecode(jsonEncode(values.toJson())) as Map<String, dynamic>);
      expect(back.text, values.text);
      expect(back.photosOf(form.body.last).single.stored, 's.jpg');
      expect(back.touched(form), isTrue);
      expect(RepairValues(text: {'mobilePhone': '1'}).touched(form), isFalse);
    });

    test('提交成败只看 code：成功时的 result 不管是什么形状', () {
      expect(() => checkEasyformCode({'code': 'success', 'result': 'abc'}), returnsNormally);
      expect(() => checkEasyformCode({'code': 'fail', 'msg': '重复提交'}), throwsA(isA<RepairRejected>()));
    });

    test('学校拒绝时给出原话', () {
      expect(
        () => unwrapEasyform({'code': 'error', 'msg': '当前不在办理时间内', 'result': null}),
        throwsA(isA<RepairRejected>().having((e) => e.message, 'message', '当前不在办理时间内')),
      );
    });
  });

  group('我的报修', () {
    test('只留三张报修表，其余表的记录不要', () {
      final tickets = parseTickets(_data('my_apply_approved.json'));
      expect(tickets, hasLength(1));
      final t = tickets.single;
      expect(t.kind, RepairKind.card);
      expect(t.state, RepairState.done);
      expect(t.formNo, '25011180001');
      // createTime 是不带时区的 UTC：00:05 是北京时间 08:05。
      expect(t.created.toUtc(), DateTime.utc(2026, 11, 18, 0, 5));
      expect(t.webUrl.queryParameters['processInstId'], t.processId);
    });

    test('没有查看地址的记录，照网页拼一个', () {
      final row = Map<String, dynamic>.of((asJsonObject(_read('my_apply_processing.json'))['result'] as Map)['data'][0] as Map<String, dynamic>)
        ..remove('processTraceUrl')
        ..remove('doneUrl')
        ..remove('url');
      final t = RepairTicket.fromRow(row)!;
      expect(t.webUrl.toString(),
          'https://my.ruc.edu.cn/easyform3/api/page/static/281?processInstId=00000000-0000-0000-0000-000000000001&m=m');
    });

    test('只有退回给本人改的才能改了再交，驳回的不能', () {
      final row = (asJsonObject(_read('my_apply_processing.json'))['result'] as Map)['data'][0] as Map<String, dynamic>;
      RepairTicket of(String state) => RepairTicket.fromRow({...row, 'state': state})!;
      expect(of('modify').toModify, isTrue);
      expect(of('rejected').state, RepairState.returned);
      expect(of('rejected').toModify, isFalse);
      expect(of('processing').toModify, isFalse);
    });

    test('状态：办理中、已办结、退回、取消，不认识的报错', () {
      expect(RepairState.parse('processing'), RepairState.processing);
      expect(RepairState.parse('approved'), RepairState.done);
      expect(RepairState.parse('modify'), RepairState.returned);
      expect(RepairState.parse('canceled'), RepairState.canceled);
      expect(() => RepairState.parse('archived'), throwsFormatException);
    });

    test('流程记录的时刻带 +0800', () {
      expect(parseEasyformTime('2026-09-16T19:18:57.266+0800').toUtc(), DateTime.utc(2026, 9, 16, 11, 18, 57, 266));
      expect(parseEasyformTime('2026-09-16T11:18:57.386000').toUtc(), DateTime.utc(2026, 9, 16, 11, 18, 57, 386));
    });

    test('已办结的一单：受理人、回复与办结时间都在，记录不按时间排也认得', () {
      final ticket = parseTickets(_data('my_apply_approved.json')).single;
      final detail = RepairDetail.parse(
        ticket: ticket,
        form: _form(250),
        record: asJsonObject(_data('record_done_250.json')),
        history: _data('history_done_250.json')! as List,
      );
      expect(detail.submitted.time!.toUtc(), DateTime.utc(2026, 11, 18, 0, 5, 0, 200));
      final finished = detail.finished!;
      expect(finished.handler, '受理人2');
      expect(finished.comment, '已处理：门禁读卡器已更换。');
      expect(finished.time!.toUtc(), DateTime.utc(2026, 11, 18, 7, 20));
      expect(detail.values['field_fi73'], '门禁通行');
      expect(detail.values['field_7xw2'], '2026-11-18 07:50');
      expect(detail.headline, '门禁通行');
    });

    test('办理中的一单：没有办结，称呼带上地点，照片是文件名', () {
      final ticket = parseTickets(_data('my_apply_processing.json')).single;
      expect(ticket.state, RepairState.processing);
      final form = _form(281);
      final detail = RepairDetail.parse(
        ticket: ticket,
        form: form,
        record: asJsonObject(_data('record_open_281.json')),
        history: _data('history_open_281.json')! as List,
      );
      expect(detail.finished, isNull);
      expect(detail.accepted.time, isNotNull);
      expect(detail.headline, '无线网络 · 知行1号楼 532');
      expect(detail.photos['field_k0m6'], ['0000000000000000000000000000000a.jpg']);
      // 身份栏不进填写的内容。
      expect(detail.values.containsKey('idCode'), isFalse);
    });
  });
}

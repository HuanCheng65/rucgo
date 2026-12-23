/// page.open 在界面这一侧：应用要打开 RUCGo 的页面时，从应用所在的那一层推出去。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/points.dart';
import '../ui/entries.dart';
import '../capabilities/campus/common.dart' show school;
import '../capabilities/capability.dart';
import '../capabilities/general/pages.dart';
import '../state/dependencies.dart';
import '../state/hall.dart';
import '../state/identity.dart';
import '../state/mail.dart';
import '../mail/mail_account.dart' show MailPerson, parseMailPeople;
import '../systems/hall/hall.dart';
import '../ui/card/pay_code_page.dart';
import '../ui/hall/hall_apply_page.dart';
import '../ui/hall/reserve_pages.dart';
import '../ui/mail/mail_actions.dart' show composeMail;
import '../ui/timetable/timetable_page.dart';
import 'apps.dart';
import 'hosts.dart';

class MiniAppPages implements PageOpener {
  const MiniAppPages();

  @override
  Future<void> open(String caller, String to, Map<String, Object?> params) async {
    final app = miniAppByCaller(caller);
    final route = app == null ? null : MiniAppHosts.shownRoute(app.id);
    final navigator = route?.navigator;
    // 用户没在看这个应用（后台跑的、被别的页面盖住的）：不凭空弹页面。
    if (route == null || navigator == null || !navigator.mounted) {
      throw const CapabilityError(CapabilityError.denied, '只能在用户正看着这个应用时打开页面');
    }
    final context = navigator.context;
    final container = ProviderScope.containerOf(context, listen: false);
    Future<void> push(Widget page) => navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    int need(String key) => switch (params[key]) {
          final num n => n.toInt(),
          _ => throw CapabilityError(CapabilityError.invalid, '$to 要给 params.$key（数字）'),
        };

    switch (to) {
      case 'paycode':
        await PayCodePage.open(context);
      case 'spaces.room':
        await push(AppPages.reserveRoom.of(ReserveResourcePage(resourceId: need('room'), title: ''), data: need('room')));
      case 'spaces.application':
        final id = need('id');
        final detail = await container.read(reserveRepositoryProvider).resource(need('room'));
        final matterId = detail.relatedMatterId;
        if (matterId == null) throw const CapabilityError(CapabilityError.invalid, '这间房约好后不用交申请表');
        if (!navigator.mounted) return;
        await push(AppPages.hallApply.of(HallApplyPage(
          matter: HallFormMatter(
            id: matterId,
            name: detail.relatedMatterName ?? detail.name,
            departments: const [],
            views: 0,
            guide: '',
            pcOnly: false,
          ),
          reserveId: id,
        ), data: matterId));
      case 'hall.apply':
        final id = need('matter');
        final values = switch (params['values']) {
          null => const <String, Object?>{},
          final Map<Object?, Object?> m => m.cast<String, Object?>(),
          _ => throw const CapabilityError(CapabilityError.invalid, 'params.values 要是对象'),
        };
        final matters = await school(() => container.read(hallMattersProvider.future));
        final matter = matters.where((m) => m.id == id).whereType<HallFormMatter>().firstOrNull;
        if (matter == null) {
          throw CapabilityError(CapabilityError.notAvailable, '事项 $id 没有能在 RUCGo 里填的申请表，可以打开 hall 让用户自己找');
        }
        if (!navigator.mounted) return;
        await push(AppPages.hallApply.of(HallApplyPage(matter: matter, prefill: values), data: matter.id));
      case 'mail.compose':
        List<MailPerson> people(String key) {
          final text = switch (params[key]) {
            null => '',
            final String one => one,
            final List<Object?> many when many.every((v) => v is String) => many.join(' '),
            _ => throw CapabilityError(CapabilityError.invalid, 'params.$key 要是邮件地址，或地址的数组'),
          };
          return parseMailPeople(text, const []) ??
              (throw CapabilityError(CapabilityError.invalid, 'params.$key 里有不完整的邮件地址'));
        }
        String text(String key) => switch (params[key]) {
              null => '',
              final String v => v,
              _ => throw CapabilityError(CapabilityError.invalid, 'params.$key 要是文字'),
            };
        final to = people('to'), cc = people('cc'), subject = text('subject'), body = text('text');
        if ((await container.read(mailAccountsProvider.future)).isEmpty) {
          throw const CapabilityError(CapabilityError.notAvailable, '用户没有添加邮箱');
        }
        final draft = await container.read(replyDraftsProvider).compose(to: to);
        draft
          ..setPeople(cc: cc)
          ..setSubject(subject)
          ..edit(body);
        if (!context.mounted) return;
        await composeMail(context, draft, prepared: true);
      default:
        final level = container.read(accountProvider).value?.current.level;
        final feature = container.read(appEntriesProvider).featuresFor(level).where((f) => f.id == to).firstOrNull;
        if (feature == null) throw CapabilityError(CapabilityError.notAvailable, '这位用户用不了 $to');
        if (params['week'] case final num week when to == 'timetable') {
          container.read(timetableWeekRequestProvider.notifier).request(week.toInt());
        }
        await feature.open(context);
    }
  }
}

/// [pageTargets] 里界面认得的：功能之外另外处理的几项。测试用来核对两边一致。
const specialPageTargets = {'paycode', 'spaces.room', 'spaces.application', 'hall.apply', 'mail.compose'};

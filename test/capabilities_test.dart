import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/service_app.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/ui/services/capabilities.dart';

void main() {
  final services = parseServiceApps(
      asJsonObject(File('test/fixtures/service_apps.json').readAsStringSync()));

  test('手挑的条目名都要能在真实清单里对上', () {
    // 能力入口下的条目是按名字写死的，对不上就会被静默跳过——界面上表现为
    // 「这个入口里少了一项」，没有任何报错。名字由学校维护，会变。这条断言就是
    // 那个报警：刷新样本之后它一失败，就该去核对而不是当成没事。
    final names = {for (final service in services) service.name};
    for (final capability in capabilities) {
      for (final pick in capability.picks) {
        expect(names, contains(pick),
            reason: '${capability.id.name} 里的「$pick」在清单里找不到了');
      }
    }
  });

  test('每个能力入口至少要有一条本人办得了的条目', () {
    // 一条都没有的入口点进去是空页，那还不如不放。
    for (final capability in capabilities) {
      expect(capability.entriesIn(services), isNotEmpty,
          reason: '${capability.id.name} 下没有本人可办的条目');
    }
  });

  test('「生活」里的网络报修指向表单中心那一张，点了进原生页', () {
    // 清单里同名的有两项（微人大旧表与表单中心新表），按名字取到的是后一项。
    final life = capabilities.firstWhere((c) => c.id == CapabilityId.life);
    final network = life.entriesIn(services).firstWhere((s) => s.name == '网络问题咨询与报修');
    expect(RepairKind.ofUrl(network.url), RepairKind.network);
  });

  test('入口下的条目按名单顺序排，不按点击量', () {
    // 手挑的意义就在于顺序也是挑过的。
    final courses = capabilities.first;
    final picked = courses.entriesIn(services).map((s) => s.name).toList();
    expect(picked, courses.picks.where(picked.contains).toList());
  });
}

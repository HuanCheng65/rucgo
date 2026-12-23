// page.open：能开的页面与界面那边认得的一致；后台、没声明 pages、参数不对都报错。
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/pages.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/page_opener.dart';
import 'package:rucgo/ui/services/features.dart';

class _Caller implements CapabilityCaller {
  _Caller(this.scopes);

  @override
  String get id => 'app:test';
  @override
  String get name => 'test';
  @override
  final Set<String> scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

class _Opener implements PageOpener {
  final opened = <(String, String, Map<String, Object?>)>[];

  @override
  Future<void> open(String caller, String to, Map<String, Object?> params) async => opened.add((caller, to, params));
}

void main() {
  test('能开的页面：服务页的每个功能都在，另几项界面单独认得', () {
    final ids = {for (final f in builtinFeatures) if (f.listed) f.id};
    expect(pageTargets.keys.toSet(), {...ids, ...specialPageTargets});
  });

  test('交给界面打开；后台、没声明、不认识的页面报错', () async {
    final opener = _Opener();
    PageOpener? current = opener;
    final registry = CapabilityRegistry(pageCapabilities(() => current));
    final caller = _Caller({'pages'});

    await registry.call('page.open', {'to': 'timetable', 'params': {'week': 3}}, caller);
    final (who, to, params) = opener.opened.single;
    expect((who, to), ('app:test', 'timetable'));
    expect(params, {'week': 3});

    Future<String?> code(Future<Object?> f) async {
      try {
        await f;
        return null;
      } on CapabilityError catch (e) {
        return e.code;
      }
    }

    expect(await code(registry.call('page.open', {'to': 'nowhere'}, caller)), CapabilityError.invalid);
    expect(await code(registry.call('page.open', {'to': 'grades'}, _Caller({}))), CapabilityError.denied);
    current = null;
    expect(await code(registry.call('page.open', {'to': 'grades'}, caller)), CapabilityError.notAvailable);
  });
}

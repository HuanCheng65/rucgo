/// 学校数据套上插件的改动再交出去（见 lib/plugins/data_services.dart）。
///
/// 用学校数据的地方都从这里过：各数据源的 provider 用 [PluggedRef.plugged]，课表用
/// [timetablesProvider]。直接找仓库取的只剩不该被改的：登录、提交、付款。
library;

import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../design/tokens.dart' show CoursePalette;
import '../plugins/data_services.dart';
import '../plugins/kernel.dart' show Kernel;
import '../systems/cache.dart';
import '../systems/graduate/course_tints.dart';
import '../systems/graduate/timetable.dart';
import '../systems/graduate/timetable_source.dart';
import 'dependencies.dart';
import 'plugins.dart';

Future<T> _plug<A, T>(Kernel kernel, DataService<A, T> service, A args, Future<T> school) async {
  // 换掉来源的插件不等学校这一份，它出错时没人接。
  school.ignore();
  await pluginsSettled(kernel);
  return kernel.call(service, DataRequest(args, school));
}

extension PluggedRef on Ref {
  /// [school] 是学校给的那份，交回套过插件的。插件装、撤或改了主意，这个 provider 重算。
  Future<T> plugged<A, T>(DataService<A, T> service, A args, Future<T> school) {
    watch(serviceRevisionProvider(service));
    return _plug(read(pluginKernelProvider), service, args, school);
  }

  /// 同 [plugged]，只套这一次，插件变了不重算。
  Future<T> pluggedOnce<A, T>(DataService<A, T> service, A args, Future<T> school) =>
      _plug(read(pluginKernelProvider), service, args, school);
}

extension PluggedContainer on ProviderContainer {
  /// 不经 provider、当场去学校取的，也要套过插件再用。
  Future<T> plugged<A, T>(DataService<A, T> service, A args, Future<T> school) =>
      _plug(read(pluginKernelProvider), service, args, school);

  /// 等 [provider] 的结果，等的时候一直看着它。插件在这期间装上了会让它重算，没人看着的
  /// provider 不会自己重算，直接 read 就永远等不到。
  Future<T> readSettled<T>(ProviderListenable<Future<T>> provider) async {
    final sub = listen(provider, (_, _) {});
    try {
      return await sub.read();
    } finally {
      sub.close();
    }
  }
}

/// 某种学生的课表来源，取出来的已经套过插件。学期清单是学校的原样。
///
/// 参数是不是本科；别的身份都按研究生系统查。
final timetablesProvider = Provider.family<PluggedTimetables, bool>(
  (ref, undergraduate) => PluggedTimetables(
    undergraduate
        ? ref.watch(undergraduateRepositoryProvider)
        : ref.watch(graduateRepositoryProvider),
    ref.watch(pluginKernelProvider),
  ),
  name: 'timetables',
);

/// 本学期的课表，现取，已经套过插件。插件改了课表，看着它的 provider 重算。
Future<TermTimetable> fetchCurrentTimetable(Ref ref, {required bool undergraduate}) {
  ref.watch(serviceRevisionProvider(timetableData));
  return ref.watch(timetablesProvider(undergraduate)).current();
}

/// 学期清单、课表、校历备注取回来多久以内，自动打开时不再联网。下拉刷新、点重试不受限制。
const timetableMaxAge = Duration(hours: 6);

/// [fetchedAt] 取的课表还新不新鲜。时刻在以后的（改过手机的钟）不算。
bool timetableFresh(DateTime fetchedAt, DateTime now) {
  final age = now.difference(fetchedAt);
  return !age.isNegative && age < timetableMaxAge;
}

class PluggedTimetables implements TimetableSource {
  PluggedTimetables(this.school, this._kernel);

  /// 学校的原样。
  final TimetableSource school;
  final Kernel _kernel;

  @override
  Future<List<Term>> terms() => school.terms();

  @override
  Future<Cached<List<Term>>?> cachedTerms() => school.cachedTerms();

  @override
  Term defaultTerm(List<Term> terms) => school.defaultTerm(terms);

  /// 默认学期的课表。
  Future<TermTimetable> current() async => timetable(defaultTerm(await terms()));

  /// 存着的默认学期的课表，学期清单与课表都要新鲜。没有、旧了、读不懂都是 null。
  Future<TermTimetable?> storedCurrent(DateTime now) async {
    try {
      final terms = await cachedTerms();
      if (terms == null || terms.value.isEmpty || !timetableFresh(terms.fetchedAt, now)) return null;
      final cached = await cachedTimetable(defaultTerm(terms.value));
      return cached != null && timetableFresh(cached.fetchedAt, now) ? cached.value : null;
    } on Object catch (error, stack) {
      log('读不出存着的课表，当作没有', name: 'timetable', error: error, stackTrace: stack);
      return null;
    }
  }

  @override
  Future<TermTimetable> timetable(Term term) => apply(term, school.timetable(term));

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async {
    final cached = await school.cachedTimetable(term);
    if (cached == null) return null;
    return Cached(value: await apply(term, Future.value(cached.value)), fetchedAt: cached.fetchedAt);
  }

  /// 学校的一份套上插件。
  Future<TermTimetable> apply(Term term, Future<TermTimetable> loading) async {
    final timetable = await _plug(_kernel, timetableData, term, loading.then((l) => l.timetable));
    CourseTints tints;
    try {
      final loaded = await loading;
      if (identical(loaded.timetable, timetable)) return loaded;
      tints = loaded.tints;
    } on Object {
      // 课表换了来源，学校那份取不到也不要紧。
      tints = const CourseTints.empty();
    }
    return TermTimetable(timetable, tintsFor(timetable, tints, slots: CoursePalette.count));
  }
}

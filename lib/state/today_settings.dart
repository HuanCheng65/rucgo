/// 设置 › 今天：「此刻」显示哪些、「建议」推哪些、校区、新成绩显不显示分数、按不按
/// 使用习惯推荐。
///
/// 这些设置不属于哪一块磁贴，集中在一处：长按「此刻」卡与建议卡、编辑首页时点「建议」
/// 磁贴，改的都是这一份。只属于某一块磁贴的（余额与电量的提醒数额、空教室看哪栋楼、
/// 场馆看哪个场地、通知只看未读）仍跟着那一块。
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../systems/canteen/canteen.dart';
import 'dependencies.dart';

/// 「此刻」里的一类事。
enum NowKind { classes, reservations, exams, evaluation, applications, money, visitors, repairs, hospital, library }

/// 「建议」磁贴的一类卡。存进使用记录、设置里的就是 [name]。
enum SuggestionKind { freeRooms, firstClass, exams, newGrades, canteen, payCode, waterCode, balanceDays, activity }

/// 一类建议推得多勤。
enum SuggestLevel {
  normal,

  /// 只在没有别的建议时出现。一直保持，直到改回来。
  less,
  off,
}

class TodaySettings {
  const TodaySettings({
    this.nowOn = true,
    this.nowHidden = const {},
    this.levels = const {},
    this.campus = Campus.zhongguancun,
    this.showScores = false,
    this.habit = true,
  });

  /// 「此刻」总开关。
  final bool nowOn;

  /// 「此刻」里关掉的几类。
  final Set<NowKind> nowHidden;

  /// 各类建议的档位；没设过的是正常。
  final Map<SuggestionKind, SuggestLevel> levels;

  /// 没有校园卡消费记录时，按这个校区推荐食堂。
  final Campus campus;

  /// 新成绩写不写分数，「新成绩」磁贴与建议里的新成绩卡共用。「今天」页常被旁人看到，
  /// 默认不写。
  final bool showScores;

  /// 按使用习惯推荐。关掉后不再记录使用情况，建议按时间排序。
  final bool habit;

  bool shows(NowKind kind) => nowOn && !nowHidden.contains(kind);

  SuggestLevel level(SuggestionKind kind) => levels[kind] ?? SuggestLevel.normal;

  TodaySettings copyWith({
    bool? nowOn,
    Set<NowKind>? nowHidden,
    Map<SuggestionKind, SuggestLevel>? levels,
    Campus? campus,
    bool? showScores,
    bool? habit,
  }) =>
      TodaySettings(
        nowOn: nowOn ?? this.nowOn,
        nowHidden: nowHidden ?? this.nowHidden,
        levels: levels ?? this.levels,
        campus: campus ?? this.campus,
        showScores: showScores ?? this.showScores,
        habit: habit ?? this.habit,
      );
}

abstract final class TodaySettingsKeys {
  static const nowOn = 'today.nowOn';
  static const nowHidden = 'today.nowHidden';
  static const levels = 'today.suggestLevels';
  static const campus = 'today.campus';
  static const showScores = 'today.showScores';
  static const habit = 'today.habit';

  static const all = {nowOn, nowHidden, levels, campus, showScores, habit};
}

class TodaySettingsNotifier extends Notifier<TodaySettings> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  TodaySettings build() {
    final prefs = ref.watch(preferencesProvider);
    final levels = switch (prefs.getString(TodaySettingsKeys.levels)) {
      null => const <SuggestionKind, SuggestLevel>{},
      final saved => {
          for (final MapEntry(:key, :value) in (jsonDecode(saved) as Map<String, dynamic>).entries)
            SuggestionKind.values.byName(key): SuggestLevel.values.byName(value as String),
        },
    };
    return TodaySettings(
      nowOn: prefs.getBool(TodaySettingsKeys.nowOn) ?? true,
      nowHidden: {
        for (final name in prefs.getStringList(TodaySettingsKeys.nowHidden) ?? const <String>[])
          NowKind.values.byName(name),
      },
      levels: levels,
      campus: switch (prefs.getString(TodaySettingsKeys.campus)) {
        null => Campus.zhongguancun,
        final name => Campus.values.byName(name),
      },
      showScores: prefs.getBool(TodaySettingsKeys.showScores) ?? false,
      habit: prefs.getBool(TodaySettingsKeys.habit) ?? true,
    );
  }

  Future<void> setNowOn(bool on) async {
    state = state.copyWith(nowOn: on);
    await _prefs.setBool(TodaySettingsKeys.nowOn, on);
  }

  Future<void> setNowShown(NowKind kind, bool shown) async {
    final hidden = {...state.nowHidden};
    shown ? hidden.remove(kind) : hidden.add(kind);
    state = state.copyWith(nowHidden: hidden);
    await _prefs.setStringList(TodaySettingsKeys.nowHidden, [for (final k in hidden) k.name]);
  }

  Future<void> setLevel(SuggestionKind kind, SuggestLevel level) async {
    final levels = {...state.levels};
    level == SuggestLevel.normal ? levels.remove(kind) : levels[kind] = level;
    state = state.copyWith(levels: levels);
    await _prefs.setString(
        TodaySettingsKeys.levels, jsonEncode({for (final MapEntry(:key, :value) in levels.entries) key.name: value.name}));
  }

  Future<void> setCampus(Campus campus) async {
    state = state.copyWith(campus: campus);
    await _prefs.setString(TodaySettingsKeys.campus, campus.name);
  }

  Future<void> setShowScores(bool on) async {
    state = state.copyWith(showScores: on);
    await _prefs.setBool(TodaySettingsKeys.showScores, on);
  }

  Future<void> setHabit(bool on) async {
    state = state.copyWith(habit: on);
    await _prefs.setBool(TodaySettingsKeys.habit, on);
  }
}

final todaySettingsProvider =
    NotifierProvider<TodaySettingsNotifier, TodaySettings>(TodaySettingsNotifier.new, name: 'todaySettings');

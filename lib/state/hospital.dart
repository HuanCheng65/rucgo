/// 校医院：一周的号、挂过的号、就诊记录，以及约满时的放号提醒。
///
/// 都不落盘：里面是病历、处方和门诊号码。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../agent/campus/documents.dart' show pdfReady;
import '../systems/hospital/hospital.dart';
import '../systems/hospital/hospital_repository.dart';
import 'dependencies.dart';
import 'sources.dart';

/// 换了登录就重建：仓库里留着这个人的 openid。
final hospitalRepositoryProvider = Provider<HospitalRepository>((ref) {
  ref.watch(signInEpochProvider);
  return HospitalRepository(ref.watch(sessionManagerProvider));
}, name: 'hospital');

abstract final class HospitalKeys {
  /// 挂过号。挂过的人，「今天」页才去取挂号记录。
  static const used = 'hospital.used';

  /// 定下的放号提醒：第一项是时刻，后面是科室。
  static const remind = 'hospital.remind';

  static const all = [used, remind];
}

final hospitalUsedProvider = Provider<bool>(
  (ref) => ref.watch(preferencesProvider).getBool(HospitalKeys.used) ?? false,
  name: 'hospitalUsed',
);

Future<void> rememberHospitalUsed(WidgetRef ref) async {
  if (ref.read(hospitalUsedProvider)) return;
  await ref.read(preferencesProvider).setBool(HospitalKeys.used, true);
  ref.invalidate(hospitalUsedProvider);
}

/// 全院 7 天的号。
final hospitalBoardProvider = FutureProvider.autoDispose<HospitalBoard>(
  (ref) => ref.source(Sources.hospitalBoard, ref.watch(hospitalRepositoryProvider).board),
  name: Sources.hospitalBoard.name,
);

/// 一个半天可选的时间。提交要带的签名也在里面，每次选都重新取。
final hospitalFormProvider = FutureProvider.autoDispose.family<HospitalForm, HospitalSession>(
  (ref, session) => ref.watch(hospitalRepositoryProvider).form(session),
  name: 'hospitalForm',
);

/// 挂过的号，近的在前。
final hospitalBookingsProvider = FutureProvider.autoDispose<List<HospitalBooking>>(
  (ref) => ref.source(Sources.hospitalBookings, ref.watch(hospitalRepositoryProvider).bookings),
  name: Sources.hospitalBookings.name,
);

/// 门诊、收费与体检，新的在前。
final hospitalRecordsProvider = FutureProvider.autoDispose<List<HospitalRecord>>(
  (ref) => ref.source(Sources.hospitalRecords, ref.watch(hospitalRepositoryProvider).records),
  name: Sources.hospitalRecords.name,
);

/// 一次门诊开的药。
final hospitalMedicinesProvider = FutureProvider.autoDispose.family<List<HospitalMedicine>, OutpatientRecord>(
  (ref, record) => ref.watch(hospitalRepositoryProvider).medicines(record.bills),
  name: 'hospitalMedicines',
);

/// 一份体检报告的各页，按编号取。
final hospitalCheckupProvider = FutureProvider.autoDispose.family<List<ui.Image>, String>((ref, id) async {
  final pages = <ui.Image>[];
  var gone = false;
  ref.onDispose(() {
    gone = true;
    for (final p in pages) {
      p.dispose();
    }
  });
  final bytes = await ref.watch(hospitalRepositoryProvider).checkupPdf(id);
  await pdfReady();
  final doc = await PdfDocument.openData(bytes);
  try {
    for (final page in doc.pages) {
      if (gone) break;
      final image = await _render(page);
      // 等这一页的时候已经关掉了面板：上面的清理已经跑过。
      gone ? image.dispose() : pages.add(image);
    }
  } finally {
    await doc.dispose();
  }
  return pages;
}, name: 'hospitalCheckup');

/// 画成 1240 像素宽（A4 的 150 dpi）：全屏看放大两三倍，字还是清楚的。
Future<ui.Image> _render(PdfPage page) async {
  const width = 1240.0;
  final raw = await page.render(fullWidth: width, fullHeight: width * page.height / page.width);
  if (raw == null) throw StateError('体检报告第 ${page.pageNumber} 页没有画出来');
  try {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(raw.pixels, raw.width, raw.height, ui.PixelFormat.bgra8888, done.complete);
    return await done.future;
  } finally {
    raw.dispose();
  }
}

/// 学校放新号的时刻，从 [now] 往后最近的一次。
DateTime nextHospitalRelease(DateTime now) {
  final today = DateTime(now.year, now.month, now.day, 6, 10);
  return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, 6, 10);
}

/// 定下的放号提醒：哪天早上、哪几个科室。响过的就没有了。
typedef HospitalAlarm = ({DateTime at, List<String> departments});

final hospitalAlarmProvider = NotifierProvider<HospitalAlarmNotifier, HospitalAlarm?>(
  HospitalAlarmNotifier.new,
  name: 'hospitalAlarm',
);

class HospitalAlarmNotifier extends Notifier<HospitalAlarm?> {
  @override
  HospitalAlarm? build() {
    // 退出登录会清掉存下的，跟着重读。
    ref.watch(signInEpochProvider);
    final saved = ref.watch(preferencesProvider).getStringList(HospitalKeys.remind);
    if (saved == null || saved.length < 2) return null;
    final at = DateTime.parse(saved.first);
    return at.isAfter(DateTime.now()) ? (at: at, departments: saved.sublist(1)) : null;
  }

  /// 给 [department] 定上或撤掉提醒。几个科室合成一条通知。没有通知权限时什么也不改，返回 false。
  Future<bool> toggle(String department) async {
    final now = DateTime.now();
    final current = [if (state case final s? when s.at.isAfter(now)) ...s.departments];
    final next = current.contains(department)
        ? [for (final d in current) if (d != department) d]
        : [...current, department];
    final at = nextHospitalRelease(now);
    if (!await ref.read(reminderSchedulerProvider).remindHospital(next, at)) return false;
    final prefs = ref.read(preferencesProvider);
    if (next.isEmpty) {
      await prefs.remove(HospitalKeys.remind);
    } else {
      await prefs.setStringList(HospitalKeys.remind, [at.toIso8601String(), ...next]);
    }
    state = next.isEmpty ? null : (at: at, departments: next);
    return true;
  }
}

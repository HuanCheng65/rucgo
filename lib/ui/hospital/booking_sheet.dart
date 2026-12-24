import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../systems/hospital/hospital.dart';
import '../async_view.dart';
import '../failure.dart';
import '../format.dart';
import 'barcode.dart';

String halfName(L10n l10n, HospitalHalf half) => switch (half) {
      HospitalHalf.morning => l10n.hospitalMorning,
      HospitalHalf.afternoon => l10n.hospitalAfternoon,
    };

/// 「11:00」。
String clockText(Duration at) =>
    '${'${at.inHours}'.padLeft(2, '0')}:${'${at.inMinutes % 60}'.padLeft(2, '0')}';

/// 挂号须知。
Future<void> showHospitalRules(BuildContext context) => showRucSheet<void>(
      context: context,
      builder: (context) {
        final l10n = L10n.of(context);
        return RucSheetFrame(
          title: l10n.hospitalRules,
          children: [
            RucSheetGroup(children: [
              for (final (k, v) in [
                (l10n.hospitalRuleRelease, l10n.hospitalRuleReleaseValue),
                (l10n.hospitalPickUp, l10n.hospitalRulePickUpValue),
                (l10n.hospitalRuleId, l10n.hospitalRuleIdValue),
                (l10n.hospitalRuleCancel, l10n.hospitalRuleCancelValue),
                (l10n.hospitalRuleMissed, l10n.hospitalRuleMissedValue),
              ])
                RucSheetFact(label: k, value: v),
            ]),
          ],
        );
      },
    );

/// 一条挂号的详情：门诊号的条码、什么时候到、什么时候以前取号，以及取消。
class BookingSheet extends ConsumerStatefulWidget {
  const BookingSheet({super.key, required this.booking});

  final HospitalBooking booking;

  static Future<void> open(BuildContext context, HospitalBooking booking) => showRucSheet<void>(
        context: context,
        builder: (_) => BookingSheet(booking: booking),
      );

  @override
  ConsumerState<BookingSheet> createState() => _BookingSheetState();
}

class _BookingSheetState extends ConsumerState<BookingSheet> {
  bool _cancelling = false;

  Future<void> _cancel() async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.hospitalCancel,
      body: l10n.hospitalCancelBody,
      confirm: l10n.hospitalCancel,
      dismiss: l10n.hospitalKeep,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _cancelling = true);
    final result = await AsyncValue.guard(() => ref.read(campusActionsProvider).cancelHospital(widget.booking));
    if (!mounted) return;
    setState(() => _cancelling = false);
    switch (result) {
      case AsyncData():
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showRucSnackBar(l10n.hospitalCancelled);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.hospitalCancelFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final b = widget.booking;
    final now = DateTime.now();
    final clock = DateFormat.Hm();
    return RucSheetFrame(
      title: b.department,
      action: b.cancellable(now)
          ? RucButton(label: l10n.hospitalCancel, muted: true, danger: true, busy: _cancelling, onPressed: _cancel)
          : b.active
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.m),
                  child: Text(
                    l10n.hospitalCancelToday,
                    textAlign: TextAlign.center,
                    style: t.body.copyWith(color: context.colors.textSecondary),
                  ),
                )
              : null,
      children: [
        if (b.cardNumber.isNotEmpty)
          Semantics(
            label: l10n.hospitalCardNumber(b.cardNumber),
            excludeSemantics: true,
            child: Container(
              margin: const EdgeInsets.only(bottom: Gap.m),
              padding: const EdgeInsets.all(18),
              // 深色主题下也是白底黑条，否则扫不出来。
              decoration: ShapeDecoration(
                color: Colors.white,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(Radii.control),
                  side: BorderSide(color: context.colors.border),
                ),
              ),
              child: Column(
                children: [
                  Barcode(text: b.cardNumber),
                  const SizedBox(height: Gap.m - 2),
                  Text(
                    b.cardNumber,
                    style: t.figureS.copyWith(letterSpacing: 2, color: RucColors.light.textPrimary),
                  ),
                ],
              ),
            ),
          ),
        RucSheetGroup(children: [
          RucSheetFact(
            label: l10n.hospitalTime,
            value: b.day == DateTime(now.year, now.month, now.day)
                ? '${l10n.hospitalToday}${halfName(l10n, b.half)}'
                : l10n.hospitalWhen(
                    formatDate(l10n, b.start),
                    DateFormat.E(l10n.localeName).format(b.start),
                    halfName(l10n, b.half),
                  ),
          ),
          RucSheetFact(label: l10n.hospitalSuggested, value: clock.format(b.start)),
          RucSheetFact(label: l10n.hospitalPickUp, value: l10n.hospitalPickUpValue(clock.format(b.pickUpBy))),
          if (b.serial.isNotEmpty) RucSheetFact(label: l10n.hospitalSerial, value: b.serial),
        ]),
      ],
    );
  }
}

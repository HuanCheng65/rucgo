import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';

import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../l10n/l10n.dart';
import '../../widgets/widget_snapshot.dart';

/// 「添加小组件」：四种小组件，点一种就请桌面把它放上去。
///
/// 桌面不支持由应用发起添加时（部分国产桌面），告诉用户去桌面上自己加。
Future<void> showHomeWidgetsSheet(BuildContext context) => showRucSheet<void>(
      context: context,
      builder: (sheetContext) {
        final l10n = L10n.of(sheetContext);
        Future<void> pin(HomeWidgetKind kind) async {
          Navigator.of(sheetContext).pop();
          if (await HomeWidget.isRequestPinWidgetSupported() == true) {
            await HomeWidget.requestPinWidget(qualifiedAndroidName: kind.qualifiedAndroidName);
            return;
          }
          if (!context.mounted) return;
          await showRucNotice(context,
              title: l10n.widgetAddTitle, body: l10n.widgetPinUnsupported, close: l10n.actionGotIt);
        }

        return RucSheetFrame(
          title: l10n.widgetAddTitle,
          children: [
            RucSheetGroup(children: [
              for (final (kind, label, icon) in [
                (HomeWidgetKind.classes, l10n.widgetClasses, Icons.event_note_outlined),
                (HomeWidgetKind.card, l10n.widgetCard, Icons.credit_card_outlined),
                (HomeWidgetKind.reservations, l10n.widgetReservations, Icons.meeting_room_outlined),
                (HomeWidgetKind.quick, l10n.widgetQuick, Icons.grid_view_outlined),
              ])
                RucSheetOption(label: label, icon: icon, onTap: () => pin(kind)),
            ]),
          ],
        );
      },
    );

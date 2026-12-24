import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../design/tokens.dart';
import '../../plugins/details.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';

/// 日程里的一条让插件包一层。[lesson] 是一节课时交给插件的样子；别的日程、对不上节次的课为 null，照日程交。
Widget wrapEvent(
  AgendaEvent event,
  LessonProps? lesson,
  Widget Function(PluginItem<Object?> item) build, {
  required VoidCallback onOpen,
}) => lesson == null
    ? PluginWrap.item(
        point: agendaEvent,
        data: event,
        onOpen: onOpen,
        builder: (_, item) => build(item),
      )
    : PluginWrap.item(
        point: agendaLesson,
        data: lesson,
        onOpen: onOpen,
        builder: (_, item) => build(item),
      );

/// 应用给这门课换了颜色就用换的，否则是 [look]。
({Color surface, Color text}) itemLook(RucColors c, PluginItem<Object?> item, ({Color surface, Color text}) look) =>
    switch (item.course) {
      final i? => (surface: c.courses[i % c.courses.length].surface, text: c.courses[i % c.courses.length].text),
      null => look,
    };

/// 工具名单的对照：顺序与内容照抄做成插件之前的样子。提示的前缀缓存靠它逐字不变，改名单要
/// 连这里一起改。
library;

import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/activities.dart';
import 'package:rucgo/agent/tools/agenda.dart';
import 'package:rucgo/agent/tools/ask_user.dart';
import 'package:rucgo/agent/tools/booking_cancel.dart';
import 'package:rucgo/agent/tools/build_app.dart';
import 'package:rucgo/agent/tools/campus_read.dart';
import 'package:rucgo/agent/tools/campus_search.dart';
import 'package:rucgo/agent/tools/card_overview.dart';
import 'package:rucgo/agent/tools/course_search.dart';
import 'package:rucgo/agent/tools/day_overview.dart';
import 'package:rucgo/agent/tools/grades_search.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/agent/tools/hall_search.dart';
import 'package:rucgo/agent/tools/hall_status.dart';
import 'package:rucgo/agent/tools/memory_tools.dart';
import 'package:rucgo/agent/tools/place_search.dart';
import 'package:rucgo/agent/tools/route_plan.dart';
import 'package:rucgo/agent/tools/space_book.dart';
import 'package:rucgo/agent/tools/space_search.dart';
import 'package:rucgo/agent/tools/tasks.dart';
import 'package:rucgo/agent/tools/weather.dart';
import 'package:rucgo/agent/tools/workspace_tools.dart';

List<AgentTool> assistantTools({required bool memory, required SiteDirectory directory, bool task = false}) => [
      const DayOverviewTool(),
      const AgendaChangeTool(),
      const GradesSearchTool(),
      CampusSearchTool(directory: directory),
      CampusReadTool(directory: directory),
      const CardOverviewTool(),
      const CourseSearchTool(),
      const PlaceSearchTool(),
      const RoutePlanTool(),
      const WeatherTool(),
      const SpaceSearchTool(),
      const HallSearchTool(),
      const HallStatusTool(),
      const SpaceBookTool(),
      const BookingCancelTool(),
      const HallFillTool(),
      const HallSubmitTool(),
      const ActivityJoinTool(),
      const TaskCreateTool(),
      const TaskCancelTool(),
      const AskUserTool(),
      if (!task) const BuildAppTool(),
      if (task) ...const [TaskNoteTool(), TaskDoneTool()],
      ...workspaceTools,
      if (memory) ...const [MemorySaveTool(), MemorySearchTool(), MemoryDeleteTool(), ConversationSearchTool()],
    ];

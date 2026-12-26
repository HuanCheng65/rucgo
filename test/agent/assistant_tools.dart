/// 工具名单的对照：顺序与内容照抄做成插件之前的样子。提示的前缀缓存靠它逐字不变，改名单要
/// 连这里一起改。
library;

import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/agenda.dart';
import 'package:rucgo/agent/tools/ask_user.dart';
import 'package:rucgo/agent/tools/booking_cancel.dart';
import 'package:rucgo/agent/tools/build_app.dart';
import 'package:rucgo/agent/tools/web_fetch.dart';
import 'package:rucgo/agent/tools/web_search.dart';
import 'package:rucgo/agent/tools/campus_search.dart';
import 'package:rucgo/agent/tools/card_overview.dart';
import 'package:rucgo/agent/tools/day_overview.dart';
import 'package:rucgo/agent/tools/grades_search.dart';
import 'package:rucgo/agent/tools/hall_search.dart';
import 'package:rucgo/agent/tools/hall_status.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/capabilities/general/files.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart' show memoryTools;
import 'package:rucgo/plugins/conversation_services.dart' show PastExchange;
import 'package:rucgo/agent/tools/place_search.dart';
import 'package:rucgo/agent/tools/route_plan.dart';
import 'package:rucgo/agent/tools/space_search.dart';
import 'package:rucgo/agent/tools/tasks.dart';
import 'package:rucgo/agent/tools/weather.dart';
import 'package:rucgo/agent/tools/workspace_tools.dart';

List<AgentTool> assistantTools({required bool memory, required SiteDirectory directory, bool task = false, MemoryStore? store,
        Future<List<PastExchange>> Function(String)? search}) => [
      const DayOverviewTool(),
      const AgendaChangeTool(),
      const GradesSearchTool(),
      CampusSearchTool(directory: directory),
      const WebSearchTool(),
      WebFetchTool(directory: directory),
      const CardOverviewTool(),
      const PlaceSearchTool(),
      const RoutePlanTool(),
      const WeatherTool(),
      const SpaceSearchTool(),
      const HallSearchTool(),
      const HallStatusTool(),
      const BookingCancelTool(),
      const TaskCreateTool(),
      const TaskUpdateTool(),
      const TaskCancelTool(),
      const AskUserTool(),
      if (!task) const BuildAppTool(),
      if (task) ...const [TaskNextTool(), TaskDoneTool()],
      ...workspaceTools,
      if (memory) ...memoryTools(store ?? MemoryStore(MemoryFileArea()), search ?? (_) async => const []),
    ];

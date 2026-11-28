import '../auth/session_manager.dart';
import '../auth/session_store.dart';
import '../systems/booking/booking_repository.dart';
import '../systems/downloads.dart';
import '../systems/graduate/graduate_repository.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/smartcard/smartcard_repository.dart';

/// 应用级依赖，启动时构造一次，向下逐层传递。
///
/// 不用 InheritedWidget 或依赖注入容器：界面只有两三层深，显式传参能一眼看出
/// 谁用了什么，而容器要靠运行时查找才知道。等层级真的深到传不动再换。
class AppContext {
  const AppContext({
    required this.store,
    required this.sessions,
    required this.portal,
    required this.booking,
    required this.graduate,
    required this.smartcard,
    required this.downloads,
  });

  final SessionStore store;
  final SessionManager sessions;
  final PortalRepository portal;
  final BookingRepository booking;
  final GraduateRepository graduate;
  final SmartcardRepository smartcard;
  final Downloads downloads;
}

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'venue.dart';

/// 空间预约（`jsq-v`）的数据接口。
///
/// 同一套产品在校内跑了三份：图书馆座位（zwlib）、静音舱（jyc）、研学空间
/// （yxkj）。接口完全一致，只是域名和数据各自独立，所以基址由 [bookingSystem]
/// 决定，这一层不重复三遍。
class BookingRepository {
  BookingRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://zwlib.ruc.edu.cn/spa/static/api/book');

  /// 可预约的场馆。图书馆与藏书馆两处。
  Future<List<Venue>> venues() async {
    final response = await _sessions.get(
      bookingSystem,
      _base.resolve('getVenueList'),
    );
    return parseBookingList(asJsonObject(response.data), Venue.fromJson);
  }
}

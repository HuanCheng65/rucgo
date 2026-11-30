import 'dart:io';

/// 本机存着的、清掉之后能再从学校系统取回来的数据。「存储空间」页按这几类列出。
///
/// 登录状态（Cookie、网页存储）与身份记录不在其中：清掉就得重新登录、重新查一遍
/// 身份，不是人们说「清缓存」时想要的。
enum LocalDataKind {
  /// 门户头像与校园卡卡面照片。
  photos(['avatar', 'card-photo']),

  /// 下载下来打开过的通知附件。
  attachments(['downloads']),

  /// 课表、校历、术语表这类接口数据的本机副本。
  timetables(['cache/graduate', 'cache/undergraduate', 'cache/portal']),

  /// 「今天」页各数据源的快照（余额、成绩、日程等），冷启动时先行显示。见
  /// `state/snapshots.dart`。
  offline(['cache/sources']),

  /// 缴费与发放记录的本机副本。
  finance(['cache/finance']),

  /// 扫一扫与付款码轮询的收发记录。
  exchangeLog(['cache/smartcard']);

  const LocalDataKind(this.directories);

  /// 应用数据目录下的相对路径。各处存放的位置在 `main` 里定，这里照着列。
  final List<String> directories;
}

/// 量一量各类数据占了多少字节。
class LocalDataUsage {
  const LocalDataUsage(this._base);

  /// 应用数据目录（`getApplicationSupportDirectory`）。
  final Directory _base;

  Future<Map<LocalDataKind, int>> measure() async => {
        for (final kind in LocalDataKind.values)
          kind: await _sizeOf(kind.directories),
      };

  Future<int> _sizeOf(List<String> paths) async {
    var total = 0;
    for (final path in paths) {
      final dir = Directory('${_base.path}/$path');
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) total += await entity.length();
      }
    }
    return total;
  }
}

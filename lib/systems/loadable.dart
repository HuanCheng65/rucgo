import '../auth/topology.dart';
import '../net/http_client.dart';

/// 一块数据在界面上的四种状态。
///
/// 「需要登录」必须与「出错」分开：前者用户点一下就能解决，后者要看错误内容。
/// 合成一种状态，界面就只能给出一句两头都不对的提示。
sealed class Loadable<T> {
  const Loadable();
}

class Loading<T> extends Loadable<T> {
  const Loading();
}

class Ready<T> extends Loadable<T> {
  const Ready(this.value);
  final T value;
}

class NeedsLogin<T> extends Loadable<T> {
  const NeedsLogin(this.system);
  final RemoteSystem system;
}

class Failed<T> extends Loadable<T> {
  const Failed(this.error);
  final Object error;
}

/// 取一块数据，把结果与失败一并收成 [Loadable]。
///
/// 这里捕获全部异常，是因为界面层就是错误的归宿：每张卡片各自失败、各自显示，
/// 一张卡片取不到数据不该让整页崩掉。错误被**显示出来**而不是被吞掉——[Failed]
/// 带着原始异常，界面把它打印在卡片里。上游任何一层都不得再做同样的事。
Future<Loadable<T>> loadInto<T>(Future<T> Function() fetch) async {
  try {
    return Ready(await fetch());
  } on SessionExpired catch (e) {
    return NeedsLogin(e.system);
  } catch (e) {
    return Failed(e);
  }
}

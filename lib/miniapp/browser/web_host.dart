/// 写应用时模型用的浏览器的原生那一半（android/.../WebHost.kt）：建、拆、截图。
///
/// 页面放在 App 自己建的一块看不见的屏幕上，App 在后台时也照样跑。读页面、点、填都走
/// DevTools（[WebPage]），这里不管。
library;

import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';

abstract interface class WebHost {
  /// 开一个空页面，标题是 [marker]（好在 DevTools 的页面列表里认出它）。已经开着的先关掉。
  Future<void> start(String marker);

  /// 截现在这一屏（JPEG，宽不超过 [maxWidth]）；没开着时为空。
  Future<Uint8List?> shot({int maxWidth = 720, int quality = 70});

  Future<void> stop();

  /// 实时画面：开时虚拟屏幕画进一张 Flutter 纹理，返回它的编号；关时画回原处，为空。
  /// 浏览器没开时为空。
  Future<int?> live(bool on);

  /// 页面进程没了（崩了或被系统杀了），原生那边已经拆掉。
  Stream<String> get gone;
}

/// 面板（原生视图）的类型名：建出来时 WebView 挪进去，撤掉时挪回看不见的屏幕。
const webPanelViewType = 'rucgo/web_panel';

class PlatformWebHost implements WebHost {
  PlatformWebHost() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'gone') _gone.add(call.arguments as String? ?? '');
    });
  }

  static const _channel = MethodChannel('rucgo/web');
  final _gone = StreamController<String>.broadcast();

  @override
  Stream<String> get gone => _gone.stream;

  @override
  Future<void> start(String marker) {
    // 和手机屏幕一样大、一样的密度：网页排出来和用户自己打开时一样。
    final views = PlatformDispatcher.instance.views;
    final view = views.isEmpty ? null : views.first;
    final size = view?.physicalSize ?? Size.zero;
    final ratio = view?.devicePixelRatio ?? 0;
    final ok = size.width > 0 && size.height > 0 && ratio > 0;
    return _channel.invokeMethod('start', {
      'width': ok ? size.width.round() : 1080,
      'height': ok ? size.height.round() : 2400,
      'dpi': ok ? (ratio * 160).round() : 440,
      'marker': marker,
    });
  }

  @override
  Future<Uint8List?> shot({int maxWidth = 720, int quality = 70}) =>
      _channel.invokeMethod<Uint8List>('shot', {'maxWidth': maxWidth, 'quality': quality});

  @override
  Future<void> stop() => _channel.invokeMethod('stop');

  @override
  Future<int?> live(bool on) => _channel.invokeMethod<int>('live', {'on': on});
}

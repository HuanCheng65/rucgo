import 'package:flutter/foundation.dart';

/// 排查卡顿时临时关掉某样效果，看它在真机上占多少帧时间。只在调试页的帧耗时记录里
/// 能改，不存，App 重开就恢复。
abstract final class DebugRender {
  /// 顶部吸顶区和底栏后面的渐进模糊。关掉时只剩底色渐变。
  static final blur = ValueNotifier(true);

  /// 底栏和助手圆钮用高画质玻璃。关掉时降为标准画质。
  static final premiumGlass = ValueNotifier(true);

  /// 高画质玻璃磨砂里透出的那层内容（幻影）。关掉时磨砂完全盖住，着色器省掉每个
  /// 像素约 45 次采样。
  static final frostGhost = ValueNotifier(true);

  /// 底栏选中标签那块会移动的透镜用高画质。关掉时透镜降为标准，底栏本身不变。
  static final premiumLens = ValueNotifier(true);

  /// 底栏透镜的原生光学（边缘的色散与弯折）。只用于量开销。
  static final lensOptics = ValueNotifier(true);

  /// 底栏图标在透镜下放大、双层遮罩的效果。关掉时只换颜色。
  static final tabMasking = ValueNotifier(true);

  /// 打开助手时的圆形展开裁切。关掉时助手页直接整页出现（只用于量开销）。
  static final revealClip = ValueNotifier(true);

  /// 打开助手时底下那页的缩小与压暗。关掉时底下那页不动。
  static final recede = ValueNotifier(true);

  /// 上面那项里只关缩小（压暗照旧）、只关压暗（缩小照旧）。
  static final recedeScale = ValueNotifier(true);
  static final recedeDim = ValueNotifier(true);

  /// 同一组玻璃各算各的磨砂、助手页的玻璃编组共用一次读取。关掉时回到改之前。
  static final glassSharing = ValueNotifier(true);
}

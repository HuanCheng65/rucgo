import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassBackdropGroup;
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/render_liquid_glass_geometry.dart'
    show debugMatteIgnoresVisibility;
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/rendering/liquid_glass_render_object.dart'
    show debugFreezeMattes;
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/rendering/liquid_glass_render_object.dart'
    show LiquidGlassRenderObject;

import 'render_switches.dart';

/// 外壳交给自动跑分的几个动作：切标签、滚页面、推二级页、切到 Remi 再切回来。外壳在时登记，拆掉时撤销。
abstract interface class ShellDriver {
  int get tab;
  void selectTab(int index);
  ScrollController? scrollController(int index);
  Route<void> openSecondary();
  void openAssistant();
  void closeAssistant();
  NavigatorState get navigator;
}

/// 一种开关组合。
class _Config {
  const _Config(
    this.name, {
    this.blur = true,
    this.premium = true,
    this.ghost = true,
    this.sharing = true,
    this.clip = true,
    this.recede = true,
    this.scale = true,
    this.dim = true,
    this.lens = true,
    this.masking = true,
    this.matteFade = true,
    this.optics = true,
    this.analytic = true,
  });

  final String name;
  final bool blur, premium, ghost, sharing, clip, recede, scale, dim, lens, masking, matteFade, optics, analytic;

  void apply() {
    DebugRender.blur.value = blur;
    DebugRender.premiumGlass.value = premium;
    DebugRender.frostGhost.value = ghost;
    DebugRender.glassSharing.value = sharing;
    DebugRender.revealClip.value = clip;
    DebugRender.recede.value = recede;
    DebugRender.recedeScale.value = scale;
    DebugRender.recedeDim.value = dim;
    DebugRender.premiumLens.value = lens;
    DebugRender.tabMasking.value = masking;
    debugMatteIgnoresVisibility = !matteFade;
    debugFreezeMattes = false;
    DebugRender.lensOptics.value = optics;
    LiquidGlassRenderObject.analyticGeometry = analytic;
    GlassBackdropGroup.distinctFilters = sharing;
    void repaint(RenderObject o) {
      o.markNeedsPaint();
      o.visitChildren(repaint);
    }

    for (final view in RendererBinding.instance.renderViews) {
      repaint(view);
    }
  }
}

class _Segment {
  _Segment(this.config, this.phase, this.start);

  final String config;
  final String phase;
  final int start;
  int end = 0;
  int mattes = 0;
}

class _Frame {
  const _Frame(this.start, this.build, this.raster);

  final int start, build, raster;
}

/// 自动跑分：按固定脚本切标签、开关助手，几种开关组合轮流来、来回跑几轮，抵掉手机
/// 发热降频带来的漂移。手动录的数据前后两段条件不一样，比不出几毫秒的差别。
class FrameBench extends ChangeNotifier {
  FrameBench._();

  static final instance = FrameBench._();

  /// 外壳登记的驱动；没有外壳时为空，不能跑。
  ShellDriver? driver;

  // 关幻影、关模糊、关共用在模拟器上两遍都和默认没有差别（2026-12-11），换成看
  // 打开助手那段转场本身的几项。
  // 第二组（462d39b）：关掉底下那页的缩小压暗，打开助手从 17-18ms 降到 3.5-4ms，
  // 圆形裁切无关。这一组拆开缩小和压暗，再看缩小时玻璃和模糊占多少。
  // 第三组（7c6eb8f）：打开助手慢在底下那页的缩小（交给 Remi 改一级页的线程）。
  // 这一组看切标签：高画质的开销在底栏本身、移动的透镜还是透镜下的双层遮罩。
  // 第四组（59ca556）：切标签的开销在高画质透镜（透镜标准≈全底栏标准）。透镜淡入
  // 淡出时厚度跟着变，库每帧重画形状贴图；这一组看不重画能省多少（不重画时淡入
  // 淡出那几帧画得略有出入，只用来量）。
  // 第五组（96012e6）：只拦厚度变化不够，透镜动的时候大小也在变，形状贴图照样每帧
  // 重画。冻住形状贴图（画面会错，只用来量）切标签 9.0→5.7ms，关透镜光学无差。
  // 第六组：透镜动的时候不再重画形状贴图，着色器就地算形状（画面与重画贴图一致）。
  // 对照：改前（每帧重画）、冻住贴图（能省到的下限）、透镜标准。
  // 第七组：覆盖四大真实场景（滚动页面、切标签、二级页转场、开关助手），同时输出
  // 构建(UI)与栅格(Raster)耗时，并按渐进模糊 / 高画质玻璃 / 助手退缩缩放做消融对照。
  static const _configs = [
    _Config('默认'),
    _Config('关渐进模糊', blur: false),
    _Config('玻璃标准', premium: false),
    _Config('关助手退缩', scale: false),
    _Config('全关特效', blur: false, premium: false, scale: false),
  ];
  static const _rounds = 3;

  bool _running = false;
  bool get running => _running;
  String _progress = '';
  String get progress => _progress;
  String? _result;
  String? get result => _result;

  final _frames = <_Frame>[];
  final _segments = <_Segment>[];

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _frames.add(_Frame(
        t.timestampInMicroseconds(FramePhase.buildStart),
        t.buildDuration.inMicroseconds,
        t.rasterDuration.inMicroseconds,
      ));
    }
  }

  Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _segment(_Config c, String phase, Future<void> Function() body) async {
    final s = _Segment(c.name, phase, Timeline.now);
    final mattes = LiquidGlassRenderObject.matteBuilds;
    await body();
    s.end = Timeline.now;
    s.mattes = LiquidGlassRenderObject.matteBuilds - mattes;
    _segments.add(s);
  }

  /// 跑一遍，约两分半。跑完回到外壳，结果在 [result]。
  Future<void> run() async {
    final d = driver;
    if (d == null || _running) return;
    _running = true;
    _result = null;
    _frames.clear();
    _segments.clear();
    notifyListeners();
    final saved = _Config(
      '',
      blur: DebugRender.blur.value,
      premium: DebugRender.premiumGlass.value,
      ghost: DebugRender.frostGhost.value,
      sharing: DebugRender.glassSharing.value,
      matteFade: !debugMatteIgnoresVisibility,
      clip: DebugRender.revealClip.value,
      recede: DebugRender.recede.value,
      scale: DebugRender.recedeScale.value,
      dim: DebugRender.recedeDim.value,
      lens: DebugRender.premiumLens.value,
      masking: DebugRender.tabMasking.value,
      optics: DebugRender.lensOptics.value,
      analytic: LiquidGlassRenderObject.analyticGeometry,
    );
    d.navigator.popUntil((r) => r.isFirst);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    try {
      await _wait(1200);
      if (d.tab != 0) {
        d.selectTab(0);
        await _wait(800);
      }
      for (var r = 0; r < _rounds; r++) {
        // 每轮换一个起点，免得总是同一种组合赶上最热的时候。
        for (var k = 0; k < _configs.length; k++) {
          final c = _configs[(k + r) % _configs.length];
          _progress = '第 ${r + 1}/$_rounds 轮 ${c.name}';
          notifyListeners();
          c.apply();
          await _wait(500);
          await _segment(c, '滚动页面', () async {
            for (final tab in [0, 3]) {
              if (d.tab != tab) {
                d.selectTab(tab);
                await _wait(400);
              }
              final ctrl = d.scrollController(tab);
              if (ctrl == null || !ctrl.hasClients) continue;
              final max = ctrl.position.maxScrollExtent;
              if (max < 40) continue;
              final to = max < 720 ? max : 720.0;
              await ctrl.animateTo(to, duration: const Duration(milliseconds: 650), curve: Curves.easeInOut);
              await _wait(120);
              await ctrl.animateTo(0, duration: const Duration(milliseconds: 650), curve: Curves.easeInOut);
              await _wait(120);
            }
            if (d.tab != 0) {
              d.selectTab(0);
              await _wait(400);
            }
          });
          await _segment(c, '切标签', () async {
            for (final i in [1, 2, 3, 0]) {
              d.selectTab(i);
              await _wait(650);
            }
          });
          await _segment(c, '二级页转场', () async {
            for (var n = 0; n < 2; n++) {
              d.openSecondary();
              await _wait(650);
              d.navigator.pop();
              await _wait(650);
            }
          });
          await _segment(c, '开关助手', () async {
            for (var n = 0; n < 2; n++) {
              d.openAssistant();
              await _wait(900);
              d.closeAssistant();
              await _wait(900);
            }
          });
        }
      }
      await _wait(300);
    } finally {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      saved.apply();
      _result = _report();
      _running = false;
      _progress = '';
      notifyListeners();
    }
  }

  String _report() {
    final view = PlatformDispatcher.instance.implicitView;
    final hz = view?.display.refreshRate ?? 60;
    final budget = (1e6 / hz).round();
    final b = StringBuffer()
      ..writeln('RUCGo 自动跑分（$_rounds 轮，组合轮流）')
      ..writeln('刷新率 ${hz.toStringAsFixed(0)}Hz 每帧预算 ${(budget / 1000).toStringAsFixed(1)}ms')
      ..writeln('每格：构建 中位/P90 | 栅格 中位/P90 | 超预算比例 | 玻璃重绘')
      ..writeln();
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    for (final phase in ['滚动页面', '切标签', '二级页转场', '开关助手']) {
      b.writeln('【$phase】');
      for (final c in _configs) {
        final segs = _segments.where((s) => s.config == c.name && s.phase == phase).toList();
        final fs = [
          for (final f in _frames)
            if (segs.any((s) => f.start >= s.start && f.start < s.end)) f,
        ];
        if (fs.isEmpty) {
          b.writeln('${c.name}：无');
          continue;
        }
        final u = fs.map((f) => f.build).toList()..sort();
        final r = fs.map((f) => f.raster).toList()..sort();
        final over = fs.where((f) => f.raster > budget || f.build > budget).length;
        final mattes = segs.fold(0, (a, s) => a + s.mattes);
        // 每轮单独的中位数，看三轮之间漂了多少。
        final perRound = [
          for (final s in segs)
            () {
              final l = [
                for (final f in _frames)
                  if (f.start >= s.start && f.start < s.end) f.raster,
              ]..sort();
              return l.isEmpty ? '-' : ms(l[l.length ~/ 2]);
            }(),
        ];
        final p90Idx = (fs.length * 0.9).floor().clamp(0, fs.length - 1);
        b.writeln('${c.name}：构建 ${ms(u[u.length ~/ 2])}/${ms(u[p90Idx])} | '
            '栅格 ${ms(r[r.length ~/ 2])}/${ms(r[p90Idx])} | '
            '超预算 ${(over * 100 / fs.length).toStringAsFixed(0)}% | 重绘 $mattes   '
            '（各轮栅格中位 ${perRound.join(' ')}，${fs.length} 帧）');
      }
      b.writeln();
    }
    return b.toString();
  }
}

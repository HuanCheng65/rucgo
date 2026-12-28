/// 随消息发的照片和文件：输入条左侧的加号、待发的一排、气泡上的样子。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' hide PickedFile;

import '../../../agent/attachments.dart';
import '../../../design/components.dart';
import '../../../design/floating.dart';
import '../../../design/menu.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/assistant_config.dart';
import '../../../systems/open_file.dart';
import '../../photo_view.dart';
import '../assistant_model_page.dart' show ModelSettingsPage;

/// 选好、还没发出的几个文件。
class PendingFiles extends ChangeNotifier {
  final _files = <PickedFile>[];
  var _reading = 0;
  var _disposed = false;

  List<PickedFile> get files => List.unmodifiable(_files);

  /// 正在读的有几个。
  int get reading => _reading;

  /// 有东西要跟着消息走。
  bool get isNotEmpty => _files.isNotEmpty || _reading > 0;
  bool get isEmpty => !isNotEmpty;

  int get _room => maxSentFiles - _files.length - _reading;

  /// 放回以前选好的。
  void restore(List<PickedFile> files) {
    _files.addAll(files);
    notifyListeners();
  }

  void remove(PickedFile file) {
    _files.remove(file);
    notifyListeners();
  }

  /// 取走去发。
  List<PickedFile> take() {
    final taken = [..._files];
    _files.clear();
    notifyListeners();
    return taken;
  }

  /// 从相册选。
  Future<void> pickPhotos(BuildContext context) => _pick(context, () async {
    final picker = ImagePicker();
    // 只剩一个位置时用单选：多选的上限至少是 2。
    return _photos(
      _room == 1 ? [?await picker.pickImage(source: ImageSource.gallery)] : await picker.pickMultiImage(limit: _room),
    );
  });

  /// 拍一张。
  Future<void> takePhoto(BuildContext context) =>
      _pick(context, () async => _photos([?await ImagePicker().pickImage(source: ImageSource.camera)]));

  /// 从文件里选。
  Future<void> pickFiles(BuildContext context) => _pick(
    context,
    () async => [
      for (final f in await FilePicker.pickFiles())
        if (f.path case final path?) (file: File(path), name: f.name),
    ],
  );

  /// 相册给的名字多是一串数字，统一叫「图片」，重名的发出时编号。
  static List<({File file, String name})> _photos(List<XFile> photos) => [
    for (final p in photos)
      (
        file: File(p.path),
        name:
            '图片${switch (p.path.lastIndexOf('.')) {
              final i when i > p.path.lastIndexOf('/') => p.path.substring(i).toLowerCase(),
              _ => '',
            }}',
      ),
  ];

  Future<void> _pick(BuildContext context, Future<List<({File file, String name})>> Function() from) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_room <= 0) {
      messenger.showRucSnackBar(l10n.attachLimit(maxSentFiles), replace: true);
      return;
    }
    final List<({File file, String name})> picked;
    try {
      picked = await from();
    } on PlatformException {
      messenger.showRucSnackBar(l10n.attachPickFailed, replace: true);
      return;
    }
    await add(picked, l10n: l10n, messenger: messenger);
  }

  /// 加进来：一个一个读，读不了的说明原因。
  Future<void> add(
    List<({File file, String name})> picked, {
    required L10n l10n,
    required ScaffoldMessengerState messenger,
  }) async {
    if (picked.isEmpty || _disposed) return;
    final kept = picked.take(_room).toList();
    if (kept.length < picked.length) messenger.showRucSnackBar(l10n.attachLimit(maxSentFiles), replace: true);
    _reading += kept.length;
    notifyListeners();
    for (final (:file, :name) in kept) {
      PickedFile? read;
      try {
        read = await inspectFile(file, name: name);
      } on UnreadableFileException catch (e) {
        messenger.showRucSnackBar(_reason(l10n, e), replace: true);
      }
      if (_disposed) return;
      _reading--;
      if (read != null) _files.add(read);
      notifyListeners();
    }
  }

  static String _reason(L10n l10n, UnreadableFileException e) => switch (e.reason) {
    UnreadableFile.tooLarge => l10n.attachTooLarge,
    UnreadableFile.unsupported => l10n.attachUnsupported(e.name),
    UnreadableFile.broken => l10n.attachBroken(e.name),
    UnreadableFile.legacyOffice => switch (_extension(e.name)) {
      final x && ('XLS' || 'PPT') => l10n.attachLegacy('.${x.toLowerCase()}', '.${x.toLowerCase()}x'),
      _ => l10n.attachLegacy('.doc', '.docx'),
    },
  };

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

String _extension(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toUpperCase();
}

/// 输入条左侧的加号，点开选相册、拍照、文件。
class AttachButton extends StatelessWidget {
  const AttachButton({super.key, required this.files});

  final PendingFiles files;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    // 输入条本身是玻璃：菜单从加号那一点长出来，不在上面再叠一颗圆钮。
    return RucGlassGroup(
      child: RucMenu(
        semanticLabel: l10n.attachAdd,
        groups: [
          [
            RucMenuItem(
              icon: Icons.photo_library_outlined,
              label: l10n.attachGallery,
              onTap: () => files.pickPhotos(context),
            ),
            RucMenuItem(
              icon: Icons.photo_camera_outlined,
              label: l10n.attachCamera,
              onTap: () => files.takePhoto(context),
            ),
            RucMenuItem(
              icon: Icons.insert_drive_file_outlined,
              label: l10n.attachFile,
              onTap: () => files.pickFiles(context),
            ),
          ],
        ],
        triggerBuilder: (context, toggle) => Semantics(
          button: true,
          label: l10n.attachAdd,
          excludeSemantics: true,
          child: RucPressScale(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: toggle,
              child: SizedBox.square(
                dimension: 44,
                child: Icon(Icons.add_rounded, size: 24, color: context.colors.textPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入框上面待发的一排，下面按需要写一句。
class PendingFilesView extends ConsumerStatefulWidget {
  const PendingFilesView({super.key, required this.files});

  final PendingFiles files;

  @override
  ConsumerState<PendingFilesView> createState() => _PendingFilesViewState();
}

class _PendingFilesViewState extends ConsumerState<PendingFilesView> {
  static const _size = 64.0;

  final _scroll = ScrollController();
  late var _count = files.files.length + files.reading;

  PendingFiles get files => widget.files;

  @override
  void didUpdateWidget(PendingFilesView old) {
    super.didUpdateWidget(old);
    final count = files.files.length + files.reading;
    // 新加的排在最后，一排放不下时跟过去。读完时占位换成文件，宽度会变，也跟一次。
    if (count >= _count) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final end = _scroll.position.maxScrollExtent;
        if (Motion.reduced(context)) {
          _scroll.jumpTo(end);
        } else {
          _scroll.animateTo(end, duration: Motion.enter, curve: Motion.enterCurve);
        }
      });
    }
    _count = count;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    // 底下是玻璃，用半透明的一层，深浅色都看得出边界。
    final tile = context.colors.textPrimary.withValues(alpha: 0.07);
    final config = ref.watch(assistantConfigProvider).value?.llm;
    final blind =
        config != null &&
        files.files.any((f) => f.info.kind == SentKind.image) &&
        !ref.watch(imageInputStoreProvider).support(config).sends;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 滚动时在输入条的圆角里截住。
        ClipRSuperellipse(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.field)),
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.m, 0),
            child: Row(
              spacing: Gap.s,
              children: [
                for (final f in files.files)
                  _Appear(
                    key: ObjectKey(f.source),
                    child: _Removable(
                      onRemove: () => files.remove(f),
                      child: f.info.kind == SentKind.image
                          ? _Photo(file: f.source, info: f.info, width: _size, height: _size, radius: _radius)
                          : _FileTile(
                              file: f.source,
                              info: f.info,
                              width: 216,
                              height: _size,
                              padding: const EdgeInsets.fromLTRB(10, 0, 28, 0),
                              color: tile,
                              radius: _radius,
                            ),
                    ),
                  ),
                for (var i = 0; i < files.reading; i++)
                  Container(
                    width: _size,
                    height: _size,
                    decoration: ShapeDecoration(color: tile, shape: rucShape(_radius)),
                    alignment: Alignment.center,
                    child: const RucSpinner(size: 20),
                  ),
              ],
            ),
          ),
        ),
        if (blind)
          Padding(
            padding: const EdgeInsets.only(left: Gap.l, right: Gap.s),
            child: Row(
              children: [
                Expanded(child: Text(l10n.attachBlind, style: context.type.rowMeta)),
                TextButton(onPressed: () => ModelSettingsPage.open(context), child: Text(l10n.attachChangeModel)),
              ],
            ),
          )
        else if (!ref.watch(attachNoticeProvider))
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
            child: Text(l10n.attachNotice, style: context.type.rowMeta),
          ),
      ],
    );
  }

  /// 输入条的圆角里再内缩一圈。
  static final _radius = Radii.concentric(Radii.field, Gap.m);
}

/// 新加的一个淡入、从 0.8 长到原大。
class _Appear extends StatelessWidget {
  const _Appear({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Motion.enter,
    curve: Motion.enterCurve,
    builder: (context, t, child) => Opacity(
      opacity: t,
      child: Transform.scale(scale: Motion.reduced(context) ? 1 : 0.8 + 0.2 * t, child: child),
    ),
    child: child,
  );
}

/// 右上角带一颗移除。
class _Removable extends StatelessWidget {
  const _Removable({required this.child, required this.onRemove});

  final Widget child;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      child,
      Positioned(
        top: 0,
        right: 0,
        child: Semantics(
          button: true,
          label: L10n.of(context).attachRemove,
          child: RucPressScale(
            scale: 0.88,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: SizedBox.square(
                dimension: 32,
                child: Align(
                  alignment: Alignment.topRight,
                  child: Container(
                    width: 20,
                    height: 20,
                    margin: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(color: Color(0xB8161413), shape: BoxShape.circle),
                    child: const Icon(Icons.close_rounded, size: 14, color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// 一张照片，点开看大图。
class _Photo extends StatelessWidget {
  const _Photo({
    required this.file,
    required this.info,
    required this.width,
    required this.height,
    required this.radius,
  });

  final File file;
  final SentFile info;
  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tag = ('photo', file.path);
    final edge = (width > height ? width : height) * MediaQuery.devicePixelRatioOf(context);
    // 按短边解码：裁成方块时不糊。
    final tall = (info.height ?? 1) > (info.width ?? 1);
    return Semantics(
      button: true,
      label: L10n.of(context).attachViewPhoto,
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => openPhoto(context, FileImage(file), tag: tag),
          child: Hero(
            tag: tag,
            child: Container(
              width: width,
              height: height,
              decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(radius)),
              foregroundDecoration: ShapeDecoration(
                shape: rucShape(radius).copyWith(side: BorderSide(color: c.border, width: 0.5)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.file(
                file,
                fit: BoxFit.cover,
                cacheWidth: tall ? edge.round() : null,
                cacheHeight: tall ? null : edge.round(),
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => Icon(Icons.image_not_supported_outlined, size: 24, color: c.textTertiary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 用手机上的应用打开一个文件。
Future<void> openWithApp(BuildContext context, File file) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = L10n.of(context);
  if (!await openFile(file)) messenger.showRucSnackBar(l10n.attachNoApp, replace: true);
}

/// 一个文件：种类、名字、几页。点了用系统里的应用打开。
class _FileTile extends StatelessWidget {
  const _FileTile({
    required this.file,
    required this.info,
    required this.width,
    required this.padding,
    required this.color,
    required this.radius,
    this.height,
  });

  final File file;
  final SentFile info;
  final double width;
  final double? height;
  final EdgeInsets padding;
  final Color color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final meta = switch ((info.kind, info.count)) {
      (SentKind.pdf || SentKind.slides, final n?) => l10n.attachPages(n),
      (SentKind.sheet, final n?) => l10n.attachSheets(n),
      _ => sizeText(info.size),
    };
    return Semantics(
      button: true,
      label: '${info.name}，$meta',
      excludeSemantics: true,
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => openWithApp(context, file),
          child: Container(
            width: width,
            height: height,
            padding: padding,
            decoration: ShapeDecoration(color: color, shape: rucShape(radius)),
            child: Row(
              spacing: 10,
              children: [
                FileKindBadge(name: info.name, kind: info.kind),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.rowMeta.copyWith(
                          color: context.colors.textPrimary,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                        ),
                      ),
                      Text(meta, maxLines: 1, style: t.rowMeta.copyWith(height: 1.3)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 文件种类的小标，颜色照大家熟悉的：PDF 红、Word 蓝、PPT 橙、Excel 绿。
class FileKindBadge extends StatelessWidget {
  const FileKindBadge({super.key, required this.name, required this.kind});

  final String name;
  final SentKind kind;

  @override
  Widget build(BuildContext context) {
    final extension = _extension(name);
    return Container(
      width: 40,
      height: 44,
      decoration: ShapeDecoration(
        color: switch (kind) {
          SentKind.pdf => const Color(0xFFB4442F),
          SentKind.word => const Color(0xFF2F5FA8),
          SentKind.slides => const Color(0xFFB8622A),
          SentKind.sheet => const Color(0xFF2E7A4E),
          SentKind.text || SentKind.image => const Color(0xFF7A736D),
        },
        shape: rucShape(8),
      ),
      alignment: Alignment.center,
      child: Text(
        extension.isEmpty || extension.length > 4 ? 'TXT' : extension,
        style: context.type.label.copyWith(color: Colors.white, fontSize: 11, height: 1),
        textScaler: TextScaler.noScaling,
      ),
    );
  }
}

/// 气泡上面，随那句话发的照片与文件。
class SentFilesView extends StatelessWidget {
  const SentFilesView(this.sent, {super.key, this.color});

  final Sent sent;

  /// 文件那几张的底色，默认同卡片。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final photos = [
      for (final f in sent.files)
        if (f.kind == SentKind.image) f,
    ];
    // 一张时照比例，宽 120、最高 160；几张时一样大的方块。
    Size size(SentFile f) => photos.length > 1 || f.width == null || f.height == null
        ? const Size.square(96)
        : Size(120, (120 * f.height! / f.width!).clamp(60, 160));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: Gap.xs,
      children: [
        if (photos.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.end,
            spacing: Gap.xs,
            runSpacing: Gap.xs,
            children: [
              for (final f in photos)
                _Photo(
                  file: sent.file(f),
                  info: f,
                  width: size(f).width,
                  height: size(f).height,
                  radius: Radii.control,
                ),
            ],
          ),
        for (final f in sent.files)
          if (f.kind != SentKind.image)
            _FileTile(
              file: sent.file(f),
              info: f,
              width: 264,
              padding: const EdgeInsets.all(Gap.m),
              color: color ?? context.colors.surface,
              radius: Radii.control,
            ),
      ],
    );
  }
}

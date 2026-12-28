/// 回答里 Remi 做好的文件（`<file>`）：点了用手机上的应用打开，右侧是保存和分享。图片直接显示，
/// 点开大图可以保存、分享。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';

import '../../../agent/attachments.dart';
import '../../../agent/campus/images.dart' show imageSize;
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../systems/public_downloads.dart';
import '../../photo_view.dart';
import 'attachments.dart';

/// 图片显示的最高高度，再长的只露上面一截，点开看全图。
const _maxHeight = 420.0;

/// 一起交来的几份：图片一张一张显示，其余的排进同一张卡。
class MadeFiles extends StatelessWidget {
  const MadeFiles(this.files, {super.key, this.docs = const [], this.color});

  final List<File> files;

  /// 能在页面上直接阅读的几份文档，排在文件前面，同一张卡。
  final List<MadeDoc> docs;

  /// 卡的底色；为空是 `surface`。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final photos = [for (final f in files) if (_kindOf(f) == SentKind.image) f];
    final others = [for (final f in files) if (_kindOf(f) != SentKind.image) f];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Gap.xs,
      children: [
        for (final f in photos) MadeFile(f, key: ValueKey(f.path)),
        if (docs.length + others.length > 0)
          DecoratedBox(
            decoration: ShapeDecoration(color: color ?? context.colors.surface, shape: rucShape(Radii.card)),
            child: Column(
              children: [
                for (final d in docs) _DocRow(d),
                for (final f in others) MadeFile._row(f, key: ValueKey(f.path)),
              ],
            ),
          ),
      ],
    );
  }
}

/// 一份文档：标题、开头一句，点了打开。[MadeDoc.updated] 是刚改过，写「已更新」。
typedef MadeDoc = ({String title, String preview, bool updated, void Function(BuildContext context) onTap});

/// 与文件的一行同样大小、左右对齐。
class _DocRow extends StatelessWidget {
  const _DocRow(this.doc);

  final MadeDoc doc;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Semantics(
      button: true,
      child: RucPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => doc.onTap(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.l, Gap.m),
            child: Row(
              spacing: Gap.m,
              children: [
                Container(
                  width: 40,
                  height: 44,
                  decoration: ShapeDecoration(color: const Color(0xFF7A736D), shape: rucShape(8)),
                  child: const Icon(Icons.notes_rounded, size: 22, color: Colors.white),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(doc.title, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (doc.preview.isNotEmpty) Text(doc.preview, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                RucSwitcher(
                  resize: true,
                  alignment: Alignment.centerRight,
                  child: doc.updated
                      ? Text(
                          L10n.of(context).jobResultUpdated,
                          style: t.rowMeta.copyWith(color: c.positive, fontWeight: FontWeight.w600),
                        )
                      : const SizedBox.shrink(),
                ),
                Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

SentKind _kindOf(File file) => switch (file.path.toLowerCase().split('.').last) {
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'bmp' => SentKind.image,
    'pdf' => SentKind.pdf,
    'docx' || 'doc' => SentKind.word,
    'pptx' || 'ppt' => SentKind.slides,
    'xlsx' || 'xls' || 'csv' => SentKind.sheet,
    _ => SentKind.text,
  };

class MadeFile extends StatefulWidget {
  const MadeFile(this.file, {super.key}) : _bare = false;

  /// [MadeFiles] 那张卡里的一行：底由卡片画。
  const MadeFile._row(this.file, {super.key}) : _bare = true;

  final bool _bare;

  final File file;

  @override
  State<MadeFile> createState() => _MadeFileState();
}

class _MadeFileState extends State<MadeFile> {
  File get _file => widget.file;
  String get _name => _file.uri.pathSegments.last;

  late final SentKind _kind = _kindOf(_file);

  late final _image = _kind == SentKind.image ? _load() : null;

  /// 一次读进内存：同一个路径以后可能换成另一张图，按路径缓存会显示成旧的。解不出来的为空。
  Future<({Uint8List bytes, double ratio})?> _load() async {
    try {
      final bytes = await _file.readAsBytes();
      final (:width, :height) = await imageSize(bytes);
      return (bytes: bytes, ratio: height / width);
    } on Object {
      return null;
    }
  }

  Future<void> _save() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (_kind == SentKind.image) {
        await Gal.putImage(_file.path);
        messenger.showRucSnackBar(l10n.webImageSaved, replace: true);
        return;
      }
      final saved = await PublicDownloads.save(_file, name: _name);
      messenger.showRucSnackBar(saved == null ? l10n.fileSaveFailed : l10n.webSavedToDownloads(saved.name), replace: true);
    } on GalException {
      messenger.showRucSnackBar(l10n.fileSaveFailed, replace: true);
    } on PlatformException {
      messenger.showRucSnackBar(l10n.fileSaveFailed, replace: true);
    }
  }

  Future<void> _share() => SharePlus.instance.share(ShareParams(files: [XFile(_file.path)]));

  @override
  Widget build(BuildContext context) {
    if (_image == null) return _tile(context);
    return FutureBuilder(
      future: _image,
      // 高度不过渡：旧对话里往回翻时每张图都会重读，每读一次就伸缩一次，页面会一直动。
      builder: (context, loaded) => RucSwitcher(
        child: switch (loaded) {
          AsyncSnapshot(:final data?) => _photo(context, data),
          AsyncSnapshot(connectionState: ConnectionState.done) => _tile(context),
          _ => const SizedBox(height: 80),
        },
      ),
    );
  }

  Widget _photo(BuildContext context, ({Uint8List bytes, double ratio}) image) {
    final l10n = L10n.of(context);
    final provider = MemoryImage(image.bytes);
    return Semantics(
      button: true,
      label: l10n.attachViewPhoto,
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => openPhoto(
            context,
            provider,
            tag: this,
            actions: (_) => [
              PhotoButton(icon: Icons.file_download_outlined, label: l10n.fileSave, onTap: _save),
              PhotoButton(icon: Icons.share_outlined, label: l10n.webShare, onTap: _share),
            ],
          ),
          child: Hero(
            tag: this,
            child: Container(
              // 背景透明的图多是白底黑字。
              decoration: ShapeDecoration(color: Colors.white, shape: rucShape(Radii.card)),
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (context, box) => Image(
                  image: ResizeImage(
                    provider,
                    width: (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round(),
                    policy: ResizeImagePolicy.fit,
                  ),
                  width: box.maxWidth,
                  height: (box.maxWidth * image.ratio).clamp(0, _maxHeight),
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final size = sizeText(_file.lengthSync());
    Widget button(IconData icon, String label, VoidCallback onTap) => Semantics(
      button: true,
      label: label,
      child: RucPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox.square(dimension: 44, child: Icon(icon, size: 22, color: c.textSecondary)),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.only(right: Gap.xs),
      decoration: ShapeDecoration(color: widget._bare ? Colors.transparent : c.surface, shape: rucShape(Radii.card)),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: '$_name，$size',
              excludeSemantics: true,
              child: RucPressScale(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => openWithApp(context, _file),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, 0, Gap.m),
                    child: Row(
                      spacing: Gap.m,
                      children: [
                        FileKindBadge(name: _name, kind: _kind),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_name, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                              Text(size, style: t.rowMeta),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          button(Icons.file_download_outlined, l10n.fileSave, _save),
          button(Icons.share_outlined, l10n.webShare, _share),
        ],
      ),
    );
  }
}

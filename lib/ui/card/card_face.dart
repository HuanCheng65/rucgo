import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../systems/smartcard/smartcard.dart';
import 'card_format.dart';

/// 官方卡面的宽高比。正面（余额那张）也用这个比例，翻过来才不变形。
const cardFaceAspect = 367 / 231;

/// 官方卡面的设计尺寸：校园卡网页上卡片的逻辑像素大小。下面的坐标都在这个尺寸里。
const cardFaceSize = Size(367, 231);

/// 出示给别人看的卡面，照校园卡网页一比一排。
///
/// 保安认的是这张卡的样子，所以**不按本应用的样式重画**：底图（红底玉兰、印章）与
/// 校徽字标是网页原图，各项的位置、字号、颜色是从网页上量的（2026-11-28）。字体用
/// 系统默认字体，与网页一致，不用本应用的 Manrope。
///
/// 排在 [cardFaceSize] 里，外面用 [FittedBox] 整体缩放；字号不跟系统的字体缩放走，
/// 否则大字号下文字会溢出卡面。
class OfficialCardFace extends ConsumerWidget {
  const OfficialCardFace({super.key, required this.account, required this.photo});

  static const _background = 'assets/card/background.png';
  static const _logo = 'assets/card/logo.png';

  /// 卡面用到的图。翻面之前就该解码好，见 [CardRail]。
  static const assets = [_background, _logo];

  final CardAccount account;
  final AsyncValue<File?> photo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    TextStyle text(double size) => TextStyle(
          inherit: false,
          fontSize: size,
          height: 1.4,
          color: const Color(0xE6000000),
        );
    Widget line(double top, String value, double size) => Positioned(
          left: 199,
          top: top,
          width: 160,
          child: Text(value, maxLines: 1, softWrap: false, style: text(size)),
        );

    return MediaQuery.withNoTextScaling(
      child: FittedBox(
        child: SizedBox.fromSize(
          size: cardFaceSize,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Image.asset(_background,
                      fit: BoxFit.fill),
                ),
                Positioned(
                  left: 20,
                  top: 20,
                  width: 145,
                  height: 29,
                  child: Image.asset(_logo, fit: BoxFit.fill),
                ),
                Positioned(
                  left: 47,
                  top: 73,
                  width: 90,
                  height: 120,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: _Photo(photo: photo),
                  ),
                ),
                line(61, account.holder, 18),
                Positioned(
                  left: 199,
                  top: 91,
                  width: 120,
                  height: 2,
                  child: const ColoredBox(color: Color(0xFFEEEEEE)),
                ),
                line(98, l10n.cardFaceKind(account.kind), 14),
                line(123, l10n.cardFaceSerial(account.serial), 14),
                line(148, l10n.cardFaceBalance(yuan(account.balance)), 14),
                line(194, l10n.cardFaceStatus(account.statusLabel), 9),
                line(212, l10n.cardFaceValidUntil(_ymd(account.validUntil)), 9),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 网页上的写法：`2029-08-10`。
String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

/// 照片框。没有登记照片与取不到照片要分开：前者是正常情况，后者是故障，打个记号。
class _Photo extends StatelessWidget {
  const _Photo({required this.photo});

  final AsyncValue<File?> photo;

  @override
  Widget build(BuildContext context) {
    const blank = Color(0xFFDCD8D2);
    const mark = Color(0xFFB9B3AB);
    return switch (photo) {
      AsyncValue(value: final File file?) =>
        Image.file(file, fit: BoxFit.cover),
      AsyncValue(hasError: true, isLoading: false) => const ColoredBox(
          color: blank,
          child: Center(
              child: Icon(Icons.error_outline_rounded, color: mark, size: 28)),
        ),
      AsyncValue(hasValue: true) => const ColoredBox(
          color: blank,
          child: Center(child: Icon(Icons.person_rounded, color: mark, size: 56)),
        ),
      _ => const ColoredBox(color: blank),
    };
  }
}

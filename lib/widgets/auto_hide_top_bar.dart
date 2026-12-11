// lib/widgets/auto_hide_top_bar.dart
//
// モバイルレイアウトの AppBar をタイムラインのスクロールに連動して隠す仕組み。
//
// 方式: バーを本文の「上に重ねて」平行移動する (本文の高さは一切変えない)。
// 本文側のリストは先頭にバーの高さぶんの上余白を持ち、バーが隠れた分だけ
// 見える範囲が広がる。本文を resize する方式 (AnimatedSize / heightFactor) は
//   - リストの viewport 高さが毎フレーム変わり、scrollable_positioned_list の
//     alignment (viewport 高さ比) で持っているスクロール位置がずれる
//   - 指で動かした量 + バーの高さぶん中身が動くので、指に追従しなくなる
// ため採らない。詳細は docs/timeline-internals.md「AppBar の自動隠し」。

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// 自動で隠れる上部バーの状態 (どれだけ隠れているか) を持つコントローラ。
///
/// 駆動するのは表示中のタイムライン ([ColumnTimelineView]) で、
///  - ユーザーのスクロール量を [applyScrollDelta] で流し込む
///  - 「リストが先頭からどれだけスクロールされているか」を [setLimit] で
///    申告する (バーはその量までしか隠れない = 先頭付近でバーの下に空白が
///    見えることがない)
///  - スクロールが止まったら [settle] で中途半端な位置を解消する
class AutoHideTopBarController {
  AutoHideTopBarController({
    required TickerProvider vsync,
    required this.extent,
  }) : _hidden = AnimationController.unbounded(vsync: vsync, value: 0);

  /// バーの高さ (= 隠れる最大量)。
  final double extent;

  final AnimationController _hidden;
  double _limit = 0;
  double? _animationTarget;
  bool _disposed = false;

  static const _snapDuration = Duration(milliseconds: 180);

  /// バーが隠れている量 (0 = 全部見えている 〜 [extent] = 全部隠れている)。
  ValueListenable<double> get hidden => _hidden;

  /// バーのうち、いま見えている高さ。
  double get visibleExtent => extent - _hidden.value;

  /// 現在の上限 (テスト / デバッグ用)。
  @visibleForTesting
  double get limit => _limit;

  /// ユーザーのスクロール量を反映する。正 = 下方向 (古い投稿へ) = 隠す側。
  void applyScrollDelta(double delta) {
    if (delta == 0) return;
    _mutate(() {
      final next = (_hidden.value + delta).clamp(0.0, _limit);
      _stopAnimation();
      if (next != _hidden.value) _hidden.value = next;
    });
  }

  /// バーが隠れてよい上限を設定する。リストが先頭から [limit] px しか
  /// スクロールされていないなら、バーもそこまでしか隠さない。
  void setLimit(double limit) {
    final next = limit.clamp(0.0, extent);
    if (next == _limit) return;
    _limit = next;
    _mutate(() {
      final target = _animationTarget;
      if (target != null && target > _limit) _stopAnimation();
      if (_hidden.value > _limit) _hidden.value = _limit;
    });
  }

  /// スクロールが止まった時に呼ぶ。バーが半端な位置にあれば、近い側
  /// (全部表示 / 全部隠す) へアニメーションで寄せる。先頭付近 (上限が
  /// [extent] 未満) では全部隠せないので必ず表示側に寄せる。
  void settle() {
    _mutate(() {
      if (_animationTarget != null) return; // 既に寄せている最中
      final value = _hidden.value;
      if (value <= 0) return;
      final target =
          (value < extent / 2 || _limit < extent) ? 0.0 : extent;
      if (target == value) return;
      _animateTo(target);
    });
  }

  /// バーを表示する (カラム切替の横スワイプ中や、先頭へ戻る操作など)。
  void show({bool animate = true}) {
    _mutate(() {
      if (_animationTarget == 0) return; // 既に表示へ向かっている
      if (_hidden.value == 0) {
        _stopAnimation();
        return;
      }
      if (animate) {
        _animateTo(0);
      } else {
        _stopAnimation();
        _hidden.value = 0;
      }
    });
  }

  /// 上限を 0 に戻してバーを表示する。表示中のカラムが切り替わった時に
  /// 呼ぶ (新しいカラムのタイムラインが改めて [setLimit] するまで隠さない)。
  void collapseLimit() {
    _limit = 0;
    show();
  }

  void dispose() {
    _disposed = true;
    _hidden.dispose();
  }

  void _animateTo(double target) {
    _animationTarget = target;
    _hidden
        .animateTo(target, duration: _snapDuration, curve: Curves.easeOutCubic)
        .whenComplete(() {
      if (_animationTarget == target) _animationTarget = null;
    });
  }

  void _stopAnimation() {
    _animationTarget = null;
    if (_hidden.isAnimating) _hidden.stop();
  }

  /// build / layout / paint の最中 (persistentCallbacks) に値を変えると、
  /// 購読している AnimatedBuilder が `setState() called during build` で
  /// 落ちる。スクロール通知は layout 中に飛んでくることがあるので
  /// (docs/pitfalls.md「スクロール通知中の同期 setState」)、その場合だけ
  /// 次フレームに回す。
  void _mutate(VoidCallback fn) {
    if (_disposed) return;
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) {
        if (!_disposed) fn();
      });
      return;
    }
    fn();
  }
}

/// [child] (本文) の上に [bar] を重ね、[controller] の値だけ上へずらして
/// 描く。本文の大きさは変わらない。[bar] の高さは `controller.extent`。
class AutoHideTopBarLayout extends StatelessWidget {
  const AutoHideTopBarLayout({
    super.key,
    required this.controller,
    required this.bar,
    required this.child,
  });

  final AutoHideTopBarController controller;
  final Widget bar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: controller.extent,
          // 上へ逃げたぶんは切り落とす (ステータスバー領域にはみ出させない)。
          // 隠れている間は当たり判定もバーごと動くので、下のリストを触れる。
          child: ClipRect(
            child: AnimatedBuilder(
              animation: controller.hidden,
              // バー自体は動かすだけで描き直さない
              child: RepaintBoundary(child: bar),
              builder: (context, child) => Transform.translate(
                offset: Offset(0, -controller.hidden.value),
                child: child,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

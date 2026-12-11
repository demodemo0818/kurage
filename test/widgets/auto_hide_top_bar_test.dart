import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kurage/widgets/auto_hide_top_bar.dart';

void main() {
  const extent = 90.0;

  AutoHideTopBarController newController(WidgetTester tester) {
    final c = AutoHideTopBarController(vsync: tester, extent: extent);
    addTearDown(c.dispose);
    return c;
  }

  group('AutoHideTopBarController', () {
    testWidgets('スクロール量ぶん隠れ、上限と 0 で止まる', (tester) async {
      final c = newController(tester)..setLimit(extent);

      c.applyScrollDelta(30);
      expect(c.hidden.value, 30);
      expect(c.visibleExtent, 60);

      c.applyScrollDelta(100);
      expect(c.hidden.value, extent);

      c.applyScrollDelta(-20);
      expect(c.hidden.value, 70);

      c.applyScrollDelta(-500);
      expect(c.hidden.value, 0);
    });

    testWidgets('上限 (先頭からのスクロール量) までしか隠れない', (tester) async {
      final c = newController(tester);

      // 上限を申告するまでは隠れない
      c.applyScrollDelta(50);
      expect(c.hidden.value, 0);

      c.setLimit(40);
      c.applyScrollDelta(50);
      expect(c.hidden.value, 40);

      // 上限が下がったら (= リストが先頭側へ移動した) その場で戻す
      c.setLimit(10);
      expect(c.hidden.value, 10);

      // 範囲外の値は 0..extent に丸める
      c.setLimit(1000);
      expect(c.limit, extent);
      c.setLimit(-5);
      expect(c.limit, 0);
      expect(c.hidden.value, 0);
    });

    testWidgets('settle: 半分未満なら表示へ、半分以上なら隠す側へ寄せる', (tester) async {
      final c = newController(tester)..setLimit(extent);

      c.applyScrollDelta(20);
      c.settle();
      await tester.pumpAndSettle();
      expect(c.hidden.value, 0);

      c.applyScrollDelta(70);
      c.settle();
      await tester.pumpAndSettle();
      expect(c.hidden.value, extent);
    });

    testWidgets('settle: 先頭付近 (全部は隠せない) では必ず表示へ寄せる', (tester) async {
      final c = newController(tester)..setLimit(60);

      c.applyScrollDelta(60);
      expect(c.hidden.value, 60);
      c.settle();
      await tester.pumpAndSettle();
      expect(c.hidden.value, 0);
    });

    testWidgets('寄せている途中でスクロールされたらアニメーションを止めて追従する', (tester) async {
      final c = newController(tester)..setLimit(extent);

      c.applyScrollDelta(70);
      c.settle(); // → extent へ
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final mid = c.hidden.value;
      expect(mid, greaterThan(70));
      expect(mid, lessThan(extent));

      c.applyScrollDelta(-10);
      expect(c.hidden.value, mid - 10);
      await tester.pumpAndSettle();
      expect(c.hidden.value, mid - 10); // アニメーションは再開しない
    });

    testWidgets('show / collapseLimit でバーが戻る', (tester) async {
      final c = newController(tester)..setLimit(extent);

      c.applyScrollDelta(extent);
      c.show();
      await tester.pumpAndSettle();
      expect(c.hidden.value, 0);
      // show は上限を変えないので、またスクロールすれば隠れる
      c.applyScrollDelta(extent);
      expect(c.hidden.value, extent);

      c.collapseLimit();
      await tester.pumpAndSettle();
      expect(c.hidden.value, 0);
      // collapseLimit の後は、改めて上限が申告されるまで隠れない
      c.applyScrollDelta(50);
      expect(c.hidden.value, 0);
    });

    testWidgets('layout 中に値を変えても例外にならず、次フレームで反映される', (tester) async {
      final c = newController(tester)..setLimit(extent);
      var pushDuringLayout = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              // 先に build 済みの購読者。layout 中に通知が飛ぶと
              // `setState() called during build` になる構成。
              AnimatedBuilder(
                animation: c.hidden,
                builder: (_, _) => SizedBox(height: c.visibleExtent),
              ),
              Expanded(
                child: LayoutBuilder(builder: (_, _) {
                  if (pushDuringLayout) {
                    pushDuringLayout = false;
                    c.applyScrollDelta(25);
                  }
                  return const SizedBox.expand();
                }),
              ),
            ],
          ),
        ),
      );

      pushDuringLayout = true;
      // LayoutBuilder を組み直させる (制約を変える)
      tester.view.physicalSize = tester.view.physicalSize * 0.9;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(c.hidden.value, 25);
    });
  });

  group('AutoHideTopBarLayout', () {
    testWidgets('バーは本文に重なり、隠れた分だけ上へずれて当たり判定も外れる', (tester) async {
      final c = newController(tester)..setLimit(extent);
      var barTaps = 0;
      var bodyTaps = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AutoHideTopBarLayout(
            controller: c,
            bar: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => barTaps++,
              child: const SizedBox.expand(key: ValueKey('bar')),
            ),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => bodyTaps++,
              child: const SizedBox.expand(key: ValueKey('body')),
            ),
          ),
        ),
      );

      // 本文はバーの下ではなく、画面全体を占める (高さが変わらない)
      final screen = tester.getSize(find.byType(AutoHideTopBarLayout));
      expect(tester.getSize(find.byKey(const ValueKey('body'))), screen);
      expect(tester.getTopLeft(find.byKey(const ValueKey('bar'))).dy, 0);
      expect(tester.getSize(find.byKey(const ValueKey('bar'))).height, extent);

      await tester.tapAt(const Offset(50, 45));
      expect((barTaps, bodyTaps), (1, 0));

      c.applyScrollDelta(60);
      await tester.pump();
      expect(tester.getTopLeft(find.byKey(const ValueKey('bar'))).dy, -60);
      // 本文の大きさは変わらない
      expect(tester.getSize(find.byKey(const ValueKey('body'))), screen);
      // 残っている下 30px はバー、その下は本文
      await tester.tapAt(const Offset(50, 15));
      expect((barTaps, bodyTaps), (2, 0));
      await tester.tapAt(const Offset(50, 45));
      expect((barTaps, bodyTaps), (2, 1));

      c.applyScrollDelta(30);
      await tester.pump();
      // 全部隠れたら、バーがあった場所は本文に届く
      await tester.tapAt(const Offset(50, 15));
      expect((barTaps, bodyTaps), (2, 2));
    });
  });
}

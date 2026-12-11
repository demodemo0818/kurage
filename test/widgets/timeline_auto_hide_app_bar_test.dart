// AppBar 自動隠し (ColumnTimelineView.topBar) とタイムライン本体の連動テスト。
//
// 実物の ColumnTimelineView を、MockClient の偽ホームタイムラインに繋いで
// 動かす。確認するのは「AppBar が重なっている前提のスクロール位置の扱い」:
//  - 先頭では最初の投稿が AppBar の直下に来る (裏に潜らない / 空白が出ない)
//  - 下へスクロールすると AppBar が隠れ、上へ戻すと出る
//  - アンカー復元 / 先頭へ戻る操作で位置が AppBar の高さぶんずれない
//
// PostTile の画像 (アバター等) はテスト環境では読めないが、表示に失敗する
// だけでレイアウトには影響しない。

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kurage/l10n/l10n.dart';
import 'package:kurage/pages/main_page.dart';
import 'package:kurage/providers/settings_provider.dart';
import 'package:kurage/services/mastodon_api.dart' as api;
import 'package:kurage/widgets/auto_hide_top_bar.dart';
import 'package:kurage/widgets/timeline_view.dart';

const _extent = 90.0;
const _postCount = 40;

const _accountJson = {
  'id': 'acct-1',
  'instanceUrl': 'https://example.test',
  'accessToken': 'token-1',
  'username': 'alice',
  'displayName': 'Alice',
  'avatarUrl': '',
};

const _column = <String, dynamic>{
  'title': 'home',
  'sources': [
    {'accountId': 'acct-1', 'timelineType': 'home'},
  ],
};

/// 新しい順に n 番目 (0 始まり) の投稿の id。
String _postId(int n) => '${2000 - n}';

Map<String, dynamic> _statusJson(int n) => {
      'id': _postId(n),
      'content': '<p>post $n</p>',
      'created_at': DateTime.utc(2026, 6, 1, 12)
          .subtract(Duration(minutes: n))
          .toIso8601String(),
      'visibility': 'public',
      'account': {
        'id': 'u1',
        'username': 'bob',
        'acct': 'bob',
        'display_name': 'Bob',
        'url': 'https://example.test/@bob',
        'avatar': '',
        'header': '',
      },
    };

http.Response _json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  /// 次の差分取得 (since_id 付き) で 1 回だけ返す新着。
  var newOnRefresh = <Map<String, dynamic>>[];

  setUpAll(() async {
    // mastodon_api の `_cacheBox` 用。メモリ上の Box にしてファイル IO を避ける
    // (testWidgets の FakeAsync では実 IO の Future が完了しない)。
    await Hive.openBox<String>('timelineCache', bytes: Uint8List(0));
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'accounts': jsonEncode([_accountJson]),
      // SSE は張らない (flutter_test の HTTP 遮断で再接続を繰り返すだけ)
      'appearanceSettings': jsonEncode({
        'streamingEnabled': false,
        // 投稿タップでアクションバーを開閉させる (アンカー張り替えの経路)
        'showPostActions': false,
      }),
    });
    ColumnTimelineViewState.clearAllCache();
    newOnRefresh = [];
    api.httpClient = MockClient((req) async {
      if (req.url.path == '/api/v1/timelines/home') {
        final q = req.url.queryParameters;
        if (q.containsKey('since_id') || q.containsKey('min_id')) {
          final fresh = newOnRefresh;
          newOnRefresh = [];
          return _json(fresh);
        }
        // 追加読み込みは空 (初回の 1 ページだけ返す)
        if (q.containsKey('max_id')) return _json(const []);
        return _json([for (var i = 0; i < _postCount; i++) _statusJson(i)]);
      }
      return _json(const []);
    });
  });

  late AutoHideTopBarController bar;
  late GlobalKey<ColumnTimelineViewState> timelineKey;

  Future<void> waitForFirstPost(WidgetTester tester) async {
    // アカウント / 設定の読み込み → 初回フェッチ → リスト表示まで回す
    // (Status のデコードは compute = 別 isolate なので、実時間も進める)
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byKey(ValueKey('post_${_postId(0)}')).evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(ValueKey('post_${_postId(0)}')), findsOneWidget);
    await settle(tester);
  }

  Future<void> pumpTimeline(WidgetTester tester, {bool withBar = true}) async {
    bar = AutoHideTopBarController(vsync: tester, extent: _extent);
    addTearDown(bar.dispose);
    timelineKey = GlobalKey<ColumnTimelineViewState>();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AutoHideTopBarLayout(
              controller: bar,
              bar: const ColoredBox(
                color: Colors.blue,
                child: SizedBox.expand(key: ValueKey('bar')),
              ),
              child: ColumnTimelineView(
                key: timelineKey,
                column: _column,
                isActive: true,
                topBar: withBar ? bar : null,
              ),
            ),
          ),
        ),
      ),
    );
    await waitForFirstPost(tester);
  }

  double postTop(WidgetTester tester, int n) =>
      tester.getTopLeft(find.byKey(ValueKey('post_${_postId(n)}'))).dy;

  /// いま画面に組まれている投稿のうち最も上のものの (番号, 上端 px)。
  (int, double) topMostPost(WidgetTester tester) {
    (int, double)? best;
    for (var n = -3; n < _postCount; n++) {
      final f = find.byKey(ValueKey('post_${_postId(n)}'));
      if (f.evaluate().isEmpty) continue;
      final dy = tester.getTopLeft(f).dy;
      if (best == null || dy < best.$2) best = (n, dy);
    }
    return best!;
  }

  Future<void> dragList(WidgetTester tester, double dy) async {
    await tester.drag(find.byType(ColumnTimelineView), Offset(0, dy));
    await settle(tester);
  }

  /// 複数フレームにまたがるドラッグ (実機の指の動きに近い)。AppBar が隠れて
  /// よい量はリストの位置から 1 フレーム遅れで決まるので、1 フレームで
  /// 一気に動かす `dragList` では先頭から隠れていく動きを再現できない。
  Future<void> scrollDown(WidgetTester tester, double distance) async {
    await tester.timedDrag(
      find.byType(ColumnTimelineView),
      Offset(0, -distance),
      const Duration(milliseconds: 300),
    );
    await settle(tester, const Duration(seconds: 3)); // 慣性が止まるまで
  }

  testWidgets('先頭では最初の投稿が AppBar の直下に来る', (tester) async {
    await pumpTimeline(tester);
    expect(bar.hidden.value, 0);
    expect(postTop(tester, 0), _extent);
  });

  testWidgets('下へスクロールすると AppBar が隠れ、少し戻すと出る', (tester) async {
    await pumpTimeline(tester);

    await scrollDown(tester, 400);
    expect(bar.hidden.value, _extent);
    expect(tester.getTopLeft(find.byKey(const ValueKey('bar'))).dy, -_extent);

    // 半分以上戻せば、指を離した時に全部出る (投稿のタップ判定と競合する
    // ので、ドラッグと確定するまでの約 20px はスクロール量に入らない)
    await dragList(tester, 80);
    expect(bar.hidden.value, 0);
  });

  testWidgets('先頭付近では AppBar の跡に空白を作らず、止まれば AppBar が戻る', (tester) async {
    await pumpTimeline(tester);

    // 指を離さずに 60px だけ下へ。AppBar は投稿の動きより先に隠れない
    final gesture = await tester.startGesture(const Offset(400, 400));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    await tester.pump();
    final firstTop = postTop(tester, 0);
    final barBottom = _extent - bar.hidden.value;
    expect(firstTop, lessThan(_extent));
    expect(barBottom, greaterThanOrEqualTo(firstTop)); // 空白なし

    await gesture.up();
    await settle(tester);
    expect(bar.hidden.value, 0);
  });

  testWidgets('先頭へ戻ると AppBar が出て、最初の投稿はその直下', (tester) async {
    await pumpTimeline(tester);

    // 近い場合 (最初の投稿がまだ組まれている)
    await dragList(tester, -30);
    timelineKey.currentState!.scrollToTop();
    await settle(tester, const Duration(milliseconds: 600));
    expect(bar.hidden.value, 0);
    expect(postTop(tester, 0), _extent);

    // 遠い場合
    await scrollDown(tester, 400);
    await scrollDown(tester, 400);
    expect(find.byKey(ValueKey('post_${_postId(0)}')), findsNothing);
    expect(bar.hidden.value, _extent);
    timelineKey.currentState!.scrollToTop();
    await settle(tester, const Duration(milliseconds: 600));
    expect(bar.hidden.value, 0);
    // scrollTo は px に丸めた位置から目標を計算するので 1px 未満の端数が残る
    // (パッケージの仕様。AppBar 無しでも同じ)
    expect(postTop(tester, 0), closeTo(_extent, 1));
  });

  /// 新着 3 件 (番号 -1 〜 -3) が届く更新を実行する。
  Future<void> refreshWithNewPosts(WidgetTester tester) async {
    newOnRefresh = [for (var n = -3; n <= -1; n++) _statusJson(n)];
    await tester.runAsync(() => timelineKey.currentState!.refresh());
    await settle(tester);
    expect(newOnRefresh, isEmpty, reason: '差分取得が走っていない');
  }

  testWidgets('更新で新着が上に入っても、見ている位置が動かない (先頭の投稿がアンカー)',
      (tester) async {
    await pumpTimeline(tester);

    // 最初の投稿が少しだけ AppBar の裏に入った位置。この投稿は index 0 なので
    // AppBar ぶんの上余白を持っているが、新着が入ると index 3 になって余白が
    // 外れる。アンカーの読み書きの補正が無いと、余白ぶん上へずれる。
    await dragList(tester, -50);
    final before = postTop(tester, 0);
    expect(before, inExclusiveRange(0, _extent));

    await refreshWithNewPosts(tester);
    expect(postTop(tester, 0), closeTo(before, 1));
    // 新着は上に積まれている (見えている範囲のすぐ上)
    expect(postTop(tester, -1), lessThan(postTop(tester, 0)));
  });

  testWidgets('更新で新着が上に入っても、見ている位置が動かない (2 件目以降がアンカー)',
      (tester) async {
    await pumpTimeline(tester);

    await scrollDown(tester, 400);
    final before = topMostPost(tester);
    expect(before.$1, greaterThan(0));

    await refreshWithNewPosts(tester);
    // アンカー復元は px に丸めた位置で行われるので 1px 未満の端数は動く
    expect(postTop(tester, before.$1), closeTo(before.$2, 1));
  });

  testWidgets('先頭の投稿をタップしてアクションバーを開いても、投稿の位置が動かない',
      (tester) async {
    await pumpTimeline(tester);

    // タップされた投稿は、高さが変わる前に自分をアンカーに張り替える
    // (_setAnchorToPost)。index 0 は AppBar ぶんの上余白を持つので、
    // 読んだ位置をそのまま書き戻すと余白ぶん下へずれる。
    await dragList(tester, -50);
    final before = postTop(tester, 0);
    expect(before, inExclusiveRange(0, _extent));
    final heightBefore =
        tester.getSize(find.byKey(ValueKey('post_${_postId(0)}'))).height;

    await tester.tap(find.textContaining('post 0', findRichText: true).first);
    await settle(tester);
    expect(
      tester.getSize(find.byKey(ValueKey('post_${_postId(0)}'))).height,
      greaterThan(heightBefore),
      reason: 'アクションバーが開いていない',
    );
    expect(postTop(tester, 0), closeTo(before, 1));
  });

  testWidgets('topBar を渡さなければ上余白は無い (従来どおり)', (tester) async {
    await pumpTimeline(tester, withBar: false);
    expect(postTop(tester, 0), 0);

    await dragList(tester, -50);
    final before = postTop(tester, 0);
    expect(before, lessThan(0));
    await refreshWithNewPosts(tester);
    expect(postTop(tester, 0), closeTo(before, 1));
  });

  testWidgets('先頭にいる時の新着は、AppBar の下に積まれて未読になる', (tester) async {
    await pumpTimeline(tester);

    // 先頭の投稿がアンカー (上端は AppBar の直下 = 余白のぶん下がった位置)
    await refreshWithNewPosts(tester);
    expect(postTop(tester, 0), _extent);

    // 先頭へ戻れば新着が AppBar の直下に出る
    timelineKey.currentState!.scrollToTop();
    await settle(tester, const Duration(milliseconds: 600));
    expect(postTop(tester, -3), closeTo(_extent, 1));
    expect(bar.hidden.value, 0);
  });

  group('MainPage (モバイルレイアウト)', () {
    const toolbarHeight = kToolbarHeight;
    const barExtent = kToolbarHeight + 34;

    Future<void> pumpMainPage(
      WidgetTester tester, {
      required bool autoHide,
    }) async {
      SharedPreferences.setMockInitialValues({
        'accounts': jsonEncode([_accountJson]),
        'columns': jsonEncode([
          _column,
          {
            'title': 'local',
            'sources': [
              {'accountId': 'acct-1', 'timelineType': 'local'},
            ],
          },
        ]),
        'appearanceSettings': jsonEncode({
          'streamingEnabled': false,
          'hideAppBarOnScroll': autoHide,
        }),
      });
      // スマホ相当の幅 (ワイドレイアウトの閾値未満)
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('ja'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MainPage(),
          ),
        ),
      );
      await waitForFirstPost(tester);
    }

    double tabBarTop(WidgetTester tester) =>
        tester.getTopLeft(find.byType(TabBar)).dy;

    State homeTimelineState(WidgetTester tester) =>
        tester.state(find.byType(ColumnTimelineView).first);

    testWidgets('自動隠し ON: AppBar が本文に重なり、下スクロールで画面外へ出る', (tester) async {
      await pumpMainPage(tester, autoHide: true);

      expect(tabBarTop(tester), toolbarHeight);
      expect(postTop(tester, 0), barExtent);

      await scrollDown(tester, 400);
      expect(tabBarTop(tester), toolbarHeight - barExtent);
      // 本文 (タイムライン) は画面の上端まで使える
      expect(tester.getTopLeft(find.byType(ColumnTimelineView).first).dy, 0);

      // 隣のカラムへスワイプし始めると AppBar が戻る
      await tester.drag(find.byType(TabBarView), const Offset(-150, 0));
      await settle(tester);
      expect(tabBarTop(tester), toolbarHeight);
    });

    testWidgets('自動隠し OFF: AppBar は動かず、本文はその下 (従来どおり)', (tester) async {
      await pumpMainPage(tester, autoHide: false);

      expect(tabBarTop(tester), toolbarHeight);
      expect(postTop(tester, 0), barExtent);
      expect(
        tester.getTopLeft(find.byType(ColumnTimelineView).first).dy,
        barExtent,
      );

      await scrollDown(tester, 400);
      expect(tabBarTop(tester), toolbarHeight);
    });

    testWidgets('設定の切替でタイムラインの State が作り直されない', (tester) async {
      await pumpMainPage(tester, autoHide: false);
      await scrollDown(tester, 400);
      final state = homeTimelineState(tester);
      final settings = ProviderScope.containerOf(
        tester.element(find.byType(MainPage)),
      ).read(settingsProvider.notifier);

      await tester.runAsync(() => settings.setHideAppBarOnScroll(true));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(homeTimelineState(tester), same(state));
      expect(tester.getTopLeft(find.byType(ColumnTimelineView).first).dy, 0);

      await scrollDown(tester, 400);
      expect(tabBarTop(tester), toolbarHeight - barExtent);

      await tester.runAsync(() => settings.setHideAppBarOnScroll(false));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(homeTimelineState(tester), same(state));
      expect(tabBarTop(tester), toolbarHeight);
    });
  });
}

/// アニメーション (AppBar の寄せ / scrollTo) が終わるまで時間を進める。
/// PostTile に常駐タイマーがあっても止まらないよう pumpAndSettle は使わない。
Future<void> settle(
  WidgetTester tester, [
  Duration total = const Duration(milliseconds: 400),
]) async {
  const step = Duration(milliseconds: 20);
  for (var t = Duration.zero; t < total; t += step) {
    await tester.pump(step);
  }
}

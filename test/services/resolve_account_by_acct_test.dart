// resolveAccountByAcct のテスト。
//
// 回帰: fedibird のアカウントで「別のアカウントから開く」と、対象
// `sasakei31@fedibird.com` が自インスタンスのローカルユーザー扱いになり、
// ドメイン無しの `sasakei31` で /api/v2/search (あいまい検索) の先頭を採って
// いたため、同名の `sasakei31@vivaldi.net` が開いていた。
//
// `httpClient` を MockClient に差し替えて検証する (Hive は触らない)。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kurage/services/mastodon_api.dart';

void main() {
  const base = 'https://fedibird.com';
  const token = 'tok';

  Map<String, dynamic> acc(String id, String acct) => {
        'id': id,
        'username': acct.split('@').first,
        'acct': acct,
      };

  late List<http.Request> captured;

  /// lookup は [lookup] があればそれを 200 で、無ければ 404 を返す。
  /// search は [search] をそのまま返す。
  void mock({Map<String, dynamic>? lookup, List<Map<String, dynamic>>? search}) {
    captured = [];
    httpClient = MockClient((req) async {
      captured.add(req);
      if (req.url.path == '/api/v1/accounts/lookup') {
        return lookup == null
            ? http.Response('{"error":"Record not found"}', 404)
            : http.Response(jsonEncode(lookup), 200);
      }
      if (req.url.path == '/api/v2/search') {
        return http.Response(
            jsonEncode({'accounts': search ?? const []}), 200);
      }
      return http.Response('', 500);
    });
  }

  tearDown(() {
    httpClient = http.Client();
  });

  test('ローカル名は lookup で完全一致解決し、search の先頭は使わない', () async {
    mock(
      lookup: acc('10', 'sasakei31'),
      search: [acc('99', 'sasakei31@vivaldi.net'), acc('10', 'sasakei31')],
    );
    final a = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: 'sasakei31');
    expect(a!.id, '10');
    expect(captured.single.url.path, '/api/v1/accounts/lookup');
    expect(captured.single.url.queryParameters['acct'], 'sasakei31');
  });

  test('自ホストのドメイン付き acct はローカル名として lookup する', () async {
    mock(lookup: acc('10', 'sasakei31'));
    final a = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: '@sasakei31@fedibird.com');
    expect(a!.id, '10');
    expect(captured.single.url.queryParameters['acct'], 'sasakei31');
  });

  test('lookup 失敗時の search fallback は acct 完全一致のものを採る', () async {
    mock(search: [acc('99', 'sasakei31@vivaldi.net'), acc('10', 'sasakei31')]);
    final a = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: 'sasakei31');
    expect(a!.id, '10');
  });

  test('ローカル名で完全一致が無ければ別サーバーの同名を返さず null', () async {
    mock(search: [acc('99', 'sasakei31@vivaldi.net')]);
    final a = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: 'sasakei31');
    expect(a, isNull);
  });

  test('リモート acct は完全一致を優先し、無ければ先頭 (WEB_DOMAIN 違い) を採る',
      () async {
    mock(search: [
      acc('1', 'foo@other.example'),
      acc('2', 'foo@example.org'),
    ]);
    final exact = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: 'foo@Example.org');
    expect(exact!.id, '2');

    mock(search: [acc('3', 'foo@vivaldi.net')]);
    final webDomain = await resolveAccountByAcct(
        instanceUrl: base, accessToken: token, acct: 'foo@social.vivaldi.net');
    expect(webDomain!.id, '3');
  });
}

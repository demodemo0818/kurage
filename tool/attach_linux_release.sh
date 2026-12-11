#!/usr/bin/env bash
# Linux の tar.gz を GitHub Release に添付する (build-linux.yml の release ジョブ用)。
#
# Release は release-windows.yml が作るので、現れるまで待ってから添付する。
# 上限まで待っても現れなければ (Windows 側の失敗)、自分で Release を作る。
#
# 環境変数:
#   TAG               添付先のタグ (例: v1.5.0)。必須
#   GH_TOKEN          gh の認証 (contents: write)
#   WAIT_ATTEMPTS     Release を確認する回数 (既定 90)
#   WAIT_INTERVAL_SEC 確認の間隔 (既定 30 秒。既定値どうしで最大 45 分待つ)
set -euo pipefail
shopt -s nullglob

: "${TAG:?TAG を指定してください}"
attempts="${WAIT_ATTEMPTS:-90}"
interval="${WAIT_INTERVAL_SEC:-30}"

assets=(dist/kurage-*-linux-x64.tar.gz)
if [ "${#assets[@]}" -eq 0 ]; then
  echo "::error::dist に Linux の成果物がありません"
  exit 1
fi

for ((i = 1; i <= attempts; i++)); do
  if gh release view "$TAG" > /dev/null 2>&1; then
    echo "Release $TAG が見つかりました (${i} 回目の確認)。添付します"
    gh release upload "$TAG" "${assets[@]}" --clobber
    exit 0
  fi
  if ((i < attempts)); then
    sleep "$interval"
  fi
done

echo "::warning::Release $TAG が現れませんでした (Windows のビルド失敗の可能性)。Linux 側で作成します"
create_args=(--title "$TAG")
notes="release_notes/$TAG.md"
if [ -f "$notes" ]; then
  create_args+=(--notes-file "$notes")
else
  create_args+=(--generate-notes)
fi
# プレリリースタグ (`-` 入り) は prerelease 扱い (release-windows.yml と同じ規則)。
if [[ "$TAG" == *-* ]]; then
  create_args+=(--prerelease)
fi
# 作成の直前に Windows 側が作り終えた場合に備え、失敗したら添付にフォールバックする。
gh release create "$TAG" "${assets[@]}" "${create_args[@]}" ||
  gh release upload "$TAG" "${assets[@]}" --clobber

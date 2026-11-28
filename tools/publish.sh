#!/usr/bin/env bash
# Создаёт репозиторий на GitHub (если его нет), пушит файлы, ждёт сборку и скачивает .deb.
# Нужен GitHub CLI: https://cli.github.com  (один раз: gh auth login)
# Запуск:  bash tools/publish.sh [имя-репозитория]
set -euo pipefail

REPO="${1:-ColorOSIcons}"
cd "$(dirname "$0")/.."

command -v gh >/dev/null || { echo "Установи GitHub CLI (gh) и выполни: gh auth login"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Сначала выполни: gh auth login"; exit 1; }

[ -d .git ] || git init -q
git add -A
git commit -qm "Update tweak" || echo "нечего коммитить"
git branch -M main

if git remote get-url origin >/dev/null 2>&1; then
  git push -u origin main
else
  gh repo create "$REPO" --private --source=. --remote=origin --push
fi

echo "Жду запуск сборки..."
sleep 8
RUN_ID="$(gh run list --limit 1 --json databaseId -q '.[0].databaseId')"
gh run watch "$RUN_ID" --exit-status || {
  echo "Сборка упала. Лог ошибки:"; gh run view "$RUN_ID" --log-failed | tail -60; exit 1; }

mkdir -p packages
gh run download "$RUN_ID" -n ColorOSIcons-deb -D packages
echo "Готово:"; ls -la packages/*.deb

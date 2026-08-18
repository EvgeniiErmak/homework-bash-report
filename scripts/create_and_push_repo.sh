#!/bin/bash
#
# create_and_push_repo.sh — создаёт публичный репозиторий на GitHub через API
# и пушит в него текущую директорию.
#
# Требуется переменная окружения GITHUB_TOKEN (Personal Access Token, classic,
# с правом "repo"). Токен не сохраняется на диске и не попадает в git-историю —
# используется только на время выполнения запроса и push.
#
# Использование:
#   export GITHUB_TOKEN="ghp_xxxxxxxxxxxxxxxxxxxx"
#   ./create_and_push_repo.sh

set -euo pipefail

GITHUB_USER="EvgeniiErmak"
GITHUB_EMAIL="djermak3000@mail.ru"
REPO_NAME="homework-bash-report"

trap 'echo "Ошибка на строке $LINENO. Прерываем выполнение." >&2' ERR

if [[ -z "${GITHUB_TOKEN:-}" ]]; then
    echo "Переменная GITHUB_TOKEN не задана." >&2
    echo "Выполните: export GITHUB_TOKEN=\"ваш_personal_access_token\"" >&2
    exit 1
fi

echo "==> Настраиваем git identity"
git config --global user.name "$GITHUB_USER"
git config --global user.email "$GITHUB_EMAIL"

echo "==> Создаём репозиторий '$REPO_NAME' на GitHub через API"
create_response=$(curl -s -o /tmp/gh_create_resp.json -w "%{http_code}" \
    -X POST \
    -H "Authorization: token ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    https://api.github.com/user/repos \
    -d "{\"name\":\"${REPO_NAME}\",\"private\":false,\"description\":\"Домашнее задание: bash-скрипт почасового отчёта по логам веб-сервера\"}")

if [[ "$create_response" == "201" ]]; then
    echo "Репозиторий успешно создан."
elif [[ "$create_response" == "422" ]]; then
    echo "Репозиторий уже существует — продолжаем (это нормально при повторном запуске)."
else
    echo "Неожиданный ответ GitHub API (HTTP $create_response):" >&2
    cat /tmp/gh_create_resp.json >&2
    exit 1
fi

echo "==> Инициализируем локальный git-репозиторий (если ещё не инициализирован)"
if [[ ! -d .git ]]; then
    git init
    git branch -M main
fi

echo "==> Добавляем файлы и делаем коммит"
git add .
if git diff --cached --quiet; then
    echo "Нет изменений для коммита."
else
    git commit -m "Домашнее задание: скрипт почасового отчёта по логам веб-сервера"
fi

echo "==> Настраиваем remote и пушим"
REMOTE_URL="https://${GITHUB_TOKEN}@github.com/${GITHUB_USER}/${REPO_NAME}.git"

if git remote get-url origin &>/dev/null; then
    git remote set-url origin "$REMOTE_URL"
else
    git remote add origin "$REMOTE_URL"
fi

git push -u origin main

git remote set-url origin "https://github.com/${GITHUB_USER}/${REPO_NAME}.git"

echo "==> Готово. Репозиторий: https://github.com/${GITHUB_USER}/${REPO_NAME}"

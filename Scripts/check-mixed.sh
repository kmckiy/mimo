#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
say -v Milena -r 170 -o "$tmp/question.aiff" 'Как отправить сообщение в телеграм.'
say -v Milena -r 170 -o "$tmp/indirect.aiff" 'Я знаю, как отправить сообщение в телеграм.'
say -v Milena -r 170 -o "$tmp/appnames.aiff" 'Напиши мне в Телеграм, открой Ютуб и спроси у чат джи пи ти.'
say -v Milena -r 170 -o "$tmp/pair.aiff" 'Я обновил дашборд. Когда будет готов новый отчёт.'
say -v Samantha -r 170 -o "$tmp/question-en.aiff" 'Where can I find this video on YouTube.'
for name in question indirect appnames pair question-en; do
    afconvert -f AIFF -d BEI16@48000 -c 1 "$tmp/$name.aiff" "$tmp/$name-native.aiff"
    mv "$tmp/$name-native.aiff" "$tmp/$name.aiff"
done
bash Scripts/check.sh --mixed "$PWD/.build/mimo.app" "$tmp"

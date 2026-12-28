#!/bin/bash
# Developer smoke test only. Requires macOS say (Milena and Samantha) and ffmpeg.
set -euo pipefail
binary="${1:?Usage: smoke.sh BINARY MODEL_DIRECTORY}"
models="${2:?Usage: smoke.sh BINARY MODEL_DIRECTORY}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mimo-whisper-test.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

record() {
    say -v "$2" -r "$3" -o "$tmp/$1.aiff" "$4"
    ffmpeg -loglevel error -nostdin -i "$tmp/$1.aiff" -ar 16000 -ac 1 -f f32le "$tmp/$1.raw"
    test -s "$tmp/$1.raw"
}
check() {
    local result
    result="$("$binary" "$models" "$2" < "$tmp/$1.raw")"
    printf '%s (%s): %s\n' "$1" "$2" "$result"
    [[ "$result" == *"$3"* && "$result" == *"$4"* && "$result" != *"whisper_"* ]]
}
record russian Milena 156 'Сегодня хорошая погода. Завтра утром мы поедем на поезде в Санкт-Петербург.'
record english Samantha 145 'Good morning. Please send me the project report by Friday afternoon.'
record long Milena 120 'Утром я открыл окно и увидел первый снег. На тихой улице было несколько людей, и каждый спешил по своим делам. В магазине у дома я купил хлеб, молоко и свежие яблоки. После завтрака мы отправились на прогулку вдоль реки. На набережной уже стояли рыбаки, а рядом с ними играли дети. Мы прошли по старому мосту и свернули на площадь. Там продавали книги, открытки и горячий чай с лимоном. Вечером мы вернулись в город на синем автобусе. Последняя фраза про зелёный велосипед.'
[[ "$(wc -c < "$tmp/long.raw")" -gt 1920000 ]]
check russian ru 'погода' 'Петербург'
check english en 'morning' 'Friday'
check russian auto 'погода' 'Петербург'
check english auto 'morning' 'Friday'
check long ru 'окно' 'велосипед'
for lang in ru unsupported; do
    if printf '\001' | "$binary" "$models" "$lang" > "$tmp/out" 2> "$tmp/err"; then
        echo 'Expected failure for malformed input' >&2
        exit 1
    fi
    [[ ! -s "$tmp/out" && -s "$tmp/err" ]]
done

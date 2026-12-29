#!/usr/bin/env bash
# Пересилання посилань на дописи каналу Повітряних сил ЗСУ (t.me/kpszsu),
# у яких є ключове слово (за замовчуванням "роздільно"), у канал громади.
# Без Python: curl + perl + jq (усе є на ubuntu-latest у GitHub Actions).
#
# Змінні середовища:
#   TG_BOT_TOKEN     токен бота (секрет репозиторію)
#   MODE             review (за замовчуванням) — чернетка в REVIEW_CHAT_ID; auto — одразу в канал
#   REVIEW_CHAT_ID   чат для перевірки (потрібен лише в MODE=review)
#   SOURCE_CHANNEL   канал-джерело, за замовчуванням kpszsu
#   TARGET_CHANNEL   канал-отримувач, за замовчуванням @rozdilnianskahromada
#   KEYWORD          підрядок без урахування регістру, за замовчуванням "роздільн"
#                    (основа слова: ловить Роздільна, Роздільну, Роздільної, Роздільнянський…)
#   STATE_FILE       файл стану, за замовчуванням state_kpszsu.json
# Для тестів: PAGE_FILE=файл.html (замість завантаження сторінки), DRY_RUN=1 (нічого не надсилати).

set -euo pipefail

SOURCE="${SOURCE_CHANNEL:-kpszsu}"
TARGET="${TARGET_CHANNEL:-@rozdilnianskahromada}"
KEYWORD="${KEYWORD:-роздільн}"
MODE="${MODE:-review}"
STATE_FILE="${STATE_FILE:-state_kpszsu.json}"
DRY_RUN="${DRY_RUN:-0}"
export SOURCE KEYWORD

if [[ -n "${PAGE_FILE:-}" ]]; then
  page="$(cat "$PAGE_FILE")"
else
  page="$(curl -fsS --retry 3 --retry-delay 5 -m 30 \
    -A "Mozilla/5.0 (compatible; community-monitor)" "https://t.me/s/${SOURCE}")"
fi

# Розбираємо сторінку: найбільший ID допису на сторінці та ID дописів із ключовим словом.
parsed="$(printf '%s' "$page" | perl -e '
  use utf8;
  binmode(STDIN, ":encoding(UTF-8)");
  binmode(STDOUT, ":encoding(UTF-8)");
  my $src = $ENV{SOURCE};
  my $kw  = lc(do { my $k = $ENV{KEYWORD}; utf8::decode($k); $k });
  local $/;
  my $page = <STDIN>;
  my @chunks = split /data-post="/, $page;
  shift @chunks;
  my ($max, %hits) = (0);
  for my $c (@chunks) {
    next unless $c =~ m{^\Q$src\E/(\d+)}i;
    my $id = $1 + 0;
    $max = $id if $id > $max;
    my $text = "";
    if ($c =~ m{tgme_widget_message_text js-message_text[^>]*>(.*?)</div>}s) {
      $text = $1;
      $text =~ s/<br\s*\/?>/ /g;
      $text =~ s/<[^>]+>//g;
    }
    $hits{$id} = 1 if index(lc($text), $kw) >= 0;
  }
  print "MAX $max\n";
  print "HIT $_\n" for sort { $a <=> $b } keys %hits;
')"

newest="$(awk '$1=="MAX"{print $2}' <<<"$parsed")"
if [[ -z "$newest" || "$newest" == "0" ]]; then
  echo "На сторінці каналу ${SOURCE} постів не знайдено."
  exit 0
fi
mapfile -t hits < <(awk '$1=="HIT"{print $2}' <<<"$parsed")

if [[ -f "$STATE_FILE" ]]; then
  last_id="$(jq -r '.last_id // empty' "$STATE_FILE")"
else
  last_id=""
fi

save_state() { jq -n --argjson id "$1" '{last_id: $id}' > "$STATE_FILE"; }

send() {  # $1 chat_id, $2 text
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "[dry-run] -> $1: $2"
    return 0
  fi
  local resp
  resp="$(curl -sS -m 30 -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=$1" --data-urlencode "text=$2" || true)"
  if [[ "$(jq -r '.ok // false' <<<"$resp" 2>/dev/null || echo false)" != "true" ]]; then
    echo "::error::Telegram sendMessage не вдалося: $(jq -r '.description // "немає відповіді"' <<<"$resp" 2>/dev/null || echo "немає відповіді")"
    return 1
  fi
}

deliver() {  # $1 post id
  local link="https://t.me/${SOURCE}/$1"
  if [[ "$MODE" == "auto" ]]; then
    send "$TARGET" "$link"
  else
    [[ -n "${REVIEW_CHAT_ID:-}" ]] || { echo "::error::Для MODE=review потрібен REVIEW_CHAT_ID"; return 1; }
    send "$REVIEW_CHAT_ID" "ЧЕРНЕТКА (перешліть у канал після перевірки):"$'\n\n'"$link"
  fi
}

# Перший запуск: у режимі auto лише ставимо позначку, щоб не пересилати старі дописи;
# у режимі review показуємо останній знайдений допис як приклад.
if [[ -z "$last_id" ]]; then
  if [[ "$MODE" == "auto" ]]; then
    save_state "$newest"
    echo "Базову позначку встановлено (${newest}), пересилань немає."
    exit 0
  fi
  if (( ${#hits[@]} > 0 )); then
    candidates=("${hits[-1]}")
  else
    candidates=()
  fi
  last_id=0
else
  candidates=()
  for id in "${hits[@]}"; do
    (( id > last_id )) && candidates+=("$id")
  done
fi

for id in "${candidates[@]}"; do
  deliver "$id"
  last_id="$id"
  save_state "$last_id"
  echo "Надіслано допис ${id}"
done

(( newest > last_id )) && last_id="$newest"
save_state "$last_id"
(( ${#candidates[@]} == 0 )) && echo "Нових дописів зі словом «${KEYWORD}» немає."
exit 0

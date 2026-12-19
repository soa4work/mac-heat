#!/bin/bash
# Проверка логики check.sh на подменённых cputemp, curl, date и sleep (ничего не шлёт в сеть).
# Запуск: bash service/test-check.sh   → "all ok" или первая упавшая проверка.
SRC="$(cd "$(dirname "$0")" && pwd)/check.sh"
T0=$(mktemp -d); trap 'rm -rf "$T0"' EXIT; T="$T0/Application Support"   # пробел в пути, как у настоящей службы
mkdir -p "$T/bin" "$T/svc"; cp "$SRC" "$T/svc/check.sh"
# cputemp: берёт первую строку из temps (FAIL = сбой)
cat > "$T/svc/cputemp" <<'X'
#!/bin/bash
f="$(dirname "$0")/../temps"; v=$(head -1 "$f"); sed -i '' 1d "$f"
[[ $v == FAIL ]] && exit 1; [[ $v == GARBAGE ]] && { echo "abc"; exit 0; }
[[ $v == HANG ]] && exec /bin/sleep 5                              # зависание (настоящий cputemp — один процесс)
[[ $v == NOISE ]] && { echo "dyld: Library not loaded" >&2; exit 1; }   # падение с текстом в stderr
echo "$v"
X
# curl: записывает время, URL и тело
cat > "$T/bin/curl" <<'X'
#!/bin/bash
url=${@: -1}; body=""; while (($#)); do [[ $1 == -d ]] && body=$2; shift; done
echo "$(cat "$TT/clock") $url $body" >> "$TT/sent"
[[ -f $TT/curl_term ]] && kill -TERM $PPID      # SIGTERM службе прямо во время отправки
[[ -f $TT/curl_fail ]] && { echo "curl: (28) Operation timed out" >&2; exit 28; }
exit 0
X
# date +%s → поддельные часы; остальное — настоящий date
cat > "$T/bin/date" <<'X'
#!/bin/bash
[[ $1 == +%s ]] && { cat "$TT/clock"; exit; }; exec /bin/date "$@"
X
# sleep: двигает часы, пишет интервал; когда кончились итерации — останавливает цикл
cat > "$T/bin/sleep" <<'X'
#!/bin/bash
d=$1; [[ -f $TT/jump ]] && { d=$(cat "$TT/jump"); rm "$TT/jump"; }   # «сон» Mac между итерациями
echo $(( $(cat "$TT/clock") + d )) > "$TT/clock"; echo "$1" >> "$TT/sleeps"
n=$(( $(cat "$TT/left") - 1 )); echo $n > "$TT/left"; (( n > 0 )) || kill -TERM $PPID
X
chmod +x "$T/bin/"* "$T/svc/cputemp"; cp "$T/bin/sleep" "$T/sleep.orig"
export TT=$T
FAKE_TOPIC=mac-heat-test0000000000

fails=0
# run <temps через пробел> [config-строки...] — свежий прогон с нуля
run() {
  local temps=$1; shift
  rm -f "$T/sent" "$T/sleeps" "$T/svc/state" "$T/svc/config" "$T/curl_fail" "$T/curl_term" "$T/jump"; : > "$T/sent"
  echo 1000000100 > "$T/clock"   # поддельное «сейчас» (эпоха)
  tr ' ' '\n' <<< "$temps" > "$T/temps"
  wc -l < "$T/temps" | tr -d ' ' > "$T/left"
  [[ -n $NOTOPIC ]] || printf 'TOPIC=%s\nHOLD=0\n' "$FAKE_TOPIC" > "$T/svc/config"   # выдуманный канал; HOLD=0 — старые проверки без задержки
  for l in "$@"; do echo "$l" >> "$T/svc/config"; done
  [[ -n $PRE ]] && eval "$PRE"   # подготовка состояния перед прогоном
  { PATH="$T/bin:$PATH" bash "$T/svc/check.sh" 2>"$T/log"; } 2>/dev/null   # цикл останавливает поддельный sleep
}
sent() { wc -l < "$T/sent" | tr -d ' '; }
expect() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: ждали '$3', получили '$2'"; fails=$((fails+1)); fi; }
rep() { local n=$2 s=""; for ((i=0;i<n;i++)); do s+="$1 "; done; echo "${s% }"; }

run "70 79 79" ; expect "79 < порога 80 — тишина" "$(sent)" 0
run "70 80" ; expect "80 = порог — уведомление" "$(sent)" 1
grep -q "ntfy.sh/$FAKE_TOPIC Процессор: 80 °C (порог 80 °C)" "$T/sent"; expect "канал и текст по умолчанию" $? 0
# горячо 31 мин подряд (интервал 60): в начале и через 30 мин — 2 шт.
run "$(rep 90 32)" ; expect "повтор каждые 30 мин (2 за 31 мин)" "$(sent)" 2
expect "второе ровно через 1800 с" "$(cut -d' ' -f1 "$T/sent" | tr '\n' ' ')" "1000000100 1000001900 "
# остыл ниже 75 и снова нагрелся через 2 мин — ждём 5 мин от прошлого уведомления
run "90 70 90 90 90 90 90"; expect "после остывания не чаще 5 мин" "$(cut -d' ' -f1 "$T/sent" | tr '\n' ' ')" "1000000100 1000000400 "
# остыл только до 76 (не ниже 75) — повторно не шлёт до 30 мин
run "90 76 90 90 90 90 90 90"; expect "76 — не остыл, без повтора" "$(sent)" 1
# REPEAT=0: час горячо — одно уведомление
run "$(rep 95 61)" "REPEAT=0"; expect "REPEAT=0 — не напоминать" "$(sent)" 1
# ENABLED=0 — проверки идут, уведомлений нет
run "95 95 95" "ENABLED=0"; expect "ENABLED=0 — тишина" "$(sent)" 0
expect "state пишется и при ENABLED=0" "$(cat "$T/svc/state")" "0 1 0 0 0 0"
# сбой датчиков 10 мин при интервале 60: одно уведомление на 600-й секунде, дальше молчит
run "$(rep FAIL 30)"; expect "сбой 30 мин — одно уведомление" "$(sent)" 1
expect "«нет данных» через 600 с" "$(cut -d' ' -f1 "$T/sent")" 1000000700
grep -q "нет данных\|Не удаётся прочитать датчики уже 10 мин" "$T/sent"; expect "текст про 10 мин" $? 0
expect "в журнале одна строка о сбое" "$(grep -c 'cputemp failed' "$T/log")" 1
# мусор от cputemp тоже сбой; 9 мин сбоя, потом данные, снова 9 мин — уведомлений нет
run "$(rep GARBAGE 10) 50 $(rep FAIL 10)"; expect "сбой 9 мин + 9 мин с перерывом — тишина" "$(sent)" 0
# интервал 2 с: «нет данных» после 300 неудач (600 с), sleep 2
run "$(rep FAIL 305)" "INTERVAL=2"; expect "интервал 2 с: сбой ровно через 600 с" "$(cut -d' ' -f1 "$T/sent")" 1000000700
expect "интервал 2 с: sleep 2" "$(sort -u "$T/sleeps")" 2
# мусор в config — значения по умолчанию
run "79 80" "THRESHOLD=abc" "REARM=99" "INTERVAL=1" "REPEAT=-5" "TOPIC=bad topic;rm -rf" "ENABLED=yes" "JUNK" "=" ""
expect "мусор: интервал 60" "$(sort -u "$T/sleeps")" 60
expect "мусор: порог 80, мусорный TOPIC не затёр канал" "$(cut -d' ' -f2 "$T/sent")" "https://ntfy.sh/$FAKE_TOPIC"
# канала нет (пусто или мусор): ничего не шлёт ни о нагреве, ни о сбое, в журнале одна строка
NOTOPIC=1 run "$(rep 95 40)"; expect "без канала — тишина" "$(sent) $(grep -c 'канал ntfy не задан' "$T/log")" "0 1"
NOTOPIC=1 run "$(rep FAIL 20)" "TOPIC=bad topic;rm -rf"; expect "мусорный канал — тишина" "$(sent) $(grep -c 'канал ntfy не задан' "$T/log")" "0 1"
run "95" "INTERVAL=3601" ; expect "INTERVAL=3601 → 60" "$(cat "$T/sleeps")" 60
run "95" "INTERVAL=3600" ; expect "INTERVAL=3600 принят" "$(cat "$T/sleeps")" 3600
# REARM не меньше порога → по умолчанию (75); порог 70 → остывание 65
run "90 76 90 90 90 90 90 90" "THRESHOLD=80" "REARM=80"; expect "REARM=порог → 75 (76 не остыл)" "$(sent)" 1
run "72 66 72 72 72 72 72 72" "THRESHOLD=70" "REARM=72"; expect "порог 70, REARM мусор → 65 (66 не остыл)" "$(sent)" 1
# свои значения и CRLF
run "84 85" $'THRESHOLD=85\r' "TOPIC=my-topic_1" "INTERVAL=5"; expect "свой порог/канал/интервал" "$(cut -d' ' -f2 "$T/sent") $(sort -u "$T/sleeps")" "https://ntfy.sh/my-topic_1 5"
# config перечитывается на каждой итерации
rm -f "$T/sent" "$T/sleeps" "$T/svc/state"; : > "$T/sent"; echo 1000000100 > "$T/clock"; printf '90\n90\n90\n' > "$T/temps"; echo 3 > "$T/left"
printf 'ENABLED=0\nTOPIC=%s\n' "$FAKE_TOPIC" > "$T/svc/config"
cat > "$T/bin/sleep" <<'X'
#!/bin/bash
echo $(( $(cat "$TT/clock") + $1 )) > "$TT/clock"; echo "$1" >> "$TT/sleeps"; printf 'ENABLED=1\nTOPIC=mac-heat-test0000000000\n' > "$TT/svc/config"
n=$(( $(cat "$TT/left") - 1 )); echo $n > "$TT/left"; (( n > 0 )) || kill -TERM $PPID
X
{ PATH="$T/bin:$PATH" bash "$T/svc/check.sh" 2>/dev/null; } 2>/dev/null
expect "config перечитан между итерациями" "$(sent)" 1
# старый формат state "last armed fails": счётчик 3 не принимается за время начала сбоя
rm -f "$T/sent"; : > "$T/sent"; echo 1000000100 > "$T/clock"; echo 1000000000 0 3 > "$T/svc/state"; : > "$T/svc/config"
printf 'FAIL\n' > "$T/temps"; echo 1 > "$T/left"
{ PATH="$T/bin:$PATH" bash "$T/svc/check.sh" 2>/dev/null; } 2>/dev/null
expect "старый state: нет ложного «нет данных»" "$(sent) $(cat "$T/svc/state")" "0 1000000000 0 1000000100 0 0 0"
cp "$T/sleep.orig" "$T/bin/sleep"

# --- по ревью ---
# curl падает (таймаут после доставки): при интервале 2 с попытки не чаще раза в минуту
PRE='touch "$T/curl_fail"' run "$(rep 95 151)" "INTERVAL=2"
expect "неудачный curl: 150 итераций за 5 мин — 6 попыток, раз в минуту" "$(cut -d' ' -f1 "$T/sent" | tr '\n' ' ')" "1000000100 1000000160 1000000220 1000000280 1000000340 1000000400 "
PRE='touch "$T/curl_fail"' run "$(rep FAIL 330)" "INTERVAL=2"
expect "неудачный «нет данных»: раз в минуту" "$(sent)" 1
# state не записывается: отправка одна, в журнале одна строка об ошибке записи
PRE='chmod 555 "$T/svc"' run "$(rep 95 5)"; chmod 755 "$T/svc"
expect "state только для чтения: одно уведомление" "$(sent)" 1
expect "state только для чтения: одна строка в журнале" "$(grep -c 'не удалось записать' "$T/log")" 1
# last в будущем (часы ушли назад): забывается, уведомление уходит
PRE='echo "$((1000000100 + 97200)) 0 0 0 90 0" > "$T/svc/state"' run "70 90"
expect "last в будущем не глушит уведомления" "$(sent)" 1
# сон: одна неудача, 8 ч сна, 10 мин неудач — «нет данных» только через 10 мин после пробуждения
PRE='echo 28800 > "$T/jump"' run "$(rep FAIL 11)"; expect "сон не считается сбоем (9 мин после пробуждения)" "$(sent)" 0
PRE='echo 28800 > "$T/jump"' run "$(rep FAIL 12)"; expect "сбой 10 мин после пробуждения — уведомление" "$(cut -d' ' -f1 "$T/sent")" $((1000000160 + 28800 - 60 + 600))
# часы ушли на 2 ч назад во время работы: напоминание не молчит до «догоняния» времени
PRE='echo -7200 > "$T/jump"' run "$(rep 90 10)"
expect "часы назад на 2 ч: повтор сразу, а не через 2 ч" "$(sent)" 2
PRE='echo -7200 > "$T/jump"' run "$(rep FAIL 12)"
expect "часы назад во время сбоя: «нет данных» через 10 мин" "$(sent)" 1
# зависший cputemp прерывается по таймауту и считается сбоем
SECONDS=0; CPUTEMP_TIMEOUT=1 run "HANG"; took=$SECONDS
expect "зависший cputemp: таймаут" "$(( took < 4 )) $(grep -c 'cputemp failed' "$T/log")" "1 1"
# stderr cputemp не попадает в журнал: 5 неудач — одна строка
run "$(rep NOISE 5)"; expect "журнал не засоряется" "$(wc -l < "$T/log" | tr -d ' ')" 1
# SIGTERM во время отправки: state дописывается, после перезапуска дубля нет
PRE='touch "$T/curl_term"' run "95 95"
expect "SIGTERM в curl: цикл остановился после записи state" "$(sent) $(cut -d' ' -f1-2 "$T/svc/state")" "1 1000000100 0"
rm -f "$T/curl_term"; printf '95\n95\n' > "$T/temps"; echo 2 > "$T/left"
{ PATH="$T/bin:$PATH" bash "$T/svc/check.sh" 2>/dev/null; } 2>/dev/null
expect "после перезапуска дубля нет" "$(sent)" 1

# --- короткий скачок (HOLD) ---
run "70 95 70 95 70" "HOLD=120"; expect "одиночные скачки — тишина" "$(sent)" 0
run "70 95 95 95" "HOLD=120"; expect "держится 2 мин — уведомление" "$(cut -d' ' -f1 "$T/sent")" 1000000280
PRE='echo "TOPIC=$FAKE_TOPIC" > "$T/svc/config"' run "95 95 95"; expect "HOLD по умолчанию 120 с" "$(cut -d' ' -f1 "$T/sent")" 1000000220
PRE='printf "TOPIC=%s\nHOLD=abc\nHOLD=3601\n" $FAKE_TOPIC > "$T/svc/config"' run "95 95 95"; expect "мусорный HOLD → 120" "$(cut -d' ' -f1 "$T/sent")" 1000000220
run "95 FAIL 95 95" "HOLD=120"; expect "сбой датчика сбрасывает отсчёт" "$(sent)" 0
PRE='echo 28800 > "$T/jump"' run "95 95 95" "HOLD=120"; expect "сон сбрасывает отсчёт" "$(sent)" 0
run "95 95" "HOLD=60" "INTERVAL=600"; expect "INTERVAL > HOLD: два горячих замера подряд" "$(sent)" 1
PRE='echo -7200 > "$T/jump"' run "95 95 95 95" "HOLD=120"; expect "часы назад не глушат HOLD" "$(sent)" 1

[[ $fails == 0 ]] && echo "all ok" || { echo "$fails FAILED"; exit 1; }

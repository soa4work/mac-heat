#!/bin/bash
# Служба «Heat Pulse»: постоянный цикл под LaunchAgent (KeepAlive + RunAtLoad).
# Каждая итерация: перечитать config → проверить процессор → sleep INTERVAL.
# Уведомление в ntfy, когда процессор ≥ THRESHOLD. Повторно — если остыл ниже REARM и снова нагрелся
# (но не раньше MIN_GAP после прошлого), или если всё ещё горячо и прошло REPEAT (0 = не напоминать).
# Короткий скачок не считается: уведомление, только если ≥ THRESHOLD держится HOLD секунд подряд (0 = сразу).
# Датчики не читаются 10 мин подряд → одно уведомление «нет данных».
MIN_GAP=300          # после остывания — не чаще раза в 5 мин (в окне не настраивается)
FAIL_SECS=600        # сбой датчиков: столько секунд подряд без данных → одно уведомление
RETRY_GAP=60         # после неудачной отправки (таймаут, 5xx) — повтор не чаще раза в минуту при любом INTERVAL
CPUTEMP_TIMEOUT=${CPUTEMP_TIMEOUT:-10}   # зависший cputemp не должен останавливать цикл
DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="$DIR/config"   # строки КЛЮЧ=значение, пишет приложение «Heat Pulse»
STATE="$DIR/state"   # "<last_alert> <armed 0|1> <fail_since|0> <fail_sent 0|1> <last_alert_temp> <last_try>"

log() { echo "$(date '+%F %T') $*" >&2; }

# Значения по умолчанию; всё, что в config не проходит проверку, остаётся по умолчанию.
load_config() {
  ENABLED=1 THRESHOLD=80 REARM=75 REPEAT=1800 INTERVAL=60 HOLD=120 TOPIC=
  local k v
  [[ -r $CONF ]] && while IFS='=' read -r k v || [[ -n $k ]]; do
    v=${v%$'\r'}
    case $k in
      ENABLED)   [[ $v == [01] ]] && ENABLED=$v ;;
      THRESHOLD) [[ $v =~ ^[0-9]{1,3}$ ]] && (( 10#$v >= 30 && 10#$v <= 110 )) && THRESHOLD=$((10#$v)) ;;
      REARM)     [[ $v =~ ^[0-9]{1,3}$ ]] && REARM=$((10#$v)) || REARM=x ;;
      REPEAT)    [[ $v =~ ^[0-9]{1,5}$ ]] && (( 10#$v == 0 || (10#$v >= 60 && 10#$v <= 86400) )) && REPEAT=$((10#$v)) ;;
      INTERVAL)  [[ $v =~ ^[0-9]{1,4}$ ]] && (( 10#$v >= 2 && 10#$v <= 3600 )) && INTERVAL=$((10#$v)) ;;
      HOLD)      [[ $v =~ ^[0-9]{1,4}$ ]] && (( 10#$v <= 3600 )) && HOLD=$((10#$v)) ;;
      TOPIC)     [[ $v =~ ^[A-Za-z0-9_-]{1,64}$ ]] && TOPIC=$v ;;
    esac
  done < "$CONF"
  # канала по умолчанию нет: без него не шлём ничего и пишем в журнал один раз (снова — если канал снова пропадёт)
  if [[ -z $TOPIC ]]; then (( no_topic++ )) || log "канал ntfy не задан (TOPIC в $CONF) — уведомления не отправляются"; else no_topic=0; fi
  # остывание всегда ниже порога (проверяется после чтения всего файла: порядок строк не важен)
  [[ $REARM =~ ^[0-9]+$ ]] && (( REARM >= 20 && REARM < THRESHOLD )) || REARM=$(( THRESHOLD > 80 ? 75 : THRESHOLD - 5 ))
}

send() { [[ -n $TOPIC ]] || return 1; curl -fsS -m 15 -H "Title: $1" -H "Tags: $2" -d "$3" "https://ntfy.sh/$TOPIC" >/dev/null; }

# Состояние живёт в переменных цикла; файл читается один раз при старте и пишется как снимок,
# поэтому сбой записи state не приводит к повторным отправкам.
load_state() {
  local now; now=$(date +%s)
  read -r last armed fail_since fail_sent last_t last_try 2>/dev/null < "$STATE"
  [[ $last =~ ^[0-9]+$ ]] && (( last <= now )) || last=0            # last в будущем (часы ушли назад) → забыть
  [[ $armed == [01] ]] || armed=1
  # старый формат: третье поле было счётчиком неудач, а не временем
  [[ $fail_since =~ ^[0-9]+$ ]] && (( fail_since > 1000000000 && fail_since <= now )) || fail_since=0
  [[ $fail_sent == [01] ]] || fail_sent=0
  [[ $last_t =~ ^[0-9]+$ ]] || last_t=0
  [[ $last_try =~ ^[0-9]+$ ]] && (( last_try <= now )) || last_try=0
  # время прошлой итерации — по времени записи state (нужно, чтобы заметить сон)
  prev=$(stat -f %m "$STATE" 2>/dev/null); [[ $prev =~ ^[0-9]+$ ]] && (( prev <= now )) || prev=0
  state_err=0
}

save_state() {
  if { echo "$last $armed $fail_since $fail_sent $last_t $last_try" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; } 2>/dev/null; then
    state_err=0
  else
    (( state_err++ )) || log "не удалось записать $STATE"   # в журнал — один раз, а не каждую итерацию
  fi
}

# Попытка отправки не чаще RETRY_GAP: если ntfy принял сообщение, но ответ не дошёл, дублей не будет.
can_try() { (( now - last_try >= RETRY_GAP )); }

check() {
  local t
  now=$(date +%s)
  # Часы ушли назад во время работы: метки «из будущего» забываем, иначе уведомления молчат, пока время не догонит.
  (( last > now )) && last=0
  (( last_try > now )) && last_try=0
  (( fail_since > now )) && fail_since=$now
  (( prev > now )) && prev=0
  (( hot_since > now )) && hot_since=$now
  # Сон или долгая пауза между итерациями: время сна не считается временем сбоя.
  (( fail_since && prev && now - prev > INTERVAL + 60 )) && fail_since=$now
  (( prev && now - prev > INTERVAL + 60 )) && hot_since=0   # и не временем «горячо подряд»
  prev=$now

  t=$(perl -e 'alarm shift; exec { $ARGV[0] } @ARGV' "$CPUTEMP_TIMEOUT" "$DIR/cputemp" 2>/dev/null)
  if [[ $? -ne 0 || ! $t =~ ^[0-9]{1,3}$ ]]; then
    hot_since=0   # без данных нагрев не подтверждён
    (( fail_since == 0 )) && { fail_since=$now; fail_sent=0; log "cputemp failed: '$t'"; }
    if (( ENABLED && !fail_sent && now - fail_since >= FAIL_SECS )) && can_try; then
      last_try=$now
      send "Mac: нет данных о температуре" warning \
        "Не удаётся прочитать датчики уже $(( (now - fail_since) / 60 )) мин подряд. Уведомления о нагреве не работают." \
        && { fail_sent=1; log "sent: no data"; }
    fi
  else
    t=$((10#$t)); (( fail_since )) && log "cputemp ok again: $t"
    fail_since=0 fail_sent=0
    # начало горячего отрезка; ниже порога — отсчёт заново (в памяти: после перезапуска службы ждём HOLD снова)
    if (( t >= THRESHOLD )); then (( hot_since )) || hot_since=$now; else hot_since=0; fi
    if (( t < REARM )); then armed=1
    elif (( ENABLED && t >= THRESHOLD && now - hot_since >= HOLD )) && { (( armed && now - last >= MIN_GAP )) || (( REPEAT && now - last >= REPEAT )); } && can_try; then
      last_try=$now
      send "Mac нагрелся" fire "Процессор: ${t} °C (порог ${THRESHOLD} °C)" && { last=$now; armed=0; last_t=$t; log "sent: $t °C"; }
    fi
  fi
  save_state
}

# SIGTERM (kickstart -k, выход из системы): итерация с отправкой доводится до записи state, sleep прерывается сразу.
stop=0 hot_since=0
trap 'stop=1' TERM
load_state
while :; do
  load_config
  check
  (( stop )) && exit 0
  sleep "$INTERVAL" & wait $!
  (( stop )) && { kill $! 2>/dev/null; exit 0; }
done

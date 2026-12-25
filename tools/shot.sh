#!/bin/bash
# Снимок экрана демо-режима в светлой и тёмной теме: tools/shot.sh <имя> <аргументы запуска…>
# UDID симулятора — в файле .udid (пишет шаг «Симулятор»). Ошибки не роняют шаг: итог проверяет tools/check.sh.
UDID=$(cat .udid)
BUNDLE_ID=${BUNDLE_ID:-dev.disify.batch}
name=$1; shift
mkdir -p shots
# симулятор признан мёртвым (tools/warm.sh или два пустых снимка подряд) — не ждём зря
[ -f .simdead ] && { echo "skip $name — симулятор не отвечает"; echo "$name" >> shots/SKIPPED.txt; exit 0; }
to() { perl -e 'alarm shift; exec @ARGV' "$@"; }   # на macOS нет timeout
for theme in light dark; do
  to 10 xcrun simctl ui "$UDID" appearance "$theme" >/dev/null 2>&1 || true
  t0=$(date +%s)
  to 20 xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" "$@" -theme "$theme" >/dev/null 2>&1 || echo "  запуск $name-$theme не ответил за 20 с"
  sleep 4
  alive() { to 10 xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep -q "UIKitApplication:$BUNDLE_ID"; }
  if alive || { sleep 3; alive; }; then
    to 15 xcrun simctl io "$UDID" screenshot "shots/$name-$theme.png" >/dev/null 2>&1
    # симулятор не успел отдать картинку (0 байт): приложение живо, снимаем ещё раз
    [ -s "shots/$name-$theme.png" ] || { sleep 5; to 30 xcrun simctl io "$UDID" screenshot "shots/$name-$theme.png" >/dev/null 2>&1; }
    echo "ok   $name-$theme ($(( $(date +%s) - t0 )) с)"
    echo 0 > .simfail
  else
    to 15 xcrun simctl io "$UDID" screenshot "shots/$name-$theme-CRASH.png" >/dev/null 2>&1 || true
    echo "FAIL $name-$theme — приложение упало"
    echo "$name-$theme" >> shots/FAILED.txt
    # пустой снимок = завис сам симулятор, а не приложение
    if [ ! -s "shots/$name-$theme-CRASH.png" ]; then
      n=$(( $(cat .simfail 2>/dev/null || echo 0) + 1 )); echo $n > .simfail
      [ $n -ge 2 ] && touch .simdead
    else echo 0 > .simfail; fi
  fi
done
exit 0

#!/bin/bash
# Прогрев симулятора. Если он завис (simctl launch и screenshot не отвечают, как в прогонах
# 46038061876 и 46210008593), один раз перезапускаем его с нуля. Не ожил — пишем .simdead,
# и tools/shot.sh пропускает снимки за секунду, а не ждёт по 77 с на каждый.
UDID=$(cat .udid)
BUNDLE_ID=${BUNDLE_ID:-dev.disify.batch}
APP=build/dd/Build/Products/Debug-iphonesimulator/${SCHEME:-Sguardo}.app
to() { perl -e 'alarm shift; exec @ARGV' "$@"; }
mkdir -p shots

works() {
  for i in 1 2; do
    to 90 xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" -fixture -login >/dev/null 2>&1 || echo "  запуск не ответил за 90 с"
    sleep 8
  done
  rm -f .warm.png
  to 20 xcrun simctl io "$UDID" screenshot .warm.png >/dev/null 2>&1
  [ -s .warm.png ]
}

if works; then
  echo "симулятор отвечает"
else
  echo "симулятор завис: перезапускаю с нуля"
  to 60 xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
  to 60 xcrun simctl erase "$UDID" >/dev/null 2>&1 || true
  to 60 xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
  to 300 xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
  to 20 xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true
  to 120 xcrun simctl install "$UDID" "$APP" || true
  if works; then
    echo "после перезапуска симулятор отвечает"
  else
    echo "СИМУЛЯТОР НЕ ОТВЕЧАЕТ: снимки будут пропущены"
    touch .simdead
  fi
fi
to 20 xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
exit 0

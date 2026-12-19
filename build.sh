#!/bin/zsh
# Собирает «Heat Pulse».app; с аргументом dmg — ещё и build/Heat Pulse.dmg; с аргументом install — ставит приложение в ~/Applications и службу
# в ~/Library/Application Support/mac-temp-alert, обе под launchd (не дочерние процессы этой shell).
set -e
cd "${0:A:h}"
app="build/Heat Pulse.app"
rm -rf build && mkdir -p "$app/Contents/MacOS"
clang -O2 -target arm64-apple-macos14 -c service/smc.c -o build/smc.o
swiftc -O -parse-as-library -target arm64-apple-macos14 Heat.swift Launch.swift Update.swift Intro.swift Fire.swift FireShader.swift build/smc.o -o "$app/Contents/MacOS/Heat"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources" && cp icon/AppIcon.icns "$app/Contents/Resources/"   # из icon/Icon.swift --icns
cp service/check.sh sound/intro.wav "$app/Contents/Resources/"   # источники intro.wav — sound/SOURCES.md
swiftc -O -target arm64-apple-macos14 service/cputemp.swift build/smc.o -o "$app/Contents/MacOS/cputemp"
codesign --force --sign - "$app"
bash service/test-check.sh
"$app/Contents/MacOS/Heat" --selftest
[[ $1 == dmg ]] && { zsh dmg/make.sh "$app"; exit 0; }   # образ для друзей: перетащить в «Программы»
[[ $1 == install ]] || exit 0

# --- приложение ---
label=local.sabyrzhan.heat
pat='(Heat Pulse|Нагрев Mac).app/Contents/MacOS/Heat'   # и копия под старым именем
launchctl bootout gui/$UID/$label 2>/dev/null || true
pkill -f $pat || true
for i in {1..50}; do pgrep -f $pat >/dev/null || break; sleep 0.1; done
pkill -9 -f $pat 2>/dev/null && sleep 0.3 || true
rm -rf ~/Applications/Heat\ Pulse.app ~/Applications/Нагрев\ Mac.app   # старое имя: агент перепишет --install-agent
mkdir -p ~/Applications && cp -R "$app" ~/Applications/
rm -rf build   # копия с тем же bundle id сбивала бы LaunchServices
touch ~/Applications/Heat\ Pulse.app   # обновить иконку в Finder (кэш LaunchServices)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Heat\ Pulse.app
~/Applications/Heat\ Pulse.app/Contents/MacOS/Heat --install-agent
launchctl kickstart gui/$UID/$label
echo "установлено, запущено через launchd: ~/Applications/Heat Pulse.app"

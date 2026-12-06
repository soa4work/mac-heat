#!/bin/zsh
# Собирает «Нагрев Mac».app; с аргументом install — ставит приложение в ~/Applications и службу
# в ~/Library/Application Support/mac-temp-alert, обе под launchd (не дочерние процессы этой shell).
set -e
cd "${0:A:h}"
app="build/Нагрев Mac.app"
rm -rf build && mkdir -p "$app/Contents/MacOS"
clang -O2 -target arm64-apple-macos14 -c service/smc.c -o build/smc.o
swiftc -O -parse-as-library -target arm64-apple-macos14 Heat.swift Launch.swift build/smc.o -o "$app/Contents/MacOS/Heat"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources" && cp icon/AppIcon.icns "$app/Contents/Resources/"   # из icon/Icon.swift --icns
cp service/check.sh "$app/Contents/Resources/"
swiftc -O -target arm64-apple-macos14 service/cputemp.swift build/smc.o -o "$app/Contents/MacOS/cputemp"
codesign --force --sign - "$app"
bash service/test-check.sh
"$app/Contents/MacOS/Heat" --selftest
[[ $1 == install ]] || exit 0

# --- приложение ---
label=local.sabyrzhan.heat
pat='Нагрев Mac.app/Contents/MacOS/Heat'
launchctl bootout gui/$UID/$label 2>/dev/null || true
pkill -f $pat || true
for i in {1..50}; do pgrep -f $pat >/dev/null || break; sleep 0.1; done
pkill -9 -f $pat 2>/dev/null && sleep 0.3 || true
rm -rf ~/Applications/Нагрев\ Mac.app
mkdir -p ~/Applications && cp -R "$app" ~/Applications/
rm -rf build   # копия с тем же bundle id сбивала бы LaunchServices
touch ~/Applications/Нагрев\ Mac.app   # обновить иконку в Finder (кэш LaunchServices)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Нагрев\ Mac.app
~/Applications/Нагрев\ Mac.app/Contents/MacOS/Heat --install-agent
launchctl kickstart gui/$UID/$label
echo "установлено, запущено через launchd: ~/Applications/Нагрев Mac.app"

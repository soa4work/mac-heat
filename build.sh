#!/bin/zsh
# Собирает «Нагрев Mac».app; с аргументом install — ставит приложение в ~/Applications и службу
# в ~/Library/Application Support/mac-temp-alert, обе под launchd (не дочерние процессы этой shell).
set -e
cd "${0:A:h}"
app="build/Нагрев Mac.app"
rm -rf build && mkdir -p "$app/Contents/MacOS"
swiftc -O -parse-as-library -target arm64-apple-macos14 Heat.swift Launch.swift -o "$app/Contents/MacOS/Heat"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources" && cp icon/AppIcon.icns "$app/Contents/Resources/"   # из icon/Icon.swift --icns
codesign --force --sign - "$app"
swiftc -O -target arm64-apple-macos14 service/cputemp.swift -o build/cputemp
bash service/test-check.sh
"$app/Contents/MacOS/Heat" --selftest
[[ $1 == install ]] || exit 0

# --- служба ---
svc=~/Library/Application\ Support/mac-temp-alert
slabel=local.sabyrzhan.temp-alert
mkdir -p "$svc"
cp service/check.sh "$svc/check.sh.tmp" && mv "$svc/check.sh.tmp" "$svc/check.sh"
cp build/cputemp "$svc/cputemp.tmp" && mv "$svc/cputemp.tmp" "$svc/cputemp"
cp service/cputemp.swift "$svc/"
# config создаётся один раз (дальше его пишет приложение); канал — случайный, свой у каждой установки
[[ -f "$svc/config" ]] || printf 'ENABLED=1\nTHRESHOLD=80\nREARM=75\nREPEAT=1800\nINTERVAL=60\nTOPIC=mac-heat-%s\nMENUBAR_SENSOR=cpu\n' "$(openssl rand -hex 8)" > "$svc/config"
cat > ~/Library/LaunchAgents/$slabel.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$slabel</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$svc/check.sh</string>
	</array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardErrorPath</key><string>$HOME/Library/Logs/temp-alert.log</string>
</dict>
</plist>
PLIST
launchctl bootout gui/$UID/$slabel 2>/dev/null || true
launchctl bootstrap gui/$UID ~/Library/LaunchAgents/$slabel.plist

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
echo "установлено, запущено через launchd: ~/Applications/Нагрев Mac.app и служба $slabel"

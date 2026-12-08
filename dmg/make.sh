#!/bin/zsh
# Собирает build/Heat Pulse.dmg: окно со значком приложения, стрелкой и папкой «Программы» — перетащить и готово.
# Вызывается из build.sh dmg. Раскладку окна задаёт Finder через AppleScript (может спросить доступ к Finder;
# если Finder не ответит за 2 мин — образ всё равно собирается, только без фона и раскладки).
set -e
cd "${0:A:h}/.."
app="$1"
vol="Heat Pulse"
stage=build/dmg rw=build/rw.dmg out="build/Heat Pulse.dmg"
rm -rf $stage $rw "$out" && mkdir -p $stage/.background
cp -R "$app" $stage/
ln -s /Applications "$stage/Программы"
swift dmg/Background.swift $stage/.background/bg.png 1
swift dmg/Background.swift $stage/.background/bg@2x.png 2
tiffutil -cathidpicheck $stage/.background/bg.png $stage/.background/bg@2x.png -out $stage/.background/bg.tiff >/dev/null
rm $stage/.background/bg.png $stage/.background/bg@2x.png

hdiutil detach "/Volumes/$vol" -quiet 2>/dev/null || true
hdiutil create -quiet -volname "$vol" -srcfolder $stage -fs HFS+ -format UDRW -ov $rw
dev=$(hdiutil attach -readwrite -noverify -noautoopen $rw | awk '/Apple_HFS/ {print $1}')
perl -e 'alarm 120; exec @ARGV' osascript <<APPLESCRIPT || echo "предупреждение: Finder не разложил окно — образ рабочий, но без фона и раскладки"
tell application "Finder"
  tell disk "$vol"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:bg.tiff"
    set position of item "Heat Pulse.app" of container window to {170, 180}
    set position of item "Программы" of container window to {470, 180}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
sync
hdiutil detach $dev -quiet
hdiutil convert -quiet $rw -format UDZO -imagekey zlib-level=9 -o "$out"
rm -rf $rw $stage
echo "готово: $out"

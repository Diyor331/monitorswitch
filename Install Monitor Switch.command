#!/bin/bash
# Monitor Switch — установка двойным кликом / double-click installer
# Собирает приложение, ставит его в /Applications, запускает и
# создаёт "MonitorSwitch.dmg" рядом, чтобы можно было поделиться.

cd "$(dirname "$0")" || exit 1
APP_NAME="Monitor Switch"
APP="$APP_NAME.app"
BUILD="build"

say_err() {
  osascript -e "display alert \"Monitor Switch\" message \"$1\" as critical" >/dev/null 2>&1
  echo "✗ $1"
}

echo "=== Monitor Switch ==="

# 1. Инструменты разработчика
if ! xcrun --find swiftc >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1
  say_err "Нужны Command Line Tools от Apple. Сейчас откроется окно установки — нажмите «Установить», дождитесь окончания и снова запустите этот файл. / Apple Command Line Tools are required: install them and run this file again."
  exit 1
fi

rm -rf "$BUILD"
mkdir -p "$BUILD/$APP/Contents/MacOS" "$BUILD/$APP/Contents/Resources"

# 2. Компиляция
echo "→ Компиляция / Compiling…"
if ! xcrun swiftc -O -parse-as-library MonitorSwitch.swift \
     -o "$BUILD/$APP/Contents/MacOS/MonitorSwitch" \
     -framework Carbon -framework IOKit -framework ServiceManagement 2> "$BUILD/errors.txt"; then
  cat "$BUILD/errors.txt"
  say_err "Сборка не удалась. Текст ошибки — в окне Терминала и в build/errors.txt. / Build failed, see build/errors.txt."
  exit 1
fi

# 3. Иконка
echo "→ Иконка / Icon…"
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2))
  sips -z $d $d icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUILD/$APP/Contents/Resources/AppIcon.icns"

# 4. Info.plist
cat > "$BUILD/$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>local.monitorswitch</string>
  <key>CFBundleExecutable</key><string>MonitorSwitch</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Monitor Switch</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$BUILD/$APP" >/dev/null 2>&1

# 5. DMG для того, чтобы поделиться / DMG for sharing
echo "→ DMG…"
DMG_SRC="$BUILD/dmg"
mkdir -p "$DMG_SRC"
cp -R "$BUILD/$APP" "$DMG_SRC/"
ln -s /Applications "$DMG_SRC/Applications"
rm -f MonitorSwitch.dmg
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_SRC" -ov -format UDZO MonitorSwitch.dmg >/dev/null

# 6. Установка / Install
echo "→ Установка в /Applications…"
pkill -x MonitorSwitch 2>/dev/null
sleep 0.5
rm -rf "/Applications/$APP"
cp -R "$BUILD/$APP" /Applications/
xattr -cr "/Applications/$APP" 2>/dev/null
open "/Applications/$APP"

osascript -e 'display notification "Иконка монитора появилась в строке меню / Look for the display icon in the menu bar" with title "Monitor Switch установлен"' >/dev/null 2>&1
echo "✓ Готово! Это окно можно закрыть. / Done, you can close this window."

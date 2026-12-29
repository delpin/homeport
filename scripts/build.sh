#!/bin/zsh
# Собирает build/Servers.app. С флагом --install ставит его в ~/Applications.
set -eu
cd "${0:A:h}/.."
swift build -c release --product Servers
app=build/Servers.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Servers "$app/Contents/MacOS/Servers"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/ru.lproj "$app/Contents/Resources/"
if [[ ! -f build/AppIcon.icns || scripts/icon.swift -nt build/AppIcon.icns ]]; then
  swift scripts/icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/"
# По номеру сборки новая программа узнаёт старую службу и сменяет её, не трогая запущенные команды.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%s)" "$app/Contents/Info.plist"
# Подпись местная. Постоянное требование нужно, чтобы после пересборки macOS помнила выданные разрешения.
codesign --force --sign - --identifier local.servers.app -r='designated => identifier "local.servers.app"' "$app"
echo "Собрано: $PWD/$app"
if [[ "${1:-}" == --install ]]; then
  target="$HOME/Applications/Servers.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$target"
  cp -R "$app" "$target"
  echo "Установлено: $target"
fi

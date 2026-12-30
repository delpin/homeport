#!/bin/zsh
# Собирает build/Homeport.app.
#   --install    поставить в ~/Applications
#   --universal  собрать для Apple Silicon и Intel сразу (нужен Xcode)
#   --zip        упаковать в build/Homeport.zip и в готовый пакет для Homebrew
# Версия берётся из VERSION=1.2.3 или из последнего тега.
set -eu
cd "${0:A:h}/.."
flags=(-c release --product Homeport ${=SWIFT_FLAGS:-})
[[ " $* " == *" --universal "* ]] && flags+=(--arch arm64 --arch x86_64)
swift build $flags
version="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo v0.0.0)}"
app=build/Homeport.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build $flags --show-bin-path)/Homeport" "$app/Contents/MacOS/Homeport"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/ru.lproj "$app/Contents/Resources/"
if [[ ! -f build/AppIcon.icns || scripts/icon.swift -nt build/AppIcon.icns ]]; then
  swift scripts/icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version#v}" "$app/Contents/Info.plist"
# По номеру сборки новая программа узнаёт старую службу и сменяет её, не трогая запущенные команды.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%s)" "$app/Contents/Info.plist"
# Подпись местная. Постоянное требование нужно, чтобы после пересборки macOS помнила выданные разрешения.
id=io.github.delpin.homeport
codesign --force --sign - --identifier $id -r="designated => identifier \"$id\"" "$app"
echo "Собрано: $PWD/$app (${version#v}, $(lipo -archs "$app/Contents/MacOS/Homeport"))"
if [[ " $* " == *" --zip "* ]]; then
  rm -f build/Homeport.zip
  ditto -c -k --keepParent "$app" build/Homeport.zip
  # Готовый пакет избавляет от сборки на чужом Mac: ни Xcode, ни ожидания. Программа универсальная, поэтому он один на всех.
  keg="build/bottle/homeport/${version#v}"
  bottle="build/homeport-${version#v}.all.bottle.tar.gz"
  rm -rf build/bottle "$bottle"
  mkdir -p "$keg/bin"
  ditto "$app" "$keg/Homeport.app"
  cp scripts/homeport "$keg/bin/homeport"
  cp LICENSE README.md "$keg/"
  COPYFILE_DISABLE=1 tar -czf "$bottle" -C build/bottle homeport
  echo "Упаковано: $PWD/build/Homeport.zip, $PWD/$bottle"
fi
if [[ " $* " == *" --install "* ]]; then
  target="$HOME/Applications/Homeport.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$target"
  ditto "$app" "$target"
  echo "Установлено: $target"
fi

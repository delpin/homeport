#!/bin/sh
# Описание выпуска, по которому Homeport узнаёт о новой версии: update-feed.sh v1.2.3 build/Homeport.zip > build/update.json
# Поля названы как в ответе api.github.com. Сам API не годится: у него лимит 60 запросов в час на один адрес.
set -eu
site="https://github.com/delpin/homeport/releases"
sum=$(shasum -a 256 "$2" | cut -d' ' -f1)
cat <<JSON
{
  "tag_name": "$1",
  "html_url": "$site/tag/$1",
  "assets": [
    { "name": "Homeport.zip", "browser_download_url": "$site/download/$1/Homeport.zip", "digest": "sha256:$sum" }
  ]
}
JSON

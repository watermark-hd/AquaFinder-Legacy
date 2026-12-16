#!/bin/sh
# このMacで編集したソースを iBook G4（Tiger）に送って、実機でビルドする。
#
#   Scripts/ibook-build.sh          転送してビルド
#   Scripts/ibook-build.sh run      ビルドして iBook 上で起動
#
# ~/.ssh/config に "Host ibook" が設定されている前提。

set -e
cd "$(dirname "$0")/.."

REMOTE_DIR=developer/AquaFinder-Legacy

ssh ibook "mkdir -p $REMOTE_DIR"
rsync -a --delete --exclude '.git' --exclude 'build' ./ "ibook:$REMOTE_DIR/"
# 2台の時計のズレで make が「もう新しい」と勘違いしないよう、日時を付け直す
ssh ibook "cd $REMOTE_DIR && find Sources Resources Makefile -exec touch {} \\; && make"

if [ "$1" = "run" ]; then
    ssh ibook "killall AquaFinder 2>/dev/null; open $REMOTE_DIR/build/AquaFinder.app"
fi

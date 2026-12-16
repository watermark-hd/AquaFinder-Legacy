# AquaFinder Legacy — Makefile
#
# 同じソースを、古いMac（Tiger/Leopard/Snow Leopard、PPC・Intel）と
# 現行のMac（Apple Silicon・Intel）の両方でビルドする。Xcodeのプロジェクトは
# 使わない（Tiger機の xcodebuild が壊れていても、誰の環境でも make 一発で
# ビルドできるようにするため）。
#
#   make          アプリをビルド（build/AquaFinder.app）
#   make run      ビルドして起動
#   make clean    build/ を削除
#
# 環境に合わせて上書きできる変数:
#   make CC=gcc-4.2 SDK=/Developer/SDKs/MacOSX10.5.sdk ARCHS=ppc

APP_NAME := AquaFinder
BUILD    := build
APP      := $(BUILD)/$(APP_NAME).app

# Darwin のメジャー番号: 8 = 10.4, 9 = 10.5, 10 = 10.6, 11 = 10.7 ...
DARWIN_MAJOR := $(shell uname -r | cut -d. -f1)
LEGACY := $(shell test $(DARWIN_MAJOR) -lt 11 && echo yes)

ifeq ($(LEGACY),yes)
  # 古いMac: Apple gcc 4.0 + 10.4 SDK で PPC と Intel(32bit) の Universal Binary を作る
  CC     := gcc-4.0
  SDK    := /Developer/SDKs/MacOSX10.4u.sdk
  ARCHS  := ppc i386
  MINVER := 10.4
  SIGN   := no
else
  # 現行のMac: clang で Apple Silicon と Intel(64bit) の Universal Binary を作る
  CC     := clang
  SDK    := $(shell xcrun --show-sdk-path 2>/dev/null)
  ARCHS  := arm64 x86_64
  MINVER := 11.0
  SIGN   := yes
endif

# SDK が見つからない環境ではシステムのヘッダをそのまま使う
SDKFLAG := $(if $(wildcard $(SDK)),-isysroot $(SDK),)

CFLAGS  := -Wall -O2 -mmacosx-version-min=$(MINVER) $(SDKFLAG) $(addprefix -arch ,$(ARCHS)) \
           -Wno-deprecated-declarations
LDFLAGS := -framework Cocoa -framework ApplicationServices

SRCS := $(wildcard Sources/*.m)
HDRS := $(wildcard Sources/*.h)
OBJS := $(patsubst Sources/%.m,$(BUILD)/obj/%.o,$(SRCS))

all: app

$(BUILD)/obj/%.o: Sources/%.m $(HDRS)
	@mkdir -p $(BUILD)/obj
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/$(APP_NAME): $(OBJS)
	$(CC) $(CFLAGS) $(OBJS) $(LDFLAGS) -o $@

app: $(BUILD)/$(APP_NAME) Resources/Info.plist Resources/ja.lproj/Localizable.strings
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources/ja.lproj
	cp $(BUILD)/$(APP_NAME) $(APP)/Contents/MacOS/$(APP_NAME)
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	printf 'APPL????' > $(APP)/Contents/PkgInfo
	# 古いOSは UTF-16 の .strings しか確実には読めないので変換して入れる
	iconv -f UTF-8 -t UTF-16 Resources/ja.lproj/Localizable.strings > $(APP)/Contents/Resources/ja.lproj/Localizable.strings
	if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns $(APP)/Contents/Resources/; fi
	if [ "$(SIGN)" = yes ]; then codesign --force --sign - $(APP); fi
	@echo "==> Built $(APP) for: $(ARCHS)"

run: app
	open $(APP)

clean:
	rm -rf $(BUILD)

.PHONY: all app run clean

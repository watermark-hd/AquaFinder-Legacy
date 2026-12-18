# AquaFinder Legacy

An Objective-C version of [AquaFinder](https://github.com/watermark-hd/AquaFinder), a file browser that looks and works like the Mac OS X 10.6 Snow Leopard Finder.

The same source builds on old and new Macs:

| Mac | Build | Architectures |
|---|---|---|
| Mac OS X 10.4 Tiger / 10.5 Leopard / 10.6 Snow Leopard | Apple gcc 4.0 + 10.4u SDK | ppc, i386 |
| Current macOS | clang | arm64, x86_64 |

**Status: ready to test.** It is tested on a real iBook G4 (Mac OS X 10.4.11 Tiger) and on an Apple Silicon Mac. It is not tested on 10.5 Leopard or 10.6 Snow Leopard yet.

## Download

**[AquaFinder-MacOSX10.4-10.7.zip](https://github.com/watermark-hd/AquaFinder-Legacy/releases/latest)**: ready-to-use app for old Macs, Mac OS X 10.4 Tiger to 10.7 Lion (PowerPC and Intel). Tested on 10.4.11 Tiger only, so reports from 10.5, 10.6 and 10.7 are welcome.

Unzip it, drag `AquaFinder.app` into your Applications folder and open it. Tiger's stock Safari can't open GitHub, so download it on a newer Mac and copy it over.

For macOS 10.15 Catalina or later, use the regular [AquaFinder](https://oldmac.policy-log.jp/en/apps/aquafinder/) (dmg).

## Features

- Icon, List and Column views (⌘1–⌘3), with sorting and Arrange By
- Sidebar with Devices, Shared and Places, eject buttons, and drag to add or remove places
- Copy, move, duplicate, rename, new folder, move to Trash, with undo
- Drag and drop, spring-loaded folders, copy progress window
- Get Info, Summary Info (⌃⌘I) and Inspector (⌥⌘I)
- Labels, context menus, View Options (⌘J) with text and icon sizes
- Quick Look with the Space key (built-in viewer on Tiger)
- Title bar path menu (⌘-click the window title)
- **Search (⌘F)**, filtered by Kind and Last Modified date
  - Local disks: Spotlight
  - NAS and disks without a Spotlight index: a fast multi-threaded crawler. On a NAS it is much faster than the Finder's search.
- Fast on network volumes (NAS): disk access never blocks the window

## Build

No Xcode project is needed. Just run `make`:

```sh
make          # builds build/AquaFinder.app
make run      # builds and opens it
make clean
```

The Makefile picks the compiler from the OS version:

- **10.4 – 10.6:** `gcc-4.0` with `/Developer/SDKs/MacOSX10.4u.sdk`, universal `ppc` + `i386`
- **10.7 and later:** `clang` with the current SDK, universal `arm64` + `x86_64`

You can override any of these, for example:

```sh
make CC=gcc-4.2 SDK=/Developer/SDKs/MacOSX10.5.sdk ARCHS=ppc
```

## Code style

So that it still compiles with gcc 4.0 on Tiger, the code uses Objective-C 1.0 only:

- no `@property`, dot syntax, fast enumeration (`for ... in`), blocks, GCD or literals
- manual memory management (retain / release)
- background work with `NSThread`, and results passed back with `performSelectorOnMainThread:`

Disk access (directory listing, `stat`, `statfs`) never runs on the main thread, so a slow NAS doesn't freeze the window.

## License

MIT License. See [LICENSE](LICENSE).

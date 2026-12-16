# mtgo-wine

Run **Magic: The Gathering Online** on Linux **with sound**, using Wine 11.23
plus a small set of patches, packaged in a container (Docker or Podman).

I did some performance fixes on last updates and it's as fast as in Windows 
for me.

I've submitted the information needed in the official Wine community to they
fix it in their main repo.

Thanks to pauleve, for his great work debugging the sound problem and
mantaining his repo with good information.

> **Unofficial.** These patches are not part of Wine. They were developed with
> the help of an AI assistant (Claude) and **are not submitted to WineHQ**,
> because Wine does not accept LLM-generated code. The diagnosis was reported to
> WineHQ as a bug so the Wine developers can write an official fix (see
> [BUG-REPORT.md](BUG-REPORT.md)).

## Why MTGO has no sound in Wine

MTGO plays audio through NAudio. Two separate Wine issues each silence it:

1. **`waveOutGetVolume()` with a device ID.** MTGO calls
   `waveOutGetVolume(0, &vol)`. Windows accepts a device ID there; Wine
   returned `MMSYSERR_INVALHANDLE` without filling `vol`, so the game read
   volume 0.
2. **`IWMResamplerProps::SetHalfFilterLength()` returned `E_NOTIMPL`.** NAudio
   treats that as fatal while setting up the Media Foundation resampler, and
   MTGO falls back to playing silence.

## Patches

| Patch | What it does | Needed for MTGO sound |
|---|---|---|
| `0001-winmm-...` | waveOutGetVolume/SetVolume accept device IDs (+ test) | yes |
| `0002-resampledmo-...` | implement SetHalfFilterLength | yes |
| `0003-mmdevapi-...` | COM identity fix for session volume interfaces | no |
| `0004-mfwmaaec-...` | unregister the correct CLSID | no |
| `0005-winebth.sys-...` | load without radios when there is no BlueZ (containers) | no |
| `0006-combase-winewayland.drv-...` | log expected conditions as warnings, not errors | no |
| `0007-win32u-user32-imm32-...` | sign-extend keyboard layout handles (HKL) like Windows | yes, for ClickOnce |
| `0008-imm32-...` | builtin IME only takes keys when it is open | yes, for the login code field |
| `0009-winewayland.drv-...` | take monitor rotation (portrait monitors) into account | yes, with rotated monitors |
| `0010-win32u-...` | drop saved display modes from another orientation | yes, with rotated monitors |
| `0011-win32u-...` | keep the current mode of a vertical display in its mode list | yes, with rotated monitors |
| `0012-winewayland.drv-...` | primary monitor from KDE (`kde_output_order_v1`) | yes, with several monitors on KDE |

They apply cleanly on top of `wine-11.23`. Patches 0005 and 0006 keep the log
free of `err:` lines that are not real problems, so a real error stands out.

## Requirements

- Linux with X11 or Wayland (XWayland)
- PulseAudio or PipeWire (with `pipewire-pulse`)
- `podman`, or `docker` with the **buildx** plugin (BuildKit). Images are built
  with `docker buildx build`; Docker's legacy builder (`docker build` without
  buildx) builds every stage of the Dockerfile, so `./mtgo.sh install` would
  compile Wine too. `./install-docker.sh` installs buildx, also when Docker is
  already installed. To install Docker automatically on Arch/CachyOS
  (and other Arch derivatives), Debian, Ubuntu (and derivatives) or Fedora:

  ```sh
  ./install-docker.sh      # or: ./mtgo.sh install-docker
  ```

  It installs the packages (Docker's official repository on Debian, Ubuntu and
  Fedora), enables the service and adds you to the `docker` group. No reboot is
  needed for `mtgo.sh`: it picks up the new group by itself; other terminals
  need a new login. `./mtgo.sh` also offers to run it when neither engine is
  installed. Note that the `docker` group is root-equivalent; Podman is the
  rootless alternative and is preferred when installed.

## Usage

```sh
git clone https://github.com/thedevnull/MTGO.git
cd MTGO
./mtgo.sh install   # uses the prebuilt Wine from the GitHub release (a few minutes)
./mtgo.sh           # first run: creates the prefix, installs .NET 4.8 and MTGO
```

`./mtgo.sh install` and `./mtgo.sh build` make the same image; choose one:

- **`install`** downloads the Wine that GitHub Actions compiled from exactly the
  patches in your `patches/` folder and the same build options (the release tag
  contains a hash of both)
  and checks its SHA-256. If there is no release for your patches yet, it says
  so and you can use `build`.
- **`build`** compiles Wine with the patches on your machine (takes a while).

### Prebuilt Wine releases

`.github/workflows/wine-release.yml` compiles Wine when `patches/` or the
`Dockerfile` change on `main` (or when started by hand in the Actions tab) and
publishes `wine-mtgo-<version>-<hash>-x86_64.tar.xz` plus its `.sha256` as a
release tagged `wine-<version>-mtgo-<hash>`. Nothing is rebuilt if a release for
the same patches and build options exists. `./mtgo.sh release-tag` prints the tag for your patches.

The package also works without the container: unpack it and point Lutris or
your scripts at `wine-mtgo/bin/wine` (built on Ubuntu 24.04, so it needs a
similarly recent distribution).

The Wine prefix (with MTGO, your settings and logs) lives in
`~/.local/share/mtgo-wine` and survives image rebuilds.

Other commands:

```sh
./mtgo.sh winecfg   # Audio tab -> "Test sound" to check audio
./mtgo.sh debug     # writes ~/.local/share/mtgo-wine/mtgo-debug.log
./mtgo.sh shell     # shell inside the container
./mtgo.sh check     # errors in the last run's log (~/.local/share/mtgo-wine/mtgo-run.log)
```

Each run's output is saved to `mtgo-run.log` in the data folder; `./mtgo.sh check`
lists any errors in it and prints "No errors" when there are none.

Options (environment variables): `ENGINE=docker|podman`, `IMAGE=...`,
`MTGO_DATA=/path/to/data`, `MTGO_DRIVER=auto|wayland|x11`,
`MTGO_RENDERER=software|gdi`.

Existing prefixes are upgraded automatically on the next start (each step runs
once). After pulling a new version, rebuild the image with `./mtgo.sh build`.

### ClickOnce start

MTGO's installer is a ClickOnce application. .NET first asks COM for the
ClickOnce service (`dfsvc.exe`); when that service is not registered it starts
`dfsvc.exe` itself and retries until the service answers, and Wine logs every
attempt as `err:ole:create_server class {20fd4e26-...} not registered`. The
prefix registers `dfsvc.exe` as the COM server for that class, so COM starts it
on the first request: no failed attempts and a faster start.

### Wayland

On a Wayland desktop, MTGO uses Wine's native Wayland driver (`MTGO_DRIVER=auto`).
Under XWayland, every MTGO window and dialog (deck editor, confirmations) goes
through X11 window management, and the game freezes briefly each time. Wine's
"virtual desktop" also avoids that, but puts the game inside a big window. If
something misbehaves with the Wayland driver, go back to X11 with
`MTGO_DRIVER=x11 ./mtgo.sh`.

### Desktop shortcut

After MTGO has been installed once, add it to your application menu:

```sh
sudo pacman -S icoutils        # or dnf / apt install icoutils (optional, for the MTGO icon)
./install-desktop.sh           # ./install-desktop.sh --remove to undo
```

The icon is extracted from your own MTGO installation and is not shipped with
this repository. If you move the repository folder, run the script again.

## Using the patches without the container

```sh
git clone --branch wine-11.23 https://gitlab.winehq.org/wine/wine.git
cd wine
git am ../mtgo-wine/patches/*.patch
./configure --enable-archs=i386,x86_64
make -j"$(nproc)"
```

Then point Lutris (Runner options -> Wine version -> Custom) or your own scripts
at the resulting `wine` binary. Note that Proton/umu prefixes keep the real
prefix in a `pfx/` subdirectory.

## Troubleshooting

- **No sound:** run `./mtgo.sh winecfg` and test the sound. If that works but
  MTGO is silent, run `./mtgo.sh debug` and open an issue with
  `grep -E "waveOutGetVolume|SetHalfFilterLength|transform_Process" mtgo-debug.log | sort | uniq -c`.
- **ClickOnce/dfsvc crash "Arithmetic operation resulted in an overflow" in
  `InputLanguage.get_Culture()`:** Wine built some keyboard layout handles
  zero-extended, and .NET's `(int)handle` overflows on them (it happens with the
  Wayland driver when the window gets keyboard focus). Patch 0007 fixes it;
  rebuild the image. Until then, `MTGO_DRIVER=x11 ./mtgo.sh` avoids it.
- **Typing does nothing in the login code (two-factor) field, on Wayland:** Wine's
  builtin IME took every key even when the field had closed it, and gave the
  key back only on key up, so the field got no characters. Patch 0008 fixes
  it; rebuild the image. Until then, `MTGO_DRIVER=x11 ./mtgo.sh` avoids it.
- **Window cut off (white band on the left) or maximized to the wrong size, with
  several monitors, on Wayland:** Wine ignored monitor rotation (patch 0009),
  could not use the current mode of a vertical monitor (0010, 0011: "display
  settings returned -2") and made the top-left monitor the primary one, so
  MTGO centered and maximized itself on a portrait monitor while KDE showed it
  on the main one. With 0012, the primary monitor is the one KDE says
  (`kde_output_order_v1`, "priority 1" in `kscreen-doctor -o`). Other
  compositors don't announce it: there the primary is the top-left monitor.
  `MTGO_DRIVER=x11 ./mtgo.sh` avoids all of it.
- **Black window:** WPF draws with its own software renderer
  (`DisableHWAcceleration`), which avoids the black window without turning off
  Wine's 3D support. If you still get a black window, start with
  `MTGO_RENDERER=gdi ./mtgo.sh` (the previous setup).
- **Start over:** delete `~/.local/share/mtgo-wine`.

## License

The patches modify Wine and are distributed under the same license as Wine:
the GNU Lesser General Public License, version 2.1 or later. The scripts in this
repository are released under the same license.

Magic: The Gathering Online is a trademark of Wizards of the Coast. This project
is not affiliated with Wizards of the Coast, Daybreak Games or WineHQ.

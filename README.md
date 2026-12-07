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

They apply cleanly on top of `wine-11.23`.

## Requirements

- Linux with X11 or Wayland (XWayland)
- PulseAudio or PipeWire (with `pipewire-pulse`)
- `podman` or `docker`. To install Docker automatically on Arch/CachyOS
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
git clone https://github.com/thedevnull/mtgo-wine.git
cd mtgo-wine
./mtgo.sh build     # builds Wine inside the image (takes a while)
./mtgo.sh           # first run: creates the prefix, installs .NET 4.8 and MTGO
```

The Wine prefix (with MTGO, your settings and logs) lives in
`~/.local/share/mtgo-wine` and survives image rebuilds.

Other commands:

```sh
./mtgo.sh winecfg   # Audio tab -> "Test sound" to check audio
./mtgo.sh debug     # writes ~/.local/share/mtgo-wine/mtgo-debug.log
./mtgo.sh shell     # shell inside the container
```

Options (environment variables): `ENGINE=docker|podman`, `IMAGE=...`,
`MTGO_DATA=/path/to/data`, `MTGO_DRIVER=auto|wayland|x11`.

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
- **Black window:** the setup applies `renderer=gdi`; if you changed it, reapply
  with `./mtgo.sh shell` -> `winetricks renderer=gdi`.
- **Start over:** delete `~/.local/share/mtgo-wine`.

## License

The patches modify Wine and are distributed under the same license as Wine:
the GNU Lesser General Public License, version 2.1 or later. The scripts in this
repository are released under the same license.

Magic: The Gathering Online is a trademark of Wizards of the Coast. This project
is not affiliated with Wizards of the Coast, Daybreak Games or WineHQ.

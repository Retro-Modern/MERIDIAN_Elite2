# MERIDIAN 816 for the Ultimate 64 Elite II

*A home computer that never existed — now on the Ultimate 64 Elite II.*

MERIDIAN 816 is an original computer, first built as a
[MiSTer core](https://github.com/Retro-Modern/MERIDIAN_MiSTer): a 65C816 CPU,
its own graphics, sprite, sound, copper and blitter chips, Microsoft BASIC,
a machine-code monitor, a workshop with editors, and the HORIZONT desktop.
This repository is the same machine as a **large core for the TRX64U
MultiCore firmware** on the Ultimate 64 Elite II. The core includes the
RISC-V co-processor **SCHUB**.

Everything about the machine itself — BASIC, the chips, the workshop, the
programs — is described in the
[MERIDIAN_MiSTer README](https://github.com/Retro-Modern/MERIDIAN_MiSTer#readme)
and holds here as well. This page covers what is different on the Elite II:
installing the core, the picture, and the network service.

Made by [retro-modern.net](https://retro-modern.net).
Questions and bug reports go to
**[forum.retro-modern.net](https://forum.retro-modern.net)** (English and German).

## What you need

- An **Ultimate 64 Elite II** or a **C64 Ultimate**.
- The **TRX64U MultiCore host 0.2.1 or newer** on it, from
  [Jondalar/TRX64U-MultiCore](https://github.com/Jondalar/TRX64U-MultiCore/releases).
  Installing it replaces the boot firmware. Your old firmware stays on the
  board as a core and can be started again. Read its `INSTALL.md` first.
  TRX64U itself names the C64 Ultimate as its tested board, and you leave
  the warranty of Gideon and Commodore when you install it. We run the
  MERIDIAN core daily on an Elite II, since 13 December 2026 with host
  0.3.1 (before that with 0.2.1). A user has since run it successfully
  on a **C64 Ultimate** as well.
- A USB stick or SD card, FAT32 or exFAT.
- An HDMI screen. The core has no analogue picture.
- For the network functions: the Elite II in your network (cable, or WiFi
  set up in the host) and a second computer that runs the network service
  (see below).

## Install the core

1. Download `meridian.cor` from the
   [latest release](https://github.com/Retro-Modern/MERIDIAN_Elite2/releases/latest).
2. Copy it into the folder `/cores/` on the stick or SD card.
3. Switch the Elite II on while holding **C=**. The boot menu of the host
   appears.
4. Open the File Browser with **F3**, go to `/cores/meridian.cor` and press
   **A**. MERIDIAN 816 is now an entry in the boot menu.
5. Start it from the boot menu. Loading the core from the stick takes about
   half a minute. Then it boots into BASIC.

At its first start the core creates the folder `/cores/meridian/`. Its
settings go to `meridian.cfg` and the save files of cartridges go to
`saves/<cartridge>.sav`.

**The core menu** opens with the **Menu button** on the board, or with
**Scroll Lock** or the **Menu** key of a USB keyboard. In the menu:

| Key | What |
|---|---|
| **F1** Home | Load program (`.MER`), Insert cartridge (`.MOD`), Drive 1 and Drive 2 (`.DSK`), eject, reset |
| **F3** Library | The file browser of the stick and the SD card |
| **F5** MERIDIAN | The settings of the machine, and the tab **Video** (see below) |
| **F8** System | `Return to host menu`: back to the boot menu without a power cycle |

The disks, cartridges and programs of the MiSTer version run unchanged.
Get them from the
[MERIDIAN_MiSTer release](https://github.com/Retro-Modern/MERIDIAN_MiSTer)
(`extras/MERIDIAN_disks.zip`) and from the downloads on
[retro-modern.net](https://retro-modern.net/en/downloads.html). For example,
HORIZONT goes in as a cartridge.

**Keyboard:** the C64 keyboard of the Elite II is mapped like the MEGA65
layout of the MiSTer version. **C=** plus a letter gives the umlauts, and
**C=** plus **F1/F3/F5/F7** gives **F9–F12**.

**Mouse:** a USB mouse works in HORIZONT and in BASIC
(`MOUSE()`), and since the release of 2026-12-14 its wheel does too.

## Picture: full screen and the settings to check

The picture goes through **two** settings: the host's, and the core's.

**1. The host (TRX64U boot menu).** The host picks the HDMI mode that it
also hands to every core. Press **V** in the boot menu, or F8 Settings →
Picture, to choose it. Only modes that your screen names in its EDID are
listed. If a core's picture stays black, the screen cannot take the mode:
go back to the host (F8 → Return to host menu, or a power cycle with C=),
press **V**, and pick another mode. Note that the host prefers 50 Hz modes
when the screen has them.

**2. The core (core menu, F5, tab Video).**

| Setting | Values | Advice |
|---|---|---|
| **Picture** | the HDMI modes of your screen | The **native resolution of your screen**, so that the screen does not scale a second time. A change asks *Keep this picture?* for 8 s. |
| **Scale** | Integer, Fit, Fill | **Fill** gives **full screen**. The picture is 320×240 (or 640×480), so Fill scales by an uneven factor, while Integer keeps sharp pixels and leaves a border. |
| **Video standard** | PAL (50 Hz), NTSC (60 Hz) | **NTSC** on a 60 Hz screen gives the smoothest scrolling. Programs that count frames run one fifth faster under NTSC, as on the MiSTer. Default PAL. |

A setup that works well on a 60 Hz monitor: Video standard **NTSC**,
Picture **1280 × 1024 (60 Hz)** (that monitor's native mode), Scale
**Fill**. The settings are kept in `/cores/meridian/meridian.cfg`.

## SID sockets, LED strip and the other settings

All of these are in the core menu: **F5**, tab **MERIDIAN**, and the actions
on **F1** Home.

| Setting | Values | What it does |
|---|---|---|
| **SID socket 1**, **SID socket 2** | Auto, Off | The two SID sockets of the board. **Auto** detects the chip at every start. An 8580 is switched on by itself, an empty socket stays off. A 6581 stays off until you switch it on (see below). |
| **LED strip** | Programs, Sound level, Off | The LED strip in the case. **Programs**: a program sets the colours, and the strip stays dark until one does. **Sound level**: a level meter for everything you hear, left and right from the middle outwards. |
| **Cartridge start** | Auto, Off | Whether an inserted cartridge starts by itself. |
| **Ultimate DMA service** | Enabled, Disabled | Lets tools on a PC send programs to the machine over the network (TCP port 64). The network service below does not need it. |

**A 6581** needs the higher voltage. Switch it on with **F1** Home →
`SID socket 1: 6581 at 12 V` (or socket 2). It works only if a 6581 was
detected in that socket, and it is not stored: do it again after each start
of the core.

**The real SID in your own programs:** socket 1 is at `$CE00` (52736), socket
2 at `$CE20` (52768), with the same registers in the same order as at `$D400`
on the C64.

**The LED strip in your own programs:**

| Address | |
|---|---|
| `$CE80` (52864) | number of the LED, 0–127 (cores up to 2026.12.24: 0–31; in 2026.12.25 the LEDs from 64 on stay dark) |
| `$CE81`–`$CE83` (52865–52867) | red, green, blue; writing blue sets the LED and moves on to the next one |
| `$CE84` (52868) | number of LEDs, 1–128 (cores up to 2026.12.24: 1–32), 24 after power-on. The keyboard of the C64 Ultimate has 70 |
| `$CE85` (52869) | 1 = on, 0 = dark |
| `$CE86` (52870) | brightness, 0–31 |
| `$CE8A` (52874) | read: how many LEDs the core accepts, 128. Cores up to 2026.12.24 read 255 here and accept 32 |

```basic
10 POKE 52864,0
20 FOR I=0 TO 23
30 POKE 52865,255:POKE 52866,I*10:POKE 52867,0
40 NEXT
50 POKE 52869,1
```

**F8** System → `Bug report` writes a text file with versions and settings
into the folder `report` on the SD card (or the USB stick, if there is no
card). It is not sent anywhere. Attach it when you report a problem.

## Network service

On the MiSTer the network functions run on the MiSTer's own Linux. The
Elite II has no Linux, so the **network service runs on another computer in
the same network** — a PC, a Mac, a NAS or a Raspberry Pi — and talks to the
core over its DRAHT bridge (TCP port 8160 on the Elite II).

It gives the BASIC `NET` commands, **drive 3** (a folder on that computer),
the TIEFGANG ranking, and for HORIZONT: RADIO, SID JAM, WEATHER, NEWS, the
browser page of ATLAS, TAKTSTOCK's net jam, JPG/PNG/GIF pictures, KATALOG,
printing, and the online game HANSE&HIEBE. Without the service the core runs
fine, only these functions are missing.

**Ready-made packages** (in every release):

| Package | For | Contains |
|---|---|---|
| `MERIDIAN_E2_network_windows.zip` | Windows 10/11, x64 | everything: Python and mpg123 are included |
| `MERIDIAN_E2_network_macos.zip` | macOS 11 or newer, Apple silicon and Intel | needs python3 (the developer tools) and, for RADIO and SID JAM, ffmpeg |
| `MERIDIAN_E2_network_linux.zip` | Linux x86_64: PC, NAS, server | needs python3 and mpg123; `install-service.sh` sets it up as a systemd service |
| `MERIDIAN_E2_network_raspberrypi.zip` | Raspberry Pi OS / DietPi, 64 and 32 bit | needs python3 and mpg123; also with `install-service.sh` |

1. Unzip the package and start `start-meridian.bat` (Windows),
   `start-meridian.command` (macOS, first time right-click → Open) or
   `./start-meridian.sh` (Linux, Pi).
2. It asks once for the **address of the Elite II** (shown in the host menu,
   or in your router) and keeps it in `elite2.txt`. If you have set a
   network password in the host, put it into a file `password.txt` next to
   it.
3. When it shows `DRAHT-Bruecke: verbunden mit <address>:8160` and
   `MERIDIAN laeuft`, it is connected. In BASIC: `DRIVE 3` then `DIR`.

Run **only one service per Elite II**. Since core 20261215 a second one
cannot get in the way: it waits and says *another network service is
already serving this Elite II*, and takes over once the first one has
stopped (with older cores two services disturb each other). On Windows the firewall asks
once. Allow private networks, so the browser page on port 816 can be
reached. The `README.txt` in each package has the details.

## Building

See [BUILDING.md](BUILDING.md). In short: this repository holds what the
MERIDIAN adds to a TRX64U MultiCore checkout. The Elite II wrapper, the
patches to the MERIDIAN RTL and the core application are in `kern/`. They
are built with Vivado 2025.2 and the RISC-V toolchain of TRX64U, together
with the RTL and ROMs of MERIDIAN_MiSTer. Source comments and scripts are in
German.

## Credits and licenses

- **TRX64U MultiCore** — host, boot menu, the common core application and
  the large-core frame — by **Jondalar**
  ([TRX64U-MultiCore](https://github.com/Jondalar/TRX64U-MultiCore)),
  GPL-3.0. The files in `kern/trx/` that bear TRX64U names (`top.v`,
  `ddr2_port.v`, `bling_io.v`) are modified copies of its host files, and
  `slip_encoder.vhd` is a modified copy of Gideon's. It
  also builds on **Gideon Zweijtzer**'s Ultimate firmware blocks, see the
  licensing notes of TRX64U.
- **MERIDIAN 816** RTL, ROMs and the network service: © 2026
  [retro-modern.net](https://retro-modern.net), GPL-3.0-or-later. The CPU is
  P65C816 by **srg320** in the SystemVerilog translation by
  **Alan Steremberg**. The full list is in the MERIDIAN_MiSTer README.
- **SCHUB** uses **VexRiscv** by SpinalHDL, MIT license
  (`kern/schub/LICENSE.VexRiscv`).
- **EDIT, `BRUN` and `SCHUB` in BASIC**: contributed by **James Gill**.
- The network packages contain reSID by **Dag Lem** (GPL-2.0-or-later),
  stb_image by **Sean Barrett** (public domain / MIT), and in the Windows
  package Python (PSF license) and mpg123 (LGPL-2.1). Sources and licenses
  are in each package.
- This repository: GPL-3.0-or-later, see [LICENSE](LICENSE).

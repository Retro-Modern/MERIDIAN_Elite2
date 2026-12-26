# Building the MERIDIAN core for the Elite II

The core is a **large core** of TRX64U MultiCore: one flat bitstream for the
XC7A50T that holds the TRX64U host and the MERIDIAN side by side, plus the
TRX64U core application with the MERIDIAN descriptor. This repository holds
only what the MERIDIAN adds. The rest comes from two other repositories:

| From | What |
|---|---|
| [Jondalar/TRX64U-MultiCore](https://github.com/Jondalar/TRX64U-MultiCore) | host RTL, Vivado scripts, core application, `cor_pack.py` |
| [Retro-Modern/MERIDIAN_MiSTer](https://github.com/Retro-Modern/MERIDIAN_MiSTer) | the MERIDIAN RTL (`rtl/`) and ROMs (`rom/*.hex`) |
| this repository, `kern/` | the Elite II wrapper, RTL patches, the small ORGEL, SCHUB, the core application part |

The releases of 2026-11-28 and 2026-12-14 were built from TRX64U-MultiCore commit
`135d71b` (v0.2.0-65) and MERIDIAN_MiSTer commit `ab30be0`, and run under
host 0.2.1 (the first) and 0.3.1 (both). The cores 2026.12.24, 2026.12.25 and
2026.12.26 use the same commits and were tested with host 0.3.6. Comments and script messages are in German.

## What is in `kern/`

| Path | What |
|---|---|
| `trx/meridian_e2.v` | the wrapper: clocks (24/48 MHz), registers, keyboard, picture into the host's frame buffers, sound, chip RAM in DDR2 |
| `trx/mer_*.v` | its parts: chip RAM (`mer_chipram`), DDR2 window for expansion RAM, BOTE and DRAHT (`mer_zusatz`, `mer_ddrwahl`), loading (`mer_ioctl`), keyboard (`mer_tasten`), SID sockets, LEDs |
| `trx/top.v`, `trx/ddr2_port.v`, `trx/bling_io.v` | modified copies of TRX64U host files (the reason is in the head of each file) |
| `trx/slip_encoder.vhd` | Gideon's encoder for the WiFi module with one line fixed; `build_mono.tcl` takes it instead of the one in the checkout |
| `trx/hdmi_timing.v`, `trx/hdmi_out.v` | copies of the TRX64U host files with two constant sums of the HDMI mode taken from registers, which closes the timing at 150 MHz; the picture is the same clock for clock |
| `layer2_meridian.v` | the port list of the core contract |
| `rtl-patch/*.patch`, `patchen.sh` | the changes to `meridian_core.sv`, `pinsel.sv` and `kran.sv` (chip RAM in DDR2 with wait states, glow line buffers in block RAM, column copy for SCHUB) |
| `rtl-neu/orgel.sv` | a smaller ORGEL: the same sound, about 40 % fewer LUTs |
| `schub/` | SCHUB, the RISC-V co-processor (VexRiscv, 32 KiB instruction / 16 KiB data cache) |
| `mono/build_mono.tcl` | the Vivado build; `opt.tcl` runs `opt_design` alone with a chosen directive; `nachplatzieren.tcl` tries further placements when timing misses, `feinschliff.tcl` reroutes the last failing nets, `inkrement.tcl` reuses the placement of an earlier routed build |
| `mono/rom_dump.tcl`, `rom_tausch.py`, `rom_tausch.tcl`, `cor_bit.py` | swap only the ROM contents in a routed checkpoint, without a new place and route |
| `coreapp/` | the MERIDIAN part of the core application (`meridian.cc`: menu, media, settings, DRAHT bridge on TCP 8160), `einbau.sh` puts it into a TRX64U checkout, `bauen.sh` builds it, `test.sh` tests the descriptor |

## 1. Lay out the TRX64U checkout

```
git clone https://github.com/Jondalar/TRX64U-MultiCore.git
git clone https://github.com/Retro-Modern/MERIDIAN_MiSTer.git
git clone https://github.com/Retro-Modern/MERIDIAN_Elite2.git
T=TRX64U-MultiCore/cores/meridian
mkdir -p $T/rtl $T/rom
cp -r MERIDIAN_MiSTer/rtl/* $T/rtl/
MERIDIAN_RTL=$PWD/MERIDIAN_MiSTer/rtl sh MERIDIAN_Elite2/kern/patchen.sh $PWD/$T/rtl
cp MERIDIAN_MiSTer/rom/{basic,dos,kern,song,werkstatt}.hex $T/rom/
cp -r MERIDIAN_Elite2/kern/{trx,mono,schub,rtl-neu} MERIDIAN_Elite2/kern/layer2_meridian.v $T/
```

`patchen.sh` overwrites the three patched files in `rtl/`, and the other RTL
files stay as they are.

## 2. The bitstream (Vivado 2025.2)

From the folder `host` of the checkout. On Windows `sha256sum` must be on the
PATH (Git for Windows has it), or Vivado stops at once:

```
cd TRX64U-MultiCore/host
set TRX_BUILD=build_mono_meridian
set MER_SCHUB=1
set TRX_FEATURES=none
set TRX_DEFS=NO_C64VIDEO
vivado -mode batch -nojournal -source ../cores/meridian/mono/build_mono.tcl
```

All four variables are needed. Without them the build keeps the JTAG debug
master and the C64 picture path, and placement fails because the design is
too full. Expect about 90 % LUTs and 97 % block RAM. If the routed timing
misses slightly, `mono/nachplatzieren.tcl` (with the same `TRX_BUILD`)
tries further placements from the routed checkpoint, and
`mono/feinschliff.tcl` reroutes only the last few failing nets (the cores
2026.12.24 and 2026.12.25 needed both). The result is
`build_mono_meridian/meridian_mono.bit`.

When placement itself fails or timing misses by a lot, make room first:
stop after synthesis (`TRX_STOP=synth`), run `mono/opt.tcl` with
`TRX_OPT=ExploreArea` (it reads `synth.dcp` from `TRX_QUELLE` and writes
`opt.dcp` to `TRX_BUILD`), then `mono/nachplatzieren.tcl` with
`TRX_DIRS=Explore`. The core 2026.12.26 was built this way and met timing in
the first pass. `TRX_SYNTH=AreaOptimized_high` for `build_mono.tcl` saves
more LUTs (about 4.5 %) and met timing as well in our runs.

After a small RTL change `mono/inkrement.tcl` is the better way: it takes
the new `opt.dcp` (`TRX_BUILD`) and reuses placement and routing of an
earlier routed checkpoint (`TRX_VORLAGE`). The release of 2026-12-14 was
made this way. It writes `meridian_ink.bit` when the timing is met.

## 3. The core application

```
MERIDIAN_Elite2/kern/coreapp/bauen.sh TRX64U-MultiCore
```

`einbau.sh` (called by `bauen.sh`) adds the descriptor and its registration
to the checkout. It can run again. `bauen.sh` builds natively with xPack
`riscv-none-elf-gcc` 14.2 under `werkzeug/riscv/` next to `kern/`. The head
of the script names the four places where a native build fails otherwise.
TRX64U's own build container works as well. The result is
`host-app/target/u64ii/riscv/coreapp/result/coreapp.bin`.
`kern/coreapp/test.sh` tests the descriptor against a model of the register
block.

## 4. Pack the `.cor`

```
cd TRX64U-MultiCore
tools/pack_large_cor.sh --id meridian --name "MERIDIAN 816" --short MER \
    --version "$(python3 tools/semver.py get ../MERIDIAN_Elite2/kern/VERSION)" \
    --bit host/build_mono_meridian/meridian_mono.bit \
    --app-bin host-app/target/u64ii/riscv/coreapp/result/coreapp.bin --out out
python3 tools/cor_pack.py check out/meridian.cor
```

The version is the date of the release (`2026.12.19` for release 20261219)
and is set in one place, `kern/VERSION`. `bauen.sh` puts it into the core
application (core menu, F8 System, *Build*), the packer into the `.cor` (boot
menu of the host). `cor_pack.py replace-app` and `cor_bit.py` keep the old
version of the `.cor`; `kern/mono/cor_fassung.py IN.cor OUT.cor` then
writes the new one and stops if the application inside carries another.
Set `TRXTOOLS` to the `tools` folder of the TRX64U-MultiCore checkout.

## Only new ROMs

When only the ROM contents change, no new place and route is needed:
`mono/rom_dump.tcl` lists the block RAM cells of each ROM in the routed
checkpoint. `rom_tausch.py` writes the new contents for them (one ROM per
run, checked against the old `.hex`), and `rom_tausch.tcl` writes the
bitstream. `cor_bit.py OLD.cor NEW.bit OUT.cor` then swaps only the
bitstream in an existing `.cor`.

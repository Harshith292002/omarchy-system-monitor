# System Monitor for Omarchy

[![Omarchy 4.0+](https://img.shields.io/badge/Omarchy-4.0%2B-c6aa75?style=flat-square)](https://omarchy.org/manual/shell-plugins/)
[![Validate](https://img.shields.io/github/actions/workflow/status/Harshith292002/omarchy-system-monitor/validate.yml?branch=main&style=flat-square&label=validate)](https://github.com/Harshith292002/omarchy-system-monitor/actions/workflows/validate.yml)
[![MIT License](https://img.shields.io/badge/license-MIT-6aa6b2?style=flat-square)](LICENSE)

A low-overhead dashboard for the Omarchy bar. System Monitor reads Linux
metrics directly from `/proc` and `/sys`, so it stays responsive without a
background daemon or telemetry service.

![System Monitor dashboard preview](preview.png)

<p align="center"><sub>Built from a live Omarchy capture; system identifiers anonymized.</sub></p>

## Highlights

- Adaptive bar widget that can show CPU, memory, GPU, or both
- Expandable dashboard for CPU, RAM, temperature, load, and uptime
- Platform sensor section on Apple Silicon (Asahi): every labelled SMC
  temperature and power rail, since no SoC die sensor exists there
- Fan control on Apple Silicon (optional, via the `asahi-fanctl` helper):
  live RPMs, SMC/Auto plus Quiet, Boost, Full, and custom heatpipe-power
  curve presets
- Bar `Temp` mode: heatpipe watts on Asahi (`HEAT`), package °C elsewhere
  (`TEMP`); never selected by Adaptive
- GPU utilization, temperature, VRAM, and GTT, with per-sensor vendor fallbacks
- Two-minute CPU, memory, and GPU history with per-core utilization
- Mirrored network throughput history on a shared scale
- Automatic disk discovery with live read and write rates
- Root, swap, and every mounted local disk in one capacity section, discovered automatically
- Configurable refresh intervals and warning thresholds
- Native Omarchy styling with no bundled theme or hard-coded palette

<p align="center">
  <img src="docs/screenshots/system-monitor-panel.png" alt="System Monitor panel with CPU, memory, temperature, network, disk throughput, and a capacity section listing the root filesystem, swap, and an auto-discovered boot partition" width="485">
</p>

## Install

System Monitor requires Omarchy 4.0 or newer with shell plugin support.

```sh
omarchy plugin add https://github.com/Harshith292002/omarchy-system-monitor.git --enable
```

The shell normally picks up the plugin immediately. If the widget does not
appear, restart it once:

```sh
omarchy restart shell
```

## Use

| Action | Result |
| --- | --- |
| Left-click | Open or close the dashboard |
| Right-click | Cycle `Adaptive` → `CPU` → `Memory` → `Both` → `Icon` (`GPU` is added to the cycle automatically when a card publishes a utilization counter) |
| Middle-click | Open `btop` |
| `R` while open | Refresh metrics now |
| `B` while open | Open `btop` |

Adaptive mode displays whichever of CPU or memory is currently under more
pressure. Warning and critical colors follow the active Omarchy theme.

## Metrics

| Area | Source |
| --- | --- |
| CPU, per-core load, and uptime | `/proc/stat`, `/proc/loadavg`, `/proc/uptime` |
| Memory and swap | `/proc/meminfo` |
| Network throughput | `/proc/net/route`, `/proc/net/dev` |
| Disk throughput | `/proc/diskstats` and `/sys/class/block` |
| CPU temperature | `/sys/class/hwmon` (`coretemp`, `k10temp`, or `zenpower`) |
| Platform sensors (Apple Silicon/Asahi) | `/sys/class/hwmon` (`macsmc_hwmon` labelled temps and power rails) |
| GPU load, temperature, VRAM, and GTT | `/sys/class/drm/card*/device` (`gpu_busy_percent`, `hwmon`, `mem_info_vram_*`, `mem_info_gtt_*`), or `nvidia-smi` for NVIDIA |
| Filesystem capacity | `df -P -k -l -T` |

Temperature is shown when a supported package sensor is available. Apple
Silicon Macs on Asahi have none — the SoC's die temperatures live in the PMU,
not sysfs — so the headline tile there shows heatpipe power (the SMC's
estimate of the watts the SoC is dissipating; it tracks the warmth you feel
and drives the fan curves), the SENSORS section lists every labelled
`macsmc_hwmon` reading, and the bar tint follows heatpipe watts and the
hottest platform temperature. Disk
activity aggregates physical devices and ignores loop, RAM, zram, floppy, and
optical devices.

The capacity section lists the root filesystem, swap, and every other local
disk `df` reports. Pseudo filesystems (tmpfs, overlay, squashfs, and so on)
and network mounts are excluded by an on-disk-type allowlist, and subvolumes
or bind mounts on one device are shown once. Removable drives appear and
disappear as they are mounted. Nothing to configure.

Each GPU tile is gated on its own sensor, because vendors expose different
subsets:

| Driver | Utilization | Temperature | VRAM | GTT |
| --- | --- | --- | --- | --- |
| `amdgpu` | yes | yes (`temp1_input`) | yes | yes |
| `i915` (Intel, pre-Arc) | no | yes, kernel 6.12+ (`temp1_input`) | no | no |
| `xe` (Intel, Arc/Meteor Lake/Lunar Lake+) | no | yes, kernel 6.15+ (`temp2_input` — `xe` has no `temp1`) | no | no |
| `nouveau` | no | yes (`temp1_input`) | no | no |
| NVIDIA (proprietary or open NVIDIA kernel modules) | yes (`nvidia-smi`) | yes (`nvidia-smi`) | yes (`nvidia-smi`) | no |

The NVIDIA backend requires NVIDIA's driver stack with working `nvidia-smi`
and NVML libraries. Both NVIDIA kernel-module flavors are expected to work:
[NVIDIA documents identical user-space components for its proprietary and
open kernel modules](https://download.nvidia.com/XFree86/Linux-x86_64/610.43.02/README/kernel_open.html).
This compatibility expectation is not a claim that both flavors have been
hardware-tested. Nouveau is a separate driver; it keeps the existing
temperature-only sysfs support and does not gain utilization or VRAM readings
through this backend.

Only `amdgpu` publishes a device-wide utilization counter in sysfs. Intel
exposes utilization through the PMU or per-client `fdinfo`, both of which need
either elevated capabilities or per-process accounting. NVIDIA readings use
`nvidia-smi`, supplied by `nvidia-utils` on Arch/Omarchy, with a working NVIDIA
driver. No extra service or elevated privileges are needed. The plugin keeps
one `nvidia-smi` process alive using continuous query mode throughout
monitoring, rather than launching a new process for each sample. It uses the
configured refresh interval (5 seconds with the panel closed, 2 seconds with
the panel open by default), and restarts the stream when the cadence changes.
Total VRAM is read once at discovery; used VRAM is queried only while the
panel is open. A watchdog restarts a stream that misses its expected sample
by 3 seconds, forcing termination after one further second if necessary.
GPU utilization and temperature continue refreshing with the panel closed,
matching sysfs monitoring and retaining history and temperature warnings.

Missing tools, an unavailable driver, and unsupported readings (`N/A`) are
treated as unavailable. A failed stream clears live NVIDIA readings and
retries at the configured cadence, backing off to once a minute while the
driver keeps failing. If NVIDIA discovery fails at startup,
reload the plugin after restoring the driver to discover it again.

A card with a temperature sensor but no utilization counter still gets a
section, showing just the tiles it can fill. When nothing is readable, the
panel keeps its original layout untouched.

GTT is the system memory the GPU has mapped through its graphics
translation table, alongside its own VRAM. Integrated graphics with a small
VRAM carve-out lean on it heavily, so on those machines it is often the more
telling of the two memory readings. A card that fills all four tiles
(utilization, temperature, VRAM, and GTT) shows them as two rows of two, so
each used/total figure stays readable.

Cards are ranked so one publishing utilization wins outright, then by video
memory, which picks the discrete adapter on hybrid systems without hard-coding
device identifiers. Two temperature-only cards in one machine — an Intel iGPU
next to an Arc card, for instance — cannot currently be told apart, and the
first is used.
NVIDIA adapters participate in the same ranking, using their reported total
VRAM, and the selected adapter is queried by UUID rather than its index.

## Fan control (Apple Silicon, optional)

On Asahi machines the panel grows a FANS section when the `asahi-fanctl`
helper and its `asahi-fand` systemd daemon are installed. Nothing is
required for the monitoring features — without the helper the section
simply explains that control is unavailable.

| Preset | Behavior |
| --- | --- |
| Auto | Fans are handed back to the SMC's automatic curve (Apple's firmware) |
| Quiet | Idles at the fan minimum, ramps from 6 W, capped at ~65% of range |
| Boost | Audible ~30% floor even at idle, 100% of range by 14 W |
| Full | Maximum RPM |
| Custom | Your own curve: RPM scales between two bounds as heatpipe power crosses a watt window, with an optional always-at-least floor |

The presets are deliberately far apart — Quiet and Boost differ by more
than 1200 RPM at idle. Live RPM rows show the effect of a preset change
immediately. The sensors section charts the thermal headline (heatpipe
watts on Asahi, package temperature elsewhere) over a two-minute window.

### Heatpipe power (definition)

On Apple Silicon under Asahi, **heatpipe power** is the SMC’s estimate of
how many watts the SoC is dumping through its heatpipes. It is **not** die
temperature (°C) and **not** chassis skin temperature — those die sensors
are not exposed in sysfs. The HEAT tile and optional bar `Temp` mode show
this value because it is the best available proxy for SoC thermal load and
the same input the fan curves follow.

Why heatpipe power and not CPU temperature: Asahi does not expose SoC die
temperatures — they live in the PMU. The SMC's heatpipe power reading is an
estimate of the heat the SoC is dissipating, which makes it the best
available proxy for how hard the chip is working.

Safety model, in order: any platform sensor at or above the critical
threshold (default 70°C, `CRITICAL_TEMP_C` in `/etc/asahi-fand.conf`)
forces maximum RPM and sends a notification; stopping or crashing the
daemon hands every fan back to the SMC (`ExecStopPost`); and a suspend hook
restores automatic control before sleep. While a preset other than Auto is
active the SMC does **not** manage the fans — the bar widget tints to say
so.

The helper is invoked through a targeted sudoers rule
(`NOPASSWD: /usr/local/bin/asahi-fanctl`); it validates every argument
(mode whitelist, per-fan RPM bounds) before touching sysfs.

## Configure

Open **Setup → Plugins → System Monitor** to change these values:

| Setting | Default | Range or behavior |
| --- | ---: | --- |
| Bar display | Adaptive | `Adaptive`, `CPU`, `Memory`, `GPU`, `Temp`, `Both`, or `Icon` (glyph only; still tints at warning/critical) |
| Closed refresh | 5 s | 2–60 seconds |
| Open refresh | 2 s | 1–10 seconds |
| Warning threshold | 80% | 50–95% |
| Critical threshold | 95% | 60–100% |
| Network interface | Automatic | Leave empty to follow the default route |

## Update

```sh
omarchy plugin update harshith.system-monitor --yes
```

## Remove

```sh
omarchy plugin remove harshith.system-monitor --yes
```

Removing the plugin removes its widget and checkout. It does not change system
packages or files outside Omarchy's plugin configuration.

## Dependencies and privacy

There are no third-party packages or services to install. The plugin uses
`bash`, `df`, and `stdbuf`, which are part of a standard Omarchy
installation. On NVIDIA cards it also runs `nvidia-smi` from the driver's own
`nvidia-utils`. `btop` is optional and is only launched when you request it.

All monitoring stays on-device. The plugin does not use the network, write a
metrics database, collect credentials, or send telemetry. Its only persistent
state is the widget configuration managed by Omarchy in
`~/.config/omarchy/shell.json`.

## Development

Validate the manifest and run the model tests from a checkout:

```sh
omarchy plugin validate .
node --test tests/model.test.js
bash tests/discovery.test.sh
```

With Quickshell installed, also run `bash tests/nvidia-runtime.test.sh` to
exercise NVIDIA sampling, failure recovery, and timeouts in an isolated
headless shell using simulated driver responses.

After applying code changes to an installed plugin, run `omarchy restart
shell` if the dashboard retains its previous behavior. The plugin watcher
can report a reload while QML still uses cached components.

Changes inside an installed plugin directory normally hot-reload. Restart the
shell if a QML component remains cached:

```sh
omarchy restart shell
```

## License

[MIT](LICENSE) © 2026 Harshith Chennupati.

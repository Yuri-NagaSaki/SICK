# 猫脚本 · Catbash

Open-source **Linux server scripts** you run with one `curl | bash` — no installers, no daemons, zero leftover footprint.

**Website:** [https://catbash.net/](https://catbash.net/)  
**Language:** [English](README.md) · [中文](README_CN.md)

---

## What’s inside

| Tool | Role | One-liner | Docs |
|------|------|-----------|------|
| **Menu** | Pick SICK / DISK / NETS / CPUX, or run all | `curl -sL https://ba.sh/menu \| bash` | [catbash.sh](catbash.sh) |
| **SICK** | One-shot hardware inventory | `curl -sL https://ba.sh/sick \| bash` | [sick.html](https://catbash.net/sick.html) |
| **DISK** | Disk I/O benchmark, grading & workload fit | `curl -sL https://ba.sh/disck \| bash` | [disk.html](https://catbash.net/disk.html) |
| **NETS** | Public iperf3 throughput sampler | `curl -sL https://ba.sh/nets \| bash` | [nets.html](https://catbash.net/nets.html) |
| **CPUX** | Geekbench 5 / 6 / 7 CPU tests | `curl -sL https://ba.sh/cpux \| bash` | [cpux.html](https://catbash.net/cpux.html) |

### Previews

| SICK | DISK | NETS | CPUX |
|:----:|:----:|:----:|:----:|
| ![SICK preview](assets/preview/sick.webp) | ![DISK preview](assets/preview/disk.webp) | ![NETS preview](assets/preview/nets.webp) | ![CPUX preview](assets/preview/cpux.webp) |

_Sample output · demo data (recorded from the real scripts with mocked hardware, fio, iperf3 servers and Geekbench). Live replays: [catbash.net](https://catbash.net/)._

Same scripts on **catbash.net**:

| Short URL | Target |
|-----------|--------|
| https://ba.sh/menu · https://catbash.net/menu | [catbash.sh](catbash.sh) launcher |
| https://ba.sh/sick · https://catbash.net/sick | [hardware_info.sh](hardware_info.sh) |
| https://ba.sh/disck · https://catbash.net/disk | [disk.sh](disk.sh) |
| https://ba.sh/nets · https://catbash.net/nets | [nets/nets.sh](nets/nets.sh) |
| https://ba.sh/cpux · https://catbash.net/cpux | [cpux.sh](cpux.sh) |

---

## Quick start — launcher

Interactive menu (`1` = SICK, `2` = DISK, `3` = NETS, `4` = CPUX, `5` = all, `0` = exit):

```bash
curl -sL https://ba.sh/menu | bash
# curl -sL https://catbash.net/menu | bash
```

Skip the menu and pass options:

```bash
curl -sL https://ba.sh/menu | bash -s -- sick -cn
curl -sL https://ba.sh/menu | bash -s -- disk -cn
curl -sL https://ba.sh/menu | bash -s -- nets -r -t 5
curl -sL https://ba.sh/menu | bash -s -- nets -y --region eu
curl -sL https://ba.sh/menu | bash -s -- cpux all
```

Full check, yabs-style — SICK → DISK (quick) → NETS (reduced) → CPUX (Geekbench 6) in one scrollback:

```bash
curl -sL https://ba.sh/menu | bash -s -- all
curl -sL https://ba.sh/menu | bash -s -- all -cn
```

Through `curl | bash`, always use `bash -s -- <args>`. Without an interactive terminal (`ssh host '…'`, cron) the menu prints usage and exits instead of hanging.

---

## SICK — Server Info & Check Kit

One command → full hardware report: CPU, RAM (per-DIMM), disks/SMART, NVMe, RAID, NICs, GPU, motherboard. Colorized tables or JSON. English / Chinese.

```bash
# English
curl -sL https://ba.sh/sick | bash

# Chinese
curl -sL https://ba.sh/sick | bash -s -- -cn

# Auto-install missing tools
curl -sL https://ba.sh/sick | bash -s -- -y

# JSON only
curl -sL https://ba.sh/sick | bash -s -- --json
```

Use `sudo` for complete data (dmidecode, SMART, some sensors need root).

### Options

| Flag | Description |
|------|-------------|
| `-cn` / `--chinese` | Chinese output |
| `-us` / `--english` | English output (default) |
| `-j` / `--json` | JSON to stdout only |
| `-y` / `--yes` | Install missing tools without prompting |
| `--no-install` | Never install; use tools already present |
| `--no-color` / `--color` | Plain output / force colors (`NO_COLOR` honoured) |
| `--no-clear` | Do not clear the screen |
| `--cleanup` / `--keep-packages` | Remove the tools this run installed / keep them without asking |
| `-h` / `-v` | Help / version |

The report ends with a **Health** verdict — `✓ No problems found` or a list of problems (✗: SMART failure, bad sectors, degraded RAID, NVMe critical warnings, uncorrectable ECC…) and warnings (!: wear ≥ 80%, high temperatures, filesystems ≥ 90%…). JSON gets the same under `health`.

### Report coverage

System · CPU / platform · Memory · Disks / SMART · NVMe · RAID · Network · GPU · Motherboard

More: [https://catbash.net/sick.html](https://catbash.net/sick.html)

---

## DISK — Disk I/O Speed Kit

Auto-detects your **system disk** (`/`), **mounted data disks**, and **unmounted raw disks** (listed safely, never written to). Benchmarks with `O_DIRECT` **fio** (with zero-dependency **dd** fallback), grades each drive across **S–E** tiers and within its media class (NVMe / SATA·SAS SSD / HDD / Cloud VirtIO), flags anomalies (IOPS caps, slow `fsync`/no PLP, SLC cache cliffs), and recommends suitable workloads.

```bash
# Auto-detect (prompts to choose when multiple mounted disks exist)
curl -sL https://ba.sh/disck | bash

# Chinese report + grades + workload recommendations
curl -sL https://ba.sh/disck | bash -s -- -cn

# Quick pass on all mounted disks, auto-install & remove fio afterwards
curl -sL https://ba.sh/disck | bash -s -- -q -y --cleanup

# Deep pass (+60 s sustained write cliff check) on /data
curl -sL https://ba.sh/disck | bash -s -- --full --path /data

# Read-only storage inventory (zero writes)
curl -sL https://ba.sh/disck | bash -s -- -l

# Never install packages (uses dd fallback if fio is missing)
curl -sL https://ba.sh/disck | bash -s -- --no-install

# Structured JSON output (progress goes to stderr)
curl -sL https://ba.sh/disck | bash -s -- -y --json > disk.json
```

### Options

| Flag | Description |
|------|-------------|
| `-q` / `--quick` | Quick pass (~25 s/disk, lower write volume) |
| `--full` / `--sustained` | Deep pass: adds 64K mixed and 60 s sustained write cliff test |
| `--path <dir>` | Test a specific path/mountpoint (repeatable) |
| `--sys-only` / `--data-only` | System disk (`/`) only / mounted data disks only |
| `-a` / `--all` | Test all detected mounted disks without prompting |
| `-l` / `--list` | List detected system, data & unmounted disks and exit |
| `--engine fio\|dd` | Force `fio` or zero-dependency `dd` fallback |
| `--size <size>` / `-t <sec>` | Override test file size / per-subtest duration |
| `-cn` / `-us` | Chinese / English output (default: English) |
| `-j` / `--json` | JSON on stdout (progress on stderr) |
| `-y` / `--yes` | Auto-install `fio` and test all targets non-interactively |
| `--no-install` | Never install; falls back to `dd` if `fio` is missing |
| `--cleanup` / `--keep-packages` | Remove `fio` if installed this run / keep without asking |
| `--no-clear` / `--no-color` | Keep screen / plain output (`NO_COLOR` honoured) |

More: [https://catbash.net/disk.html](https://catbash.net/disk.html)

---

## NETS — Network Endpoint Throughput Sampler

Public **iperf3** send/recv against curated endpoints. IPv4 & IPv6. Summary includes **Mbps/Gbps** and **traffic used this run**.

### Supported regions

| Flag | Region | Coverage |
|------|--------|----------|
| `--region na` | North America | New York, Los Angeles, Kansas City, Montreal (4) |
| `--region eu` | Europe | UK, NL, DE, FR, AT, SE, DK, NO, LU, UA (13) |
| `--region apac` | Asia-Pacific | Tokyo, Singapore, Hong Kong, Sydney, Mumbai, Tashkent (6) |
| `global` (default) | All | 23 nodes · NA + EU + APAC |
| `-r` / `reduced` | Quick set | 8 nodes across the three regions |

```bash
# Full run
curl -sL https://ba.sh/nets | bash

# Reduced set, 5s per direction
curl -sL https://ba.sh/nets | bash -s -- -r -t 5

# Auto-install iperf3 if missing
curl -sL https://ba.sh/nets | bash -s -- -y -r

# Asia only, IPv4
curl -sL https://ba.sh/nets | bash -s -- --region apac -4

# List catalog
curl -sL https://ba.sh/nets | bash -s -- -l

# JSON results (progress goes to stderr)
curl -sL https://ba.sh/nets | bash -s -- -r --json > nets.json
```

**Deps:** only `iperf3` (catalog and results are parsed with awk — python3 is no longer needed). A missing iperf3 triggers a **Y/N install prompt** (or `-y` / `--no-install`). A live status line shows the test in progress; Ctrl-C prints a summary of what finished. Unreachable endpoints (timeouts / refusals / DNS failures) are skipped quickly instead of retried port by port.

### Options

| Flag | Description |
|------|-------------|
| `-r` / `--reduced` | Short endpoint list |
| `--region na\|eu\|apac\|global\|reduced` | Filter by region |
| `-4` / `-6` | IPv4 only / IPv6 only |
| `-t <sec>` | Duration per direction (default 10) |
| `-P <n>` | Parallel streams (default 4) |
| `--send-only` / `--recv-only` | One direction |
| `-j` / `--json` | JSON results on stdout |
| `-y` / `--yes` | Auto-install missing deps |
| `--no-install` | Never install; exit if deps missing |
| `--cleanup` / `--keep-packages` | Remove iperf3 afterwards if this run installed it / keep it without asking |
| `--no-clear` / `--no-color` | Keep screen / plain output (`NO_COLOR` honoured) |
| `-l` | List endpoints and exit |

Endpoint catalog: [nets/endpoints.md](nets/endpoints.md) · [nets/endpoints.json](nets/endpoints.json)  
More: [https://catbash.net/nets.html](https://catbash.net/nets.html)

> Public shared nodes are often busy. Numbers are comparative, not lab-grade capacity. Prefer `-r` or `--region` first — a full dual-stack run moves a lot of data.

---

## CPUX — CPU eXaminer

Sequential **Geekbench 5 / 6 / 7** CPU benchmarks. Terminal prints real **single-core** and **multi-core** scores (not blank columns). Progress spinner while each suite runs.

```bash
# Interactive (1=GB5, 2=GB6, 3=GB7, 4=all)
curl -sL https://ba.sh/cpux | bash

# Geekbench 6 only
curl -sL https://ba.sh/cpux | bash -s -- 6

# All three suites, one after another
curl -sL https://ba.sh/cpux | bash -s -- all

# Chinese UI
curl -sL https://ba.sh/cpux | bash -s -- all -cn

# JSON result
curl -sL https://ba.sh/cpux | bash -s -- 6 --json > gb6.json

# Scores missing? Re-fetch them for an existing result URL (no re-run)
curl -sL https://ba.sh/cpux | bash -s -- --fetch https://browser.geekbench.com/v6/cpu/123456
```

Needs outbound HTTPS (IPv4) to `cdn.geekbench.com` and `browser.geekbench.com`. Binaries are large; run on a host that can take full CPU load. Nothing is left behind: the downloaded Geekbench files are deleted when the run ends (the size is reported), and claim links are printed in the summary instead of being written to a file.

**How scores are obtained:** the Geekbench tryout CLI uploads but never prints scores. CPUX tries, in order: local CLI output (licensed builds) → the result page directly (plain and browser UA, IPv4) → the raw result JSON → `catbash.net/api/gb` (server-side fetch on Cloudflare, see `worker.js`) → `r.jina.ai` with cache bypass. Each number is paired with its own "Single-Core / Multi-Core Score" label, so the two can never be swapped. The whole chain keeps retrying for up to 5 minutes (`--fetch-timeout`, default 300 s) — new results can take a few minutes to appear on the Geekbench Browser; on failure CPUX prints a one-line `--fetch` retry command.

| Flag | Description |
|------|-------------|
| `5` / `6` / `7` / `all` | Pick versions (combine: `-5 -7`) |
| `-j` / `--json` | JSON on stdout |
| `--fetch URL…` | Only fetch scores of existing result URLs |
| `--fetch-timeout SEC` | Score fetch budget (default 300) |
| `-y` / `--yes` | Don't ask; continue past warnings |
| `-k` / `--keep` | Keep downloaded binaries (default: removed when the run ends) |
| `--no-clear` / `--no-color` | Keep screen / plain output |
| `-cn` / `-us` | Chinese / English UI |

Environment: `CPUX_GB5_VER` / `CPUX_GB6_VER` / `CPUX_GB7_VER` (pin builds), `CPUX_MIRROR` (custom download mirror), `CPUX_WORKDIR` (unpack dir), `CPUX_SCORE_API` / `CPUX_JINA` (set empty to disable a score source), `JINA_API_KEY`.

More: [https://catbash.net/cpux.html](https://catbash.net/cpux.html)

---

## Repository layout

```
.
├── catbash.sh           # Launcher menu
├── hardware_info.sh     # SICK
├── disk.sh              # DISK (fio / dd benchmark & grading)
├── cpux.sh              # CPUX (Geekbench 5/6/7)
├── index.html           # Hub site
├── sick.html            # SICK docs
├── disk.html            # DISK docs + interactive grade evaluator
├── nets.html            # NETS docs
├── cpux.html            # CPUX docs
├── nets/
│   ├── nets.sh
│   ├── endpoints.json
│   └── endpoints.md
├── assets/
│   ├── site.css · site.js  # site styles / language + theme toggles
│   ├── term.js          # terminal replay player for the demos
│   ├── demos/*.ansi     # recorded sample runs (regenerate: tools/demos/capture.sh)
│   └── preview/*.webp   # README previews
├── tests/run.sh         # offline parser tests (CI runs them under gawk + mawk)
├── tools/demos/         # demo recorder with mocked hardware / iperf3 / Geekbench
├── worker.js            # Cloudflare short links + /api/gb (CPUX score fallback)
└── wrangler.jsonc
```

---

## Support

- **USDT (TRC20):** `TT6Ly1NpWSeYubufPVRUp4dz8SMUCZzcE5`
- **Afdian:** [afdian.com/a/ellye](https://afdian.com/a/ellye)
- **Blog:** [catcat.blog](https://catcat.blog)

---

## License

[MIT](LICENSE) · © Yuri NagaSaki

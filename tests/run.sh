#!/usr/bin/env bash
#
# Offline regression tests for the parsers in cpux.sh, nets/nets.sh and
# worker.js. No network, no Geekbench, no iperf3 needed.
#
#   bash tests/run.sh            # all tests
#   AWK=mawk bash tests/run.sh   # force a specific awk (mawk has no {m,n})
#
# Geekbench changed its page? Save the new HTML under tests/fixtures/geekbench,
# add a line to GB_CASES with the expected scores, and make it pass.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FX="$ROOT/tests/fixtures"
pass=0; fail=0

check() { # name expected actual
  if [[ "$2" == "$3" ]]; then pass=$((pass + 1)); printf '  ok    %s\n' "$1"
  else fail=$((fail + 1)); printf '  FAIL  %s: expected [%s] got [%s]\n' "$1" "$2" "$3"; fi
}

# Load functions only (each script ends with `main "$@"`).
# shellcheck disable=SC1090  # sources the scripts under test by path
load() { source <(sed '$d' "$1") </dev/null; }

# Optional awk override: wrap the awk calls inside the parsers.
if [[ -n "${AWK:-}" ]]; then awk() { command "$AWK" "$@"; }; fi

echo "cpux.sh — Geekbench score parser"
(
  load "$ROOT/cpux.sh"
  GB_CASES=(
    "result_page.html|1047 3912"
    "jina_tables.md|1047 3912"
    "jina_cards.md|1047 3912"
    "jina_bold_commas.md|12345 98765"
    "cli_summary.txt|1047 3912"
    "cloudflare_challenge.html|- -"
    "label_variants.md|2345 11872"
    "gb7_jina.md|849 9109"
  )
  for c in "${GB_CASES[@]}"; do
    check "${c%%|*}" "${c#*|}" "$(parse_scores_file "$FX/geekbench/${c%%|*}")"
  done
  printf '{"ok":true,"single":1047,"multi":3912}' >"${TMPDIR:-/tmp}/cpux-api.$$"
  check "api json" "1047 3912" "$(parse_scores_api "${TMPDIR:-/tmp}/cpux-api.$$")"
  rm -f "${TMPDIR:-/tmp}/cpux-api.$$"
  exit $((fail > 0))
) || fail=$((fail + 1))

echo "nets.sh — iperf3 result classifier"
(
  load "$ROOT/nets/nets.sh"
  for c in "ok.json|ok|21367.39|2676490240" "busy.json|busy||0" "refused.json|refused||0" \
           "dns.json|dns||0" "timeout.json|timeout||0" "no_ipv6.json|noaf||0"; do
    f="${c%%|*}"
    check "$f" "${c#*|}" "$(parse_iperf 1 <"$FX/iperf3/$f")"
  done
  check "unknown option" "fail||0" "$(printf 'iperf3: unrecognized option --connect-timeout\n' | parse_iperf 1)"
  check "killed by timeout" "timeout||0" "$(printf '{\n' | parse_iperf 124)"
  exit $((fail > 0))
) || fail=$((fail + 1))

echo "nets.sh — endpoint catalog parser"
(
  load "$ROOT/nets/nets.sh"
  total=$(grep -c '"id":' "$ROOT/nets/endpoints.json")
  check "global = every endpoint" "$total" "$(endpoints_tsv "$ROOT/nets/endpoints.json" global | wc -l | tr -d ' ')"
  reduced=$(awk '/"reduced_ids"/,/]/' "$ROOT/nets/endpoints.json" | grep -c '"')
  check "reduced = reduced_ids" "$((reduced - 1))" "$(endpoints_tsv "$ROOT/nets/endpoints.json" reduced | wc -l | tr -d ' ')"
  check "regions add up" "$total" "$(for r in na eu apac; do endpoints_tsv "$ROOT/nets/endpoints.json" $r; done | wc -l | tr -d ' ')"
  check "row shape" "9" "$(endpoints_tsv "$ROOT/nets/endpoints.json" global | awk -F'\t' '{print NF}' | sort -u)"
  embedded="$(mktemp)"; write_embedded_endpoints "$embedded"
  check "embedded catalog == endpoints.json" "same" "$(cmp -s "$embedded" "$ROOT/nets/endpoints.json" && echo same || echo differs)"
  rm -f "$embedded"
  min='{"endpoints":[{"id":"a","provider":"P\"q","city":"X, Y","region":"eu","host":"h","port_range":[1,3],"speed":"1G","stack":"IPv4"},{"id":"b","host":"h2","region":"eu","enabled":false}],"reduced_ids":["a"]}'
  check "minified + escapes + enabled:false" $'a\tP"q\tX, Y\teu\th\t1\t3\t1G\tIPv4' "$(endpoints_tsv <(printf '%s' "$min") eu)"
  exit $((fail > 0))
) || fail=$((fail + 1))

echo "disk.sh — fio & dd parsers"
(
  load "$ROOT/disk.sh"
  check "fio3 mix json" \
    "ok|715.83|174762.7|0.124|0.312|4294967296|306.78|74898.3|0.092|0.265|1840700269|0|0.000|0.000" \
    "$(parse_fio_json <"$FX/disk/fio3_nvme_mix.json")"
  check "fio3 sync fsync json" \
    "ok|0.00|0.0|0.000|0.000|0|81.92|20000.0|0.014|0.025|491520000|120000|0.036|0.085" \
    "$(parse_fio_json <"$FX/disk/fio3_sync_fsync.json")"
  check "fio2 legacy _us json" \
    "ok|532.48|130000.0|0.241|0.620|536870912|0.00|0.0|0.000|0.000|0|0|0.000|0.000" \
    "$(parse_fio_json <"$FX/disk/fio2_legacy.json")"
  check "fio broken json" \
    "fail|0|0|0|0|0|0|0|0|0|0|0|0|0" \
    "$(printf '{not json\n' | parse_fio_json)"
  check "fio bw log drop" \
    "ok|2975.0|420.0|415.0|85.9|80.2" \
    "$(parse_fio_bw_log <"$FX/disk/fio_bw_drop.txt")"
  check "fio bw log steady" \
    "ok|2510.0|2498.3|2490.0|0.5|0.4" \
    "$(parse_fio_bw_log <"$FX/disk/fio_bw_steady.txt")"
  check "dd gnu MB/s" "ok|434.89|536870912|1.2345" "$(parse_dd_output <"$FX/disk/dd_gnu_mb.txt")"
  check "dd gnu GB/s" "ok|2500.00|536870912|0.2147" "$(parse_dd_output <"$FX/disk/dd_gnu_gb.txt")"
  check "dd busybox"  "ok|214.75|536870912|2.5000" "$(parse_dd_output <"$FX/disk/dd_busybox.txt")"
  check "dd failed"   "fail|0|0|0"                 "$(printf 'dd: error\n' | parse_dd_output)"
  exit $((fail > 0))
) || fail=$((fail + 1))

echo "disk.sh — media classifier & grading engine"
(
  load "$ROOT/disk.sh"
  check "media nvme gen4" \
    "nvme|NVMe (PCIe 4.0 x4)|PCIe 4.0 x4" \
    "$(classify_media_fields nvme0n1 nvme 0 "SAMSUNG PM9A3" "" "/sys/devices/pci/nvme0" "16.0 GT/s PCIe" "4" "" "" bare-metal ext4)"
  check "media nvme raid1" \
    "raid_nvme|NVMe RAID1 (PCIe 4.0 x4)|PCIe 4.0 x4" \
    "$(classify_media_fields nvme0n1 nvme 0 "SAMSUNG PM9A3" "" "/sys/devices/pci/nvme0" "16.0 GT/s PCIe" "4" "" "raid1" bare-metal ext4)"
  check "media sata ssd" \
    "sata_ssd|SATA SSD (6.0 Gbps)|6.0 Gbps" \
    "$(classify_media_fields sda sata 0 "Samsung SSD 870 EVO" "ATA" "/sys/devices/ata1" "" "" "6.0 Gbps" "" bare-metal ext4)"
  check "media sata hdd" \
    "hdd|SATA HDD|" \
    "$(classify_media_fields sdb sata 1 "TOSHIBA MG07ACA14TE" "ATA" "/sys/devices/ata2" "" "" "" "" bare-metal xfs)"
  check "media qemu virtio (ignores rota=1)" \
    "cloud_virt|VirtIO / QEMU|" \
    "$(classify_media_fields sda "" 1 "QEMU HARDDISK" "QEMU" "/sys/devices/pci/virtio2/host1/block/sda" "" "" "" "" kvm ext4)"
  check "media container overlay" \
    "container|Container FS (overlay)|" \
    "$(classify_media_fields "" "" "" "" "" "" "" "" "" "" docker overlay)"

  # Grading & suitability
  check "grade enterprise nvme -> S" \
    "S|0|excellent|enterprise_nvme||rec|rec|rec|rec|rec" \
    "$(evaluate_disk_metrics nvme fio 1 3840755982336 4800 3100 0.04 0.09 300000 240000 260000 18000 0.12 -1 0)"
  check "grade consumer nvme low fsync -> A + low_sync_plp" \
    "A|0|good|nvme|low_sync_plp|ok|rec|rec|rec|rec" \
    "$(evaluate_disk_metrics nvme fio 1 1000204886016 3200 2200 0.07 0.18 140000 95000 80000 450 2.5 -1 0)"
  check "grade throttled nvme -> B below_par" \
    "B|0|below_par|sata_ssd||ok|rec|rec|rec|rec" \
    "$(evaluate_disk_metrics nvme fio 1 500107862016 550 480 0.35 0.90 25000 20000 18000 700 1.8 -1 0)"
  check "grade good sata ssd -> B good" \
    "B|0|good|sata_ssd||ok|rec|rec|rec|rec" \
    "$(evaluate_disk_metrics sata_ssd fio 1 1000204886016 540 505 0.18 0.45 72000 58000 45000 850 1.4 -1 0)"
  check "grade cloud iops-capped -> C + iops_capped" \
    "C|0|below_par|entry_ssd|iops_capped|no|ok|rec|rec|rec" \
    "$(evaluate_disk_metrics cloud_virt fio 1 107374182400 450 380 0.90 2.20 3000 3000 2900 400 3.0 -1 0)"
  check "grade healthy 7200rpm hdd -> D good, good for media/cold" \
    "D|0|good|hdd||no|no|ok|ok|rec" \
    "$(evaluate_disk_metrics hdd fio 1 14000519643136 210 185 8.5 22.0 190 165 160 65 16.0 -1 0)"
  check "grade 6T virtio storage hdd -> D normal" \
    "D|0|normal|hdd||no|no|ok|ok|rec" \
    "$(evaluate_disk_metrics cloud_virt fio 1 6442450944000 190 160 9.0 25.0 180 150 140 55 18.0 -1 0)"
  check "grade broken/severely poor -> E + severe_poor" \
    "E|0|poor|degraded|severe_poor|no|no|no|no|no" \
    "$(evaluate_disk_metrics sata_ssd fio 1 500107862016 28 19 42.0 180.0 60 40 45 15 90.0 -1 0)"
  check "grade sustained drop + buffered warning" \
    "A|0|good|nvme|buffered_io,sustained_drop|rec|rec|rec|ok|rec" \
    "$(evaluate_disk_metrics nvme fio 0 1000204886016 2600 1900 0.08 0.20 110000 85000 75000 2200 0.6 72.0 0)"
  check "grade dd fallback estimated" \
    "B|1|normal|sata_ssd|dd_fallback|ok|rec|rec|rec|rec" \
    "$(evaluate_disk_metrics cloud_virt dd 1 64424509440 480 410 0 0 0 0 0 320 3.1 -1 0)"
  exit $((fail > 0))
) || fail=$((fail + 1))

if command -v node >/dev/null 2>&1; then
  echo "worker.js — server-side parser (must agree with cpux.sh)"
  node --input-type=module -e '
    import fs from "node:fs";
    const { parseGeekbenchScores } = await import(process.argv[1]);
    const fx = process.argv[2];
    const cases = { "result_page.html": [1047, 3912], "jina_tables.md": [1047, 3912], "jina_cards.md": [1047, 3912],
                    "jina_bold_commas.md": [12345, 98765], "cli_summary.txt": [1047, 3912], "cloudflare_challenge.html": [null, null],
                    "label_variants.md": [2345, 11872], "gb7_jina.md": [849, 9109] };
    let bad = 0;
    for (const [f, [s, m]] of Object.entries(cases)) {
      const r = parseGeekbenchScores(fs.readFileSync(`${fx}/${f}`, "utf8"));
      const good = r.single === s && r.multi === m;
      if (!good) bad++;
      console.log(`  ${good ? "ok  " : "FAIL"}  ${f}${good ? "" : ` got ${JSON.stringify(r)}`}`);
    }
    process.exit(bad ? 1 : 0);
  ' "$ROOT/worker.js" "$FX/geekbench" || fail=$((fail + 1))
fi

echo
if ((fail > 0)); then echo "FAILED"; exit 1; fi
echo "all tests passed"

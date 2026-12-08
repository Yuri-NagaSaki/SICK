/* DISK interactive grade & workload evaluator — mirrors evaluate_disk_metrics() in disk.sh. */
(function () {
  "use strict";
  var box = document.getElementById("diskCalc");
  if (!box) return;

  var PRESETS = {
    ent_nvme:   { media: "nvme",       seqR: 4800, seqW: 3100, q32R: 300000, q32W: 240000, q1Lat: 0.04, syncI: 18000, sizeT: 3.5 },
    cons_nvme:  { media: "nvme",       seqR: 3200, seqW: 2100, q32R: 140000, q32W: 95000,  q1Lat: 0.08, syncI: 450,   sizeT: 1.0 },
    sata_ssd:   { media: "sata_ssd",   seqR: 540,  seqW: 505,  q32R: 72000,  q32W: 58000,  q1Lat: 0.18, syncI: 850,   sizeT: 1.0 },
    cloud_cap:  { media: "cloud_virt", seqR: 420,  seqW: 360,  q32R: 3000,   q32W: 3000,   q1Lat: 0.85, syncI: 400,   sizeT: 0.1 },
    hdd_6t:     { media: "hdd",        seqR: 210,  seqW: 185,  q32R: 190,    q32W: 165,    q1Lat: 8.5,  syncI: 65,    sizeT: 6.0 },
    degraded:   { media: "cloud_virt", seqR: 32,   seqW: 22,   q32R: 65,     q32W: 45,     q1Lat: 38.0, syncI: 18,    sizeT: 0.05 }
  };

  var I18N = {
    en: {
      grades: { S: "Flagship", A: "Fast", B: "Solid", C: "Modest", D: "Basic / HDD-class", E: "Poor / Bottlenecked" },
      cv: { excellent: "Excellent in class", good: "Good in class", normal: "Normal in class", below_par: "Below par for class", poor: "Poor for class" },
      inf: { enterprise_nvme: "Enterprise NVMe", nvme: "Mainstream NVMe", sata_ssd: "SATA SSD / Mid-tier Cloud SSD", entry_ssd: "Entry / Throttled SSD", hdd: "HDD / Basic Storage", degraded: "Severely Throttled / Degraded" },
      acts: "Acts like: ",
      suits: { db: "DB / WAL / etcd", os: "OS / Docker / VM", web: "Web / Apps", media: "Media / Backup", cold: "PT / Cold Storage" },
      warns: {
        low_sync_plp: "! Slow fsync commits — likely no Power Loss Protection (PLP) or network flush lag; cautious for heavy DB/etcd.",
        iops_capped: "! Likely IOPS-capped (cloud QoS ceiling: decent sequential throughput, flat 4K IOPS).",
        severe_poor: "✗ Severe bottleneck — check host I/O limits/contention (VPS) or SMART health with SICK (bare metal)."
      }
    },
    zh: {
      grades: { S: "旗舰级", A: "高性能", B: "主流良好", C: "入门可用", D: "基础 / 机械级", E: "性能异常 / 受限" },
      cv: { excellent: "同类优秀", good: "同类良好", normal: "同类正常", below_par: "同类偏低", poor: "同类偏差" },
      inf: { enterprise_nvme: "企业级 NVMe", nvme: "主流 NVMe", sata_ssd: "SATA SSD / 主流云 SSD", entry_ssd: "入门 / 限速云 SSD", hdd: "机械硬盘 / 基础盘", degraded: "严重受限 / 异常盘" },
      acts: "实测相当于：",
      suits: { db: "数据库 / WAL", os: "系统 / 容器 / 虚拟化", web: "Web / 应用", media: "大文件 / 影音备份", cold: "PT 做种 / 冷存储" },
      warns: {
        low_sync_plp: "! 同步刷盘 (fsync) 偏慢：疑似无掉电保护 (PLP) 或云盘刷盘延迟，慎跑重写入数据库 / etcd。",
        iops_capped: "! 疑似存在云盘 IOPS 限速 / QoS 封顶（顺序尚可但 4K 随机受限）。",
        severe_poor: "✗ 磁盘性能严重受限：VPS/云盘常见为宿主机限速或 I/O 争抢，物理机建议用 SICK 检查 SMART 健康度与坏道。"
      }
    }
  };

  function lang() { return (document.documentElement.lang || "en").slice(0, 2) === "zh" ? "zh" : "en"; }
  function num(id) { var v = parseFloat(document.getElementById(id).value); return isFinite(v) && v >= 0 ? v : 0; }

  function evaluate(m) {
    var mixEff = Math.min(m.q32R, m.q32W) * 1.15;
    var grade = "E";
    if (m.seqR >= 2800 && m.seqW >= 1800 && m.q32R >= 120000 && m.q32W >= 60000 && (m.q1Lat <= 0.15 || m.q1Lat === 0) && m.syncI >= 3000) grade = "S";
    else if (m.seqR >= 1200 && m.seqW >= 800 && m.q32R >= 40000 && m.q32W >= 25000 && (m.q1Lat <= 0.35 || m.q1Lat === 0) && (m.syncI >= 250 || m.syncI === 0)) grade = "A";
    else if (m.seqR >= 320 && m.seqW >= 200 && m.q32R >= 10000 && m.q32W >= 6000 && (m.q1Lat <= 0.85 || m.q1Lat === 0)) grade = "B";
    else if (m.seqR >= 120 && m.seqW >= 80 && m.q32R >= 1500 && (m.q1Lat <= 3.5 || m.q1Lat === 0)) grade = "C";
    else if (m.seqR >= 50 && m.seqW >= 40 && m.q32R >= 80 && (m.q1Lat <= 28.0 || m.q1Lat === 0)) grade = "D";

    var infMap = { S: "enterprise_nvme", A: "nvme", B: "sata_ssd", C: "entry_ssd", D: "hdd", E: "degraded" };
    var inferred = infMap[grade];

    var cv = "poor";
    if (m.media === "nvme") {
      cv = grade === "S" ? "excellent" : grade === "A" ? "good" : grade === "B" ? "below_par" : "poor";
    } else if (m.media === "sata_ssd") {
      cv = (grade === "S" || grade === "A") ? "excellent" : grade === "B" ? (m.seqR >= 420 && m.q32R >= 25000 ? "good" : "normal") : grade === "C" ? "below_par" : "poor";
    } else if (m.media === "hdd") {
      if (grade === "S" || grade === "A" || grade === "B" || grade === "C") cv = "excellent";
      else if (grade === "D") cv = (m.seqR >= 170 && m.seqW >= 140 && (m.q1Lat <= 14 || m.q1Lat === 0)) ? "good" : (m.seqR >= 90 && m.seqW >= 70 ? "normal" : "below_par");
    } else {
      cv = grade === "S" ? "excellent" : grade === "A" ? "good" : grade === "B" ? "normal" : grade === "C" ? "below_par" : (grade === "D" && m.sizeT >= 1.5 && m.seqR >= 130 && m.seqW >= 100 ? "normal" : "poor");
    }

    var warns = [];
    if (m.q32W >= 15000 && m.syncI > 0 && m.syncI < 600) warns.push("low_sync_plp");
    if (m.seqR >= 300 && m.q32R > 0 && m.q32R <= 6500 && m.q1Lat > 0 && m.q1Lat <= 2.0) warns.push("iops_capped");
    if (grade === "E") warns.push("severe_poor");

    var db = (mixEff >= 15000 && m.syncI >= 1000) ? "rec" : (mixEff >= 3000 && m.syncI >= 250 ? "ok" : "no");
    var os = (m.q1Lat > 0 && m.q1Lat <= 0.7 && m.q32R >= 10000 && m.seqR >= 250) ? "rec" : (m.q1Lat > 0 && m.q1Lat <= 3.0 && m.q32R >= 1500 && m.seqR >= 100 ? "ok" : "no");
    var web = (m.q1Lat > 0 && m.q1Lat <= 2.5 && m.seqR >= 150 && m.seqW >= 100) ? "rec" : (m.q1Lat > 0 && m.q1Lat <= 10.0 && m.seqR >= 80 && m.seqW >= 50 ? "ok" : "no");
    var media = (m.seqR >= 220 && m.seqW >= 160) ? "rec" : (m.seqR >= 90 && m.seqW >= 70 ? "ok" : "no");
    var cold = (m.seqR >= 80 && m.seqW >= 60) ? "rec" : (m.seqR >= 30 && m.seqW >= 15 ? "ok" : "no");

    return { grade: grade, cv: cv, inferred: inferred, warns: warns, suits: { db: db, os: os, web: web, media: media, cold: cold } };
  }

  function render() {
    var t = I18N[lang()];
    var m = {
      media: document.getElementById("dcMedia").value,
      seqR: num("dcSeqR"),
      seqW: num("dcSeqW"),
      q32R: num("dcQ32R"),
      q32W: num("dcQ32W"),
      q1Lat: num("dcQ1Lat"),
      syncI: num("dcSync"),
      sizeT: num("dcSizeT")
    };
    var r = evaluate(m);
    var gEl = document.getElementById("dcGrade");
    gEl.className = "grade g-" + r.grade.toLowerCase();
    gEl.textContent = r.grade;
    document.getElementById("dcVerdict").textContent = t.grades[r.grade] + " · " + t.cv[r.cv];
    document.getElementById("dcSub").textContent = m.media === "cloud_virt" ? (t.acts + t.inf[r.inferred]) : "";

    var sym = { rec: "✓", ok: "△", no: "✗" };
    var suitsEl = document.getElementById("dcSuits");
    suitsEl.innerHTML = ["db", "os", "web", "media", "cold"].map(function (k) {
      var st = r.suits[k];
      return '<span class="suit-pill is-' + st + '">' + sym[st] + " " + t.suits[k] + "</span>";
    }).join("");

    var wEl = document.getElementById("dcWarns");
    wEl.innerHTML = r.warns.map(function (w) { return "<div>" + t.warns[w] + "</div>"; }).join("");
  }

  var pBtns = box.querySelectorAll("[data-preset]");
  function applyPreset(name) {
    var p = PRESETS[name];
    if (!p) return;
    document.getElementById("dcMedia").value = p.media;
    document.getElementById("dcSeqR").value = p.seqR;
    document.getElementById("dcSeqW").value = p.seqW;
    document.getElementById("dcQ32R").value = p.q32R;
    document.getElementById("dcQ32W").value = p.q32W;
    document.getElementById("dcQ1Lat").value = p.q1Lat;
    document.getElementById("dcSync").value = p.syncI;
    document.getElementById("dcSizeT").value = p.sizeT;
    pBtns.forEach(function (b) { b.setAttribute("aria-pressed", String(b.getAttribute("data-preset") === name)); });
    render();
  }

  pBtns.forEach(function (b) {
    b.addEventListener("click", function () { applyPreset(b.getAttribute("data-preset")); });
  });
  box.querySelectorAll("input, select").forEach(function (el) {
    el.addEventListener("input", function () {
      pBtns.forEach(function (b) { b.setAttribute("aria-pressed", "false"); });
      render();
    });
  });
  document.addEventListener("catbash:lang", render);
  applyPreset("ent_nvme");
})();

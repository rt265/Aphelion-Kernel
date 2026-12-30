(() => {
    "use strict";

    const BUSYBOX = "/data/adb/ksu/bin/busybox";
    const SLIDER_MIN_MB = 512;
    const SLIDER_MAX_MB = 16384;

    const ALG_INFO = {
        "lzo": {
            title: "LZO",
            desc: "极低 CPU 开销，压缩率一般",
        },
        "lzo-rle": {
            title: "LZO-RLE",
            desc: "LZO 的游程编码优化版，速度很快",
        },
        "lz4": {
            title: "LZ4",
            desc: "高速低延迟，厂商 init 当前强制写入的算法",
        },
        "lz4hc": {
            title: "LZ4HC",
            desc: "LZ4 高压缩档，更省内存但 CPU 开销更高",
        },
        "lz4kd": {
            title: "LZ4KD",
            desc: "针对 4KB 页面调优的 LZ4，内核默认算法",
        },
        "lz4kdr": {
            title: "LZ4KDR 1.5",
            desc: "2KB 哈希表的 LZ4KD 改进版，压缩率与速度兼顾",
        },
        "zstd": {
            title: "ZSTD",
            desc: "压缩率最高、最省内存，但 CPU 开销较大",
        },
    };

    const state = {
        modDir: "/data/adb/modules/zram-manager",
        current: "",
        currentRaw: "",
        configured: "",
        configuredSizeMb: 0,
        available: [],
        selected: "",
        sizeMode: "auto", // "auto" | "custom"
        customSizeMb: 8192,
        selectedSizeMb: 0, // 0 = follow vendor default
        disksize: 0,
        vendorSizeBytes: 0,
        swapSizeKb: 0,
        swapUsedKb: 0,
        swapPrio: "",
        recomp: "",
        recompImmediate: "",
        zramExists: false,
        busy: false,
        loaded: false,
    };

    let confirmAction = null;
    let snackbarTimer = null;

    const $ = (id) => document.getElementById(id);

    function hasKsu() {
        return typeof ksu !== "undefined" && ksu !== null;
    }

    function algMeta(alg) {
        return ALG_INFO[alg] || { title: alg, desc: "可用的 ZRAM 压缩算法" };
    }

    function formatBytes(bytes) {
        if (!Number.isFinite(bytes) || bytes <= 0) {
            return "—";
        }
        const gb = bytes / (1024 * 1024 * 1024);
        if (gb >= 1) {
            return gb.toFixed(1) + " GB";
        }
        const mb = bytes / (1024 * 1024);
        return mb.toFixed(0) + " MB";
    }

    function formatSizeMb(mb) {
        if (!Number.isFinite(mb) || mb <= 0) {
            return "—";
        }
        if (mb >= 1024) {
            const gb = mb / 1024;
            return gb.toFixed(gb % 1 === 0 ? 0 : 1) + " GB";
        }
        return mb.toFixed(0) + " MB";
    }

    function formatKb(kb) {
        if (!Number.isFinite(kb) || kb <= 0) {
            return "0 MB";
        }
        if (kb >= 1024 * 1024) {
            return (kb / (1024 * 1024)).toFixed(1) + " GB";
        }
        if (kb >= 1024) {
            return (kb / 1024).toFixed(1) + " MB";
        }
        return kb.toFixed(0) + " KB";
    }

    function clampMb(mb) {
        const n = Math.round(mb / 256) * 256;
        return Math.min(SLIDER_MAX_MB, Math.max(SLIDER_MIN_MB, n));
    }

    function vendorDefaultBytes() {
        if (state.vendorSizeBytes > 0) {
            return state.vendorSizeBytes;
        }
        if (state.configuredSizeMb === 0 && state.disksize > 0) {
            return state.disksize;
        }
        return 0;
    }

    function desiredSizeBytes() {
        if (state.selectedSizeMb > 0) {
            return state.selectedSizeMb * 1048576;
        }
        return vendorDefaultBytes() || state.disksize;
    }

    function liveMatches() {
        if (!state.zramExists || !state.current) {
            return false;
        }
        if (state.selected !== state.current) {
            return false;
        }
        const desired = desiredSizeBytes();
        return desired === 0 || state.disksize === 0 || desired === state.disksize;
    }

    function configMatches() {
        return state.selected === state.configured &&
            Number(state.selectedSizeMb) === Number(state.configuredSizeMb);
    }

    function runtimeMatchesConfig() {
        if (!state.zramExists || !state.current) {
            return false;
        }
        if (state.current !== state.configured) {
            return false;
        }
        if (state.configuredSizeMb > 0) {
            return state.disksize === state.configuredSizeMb * 1048576;
        }
        const vendor = vendorDefaultBytes();
        return vendor === 0 || state.disksize === vendor;
    }

    function shellQuote(s) {
        return "'" + String(s).replace(/'/g, "'\\''") + "'";
    }

    function execSync(cmd) {
        if (!hasKsu() || typeof ksu.exec !== "function") {
            throw new Error("请在 KernelSU / BakaSU 管理器中打开此页面");
        }
        return ksu.exec(cmd) || "";
    }

    function runAsync(cmd, timeoutMs) {
        return new Promise((resolve, reject) => {
            if (!hasKsu() || typeof ksu.exec !== "function") {
                reject(new Error("KernelSU WebUI API 不可用"));
                return;
            }
            const cbName = "__zram_cb_" + Math.random().toString(36).slice(2);
            let settled = false;
            const finish = (result) => {
                if (settled) {
                    return;
                }
                settled = true;
                clearTimeout(timer);
                delete window[cbName];
                resolve(result);
            };
            const timer = setTimeout(() => {
                finish({ code: -2, stdout: "", stderr: "执行超时" });
            }, timeoutMs || 60000);
            window[cbName] = (code, stdout, stderr) => {
                finish({
                    code: Number(code),
                    stdout: stdout || "",
                    stderr: stderr || "",
                });
            };
            try {
                ksu.exec(cmd, "{}", cbName);
            } catch (e) {
                if (!settled) {
                    settled = true;
                    clearTimeout(timer);
                    delete window[cbName];
                }
                reject(e);
            }
        });
    }

    function parseKv(text) {
        const out = {};
        for (const line of text.split(/\r?\n/)) {
            const idx = line.indexOf("=");
            if (idx > 0) {
                out[line.slice(0, idx)] = line.slice(idx + 1);
            }
        }
        return out;
    }

    function showSnackbar(message) {
        const bar = $("snackbar");
        bar.textContent = message;
        bar.classList.add("show");
        clearTimeout(snackbarTimer);
        snackbarTimer = setTimeout(() => bar.classList.remove("show"), 3200);
    }

    function showError(message) {
        const banner = $("stateError");
        if (message) {
            banner.textContent = message;
            banner.hidden = false;
        } else {
            banner.hidden = true;
            banner.textContent = "";
        }
    }

    function showLog(text) {
        $("logOutput").textContent = text;
        $("logCard").hidden = false;
    }

    function openConfirm(title, body, action) {
        $("dialogTitle").textContent = title;
        $("dialogBody").textContent = body;
        confirmAction = action;
        $("dialogScrim").hidden = false;
    }

    function closeConfirm() {
        $("dialogScrim").hidden = true;
        confirmAction = null;
    }

    function initModuleDir() {
        try {
            if (hasKsu() && typeof ksu.moduleInfo === "function") {
                const info = JSON.parse(ksu.moduleInfo());
                if (info && info.moduleDir) {
                    state.modDir = info.moduleDir;
                }
            }
        } catch (e) {
            // keep default path
        }
    }

    async function loadState() {
        setRefreshing(true);
        try {
            const cmd = "ASH_STANDALONE=1 " + BUSYBOX + " sh " + shellQuote(state.modDir + "/state.sh");
            const raw = execSync(cmd);
            const kv = parseKv(raw);

            state.zramExists = kv.ZRAM_EXISTS === "1";
            state.currentRaw = kv.CURRENT_RAW || "";
            state.current = kv.CURRENT || "";
            state.configured = kv.CONFIGURED || "lz4kd";
            state.configuredSizeMb = parseInt(kv.CONFIGURED_SIZE_MB || "0", 10) || 0;
            state.vendorSizeBytes = parseInt(kv.VENDOR_SIZE_BYTES || "0", 10) || 0;
            state.available = (kv.AVAILABLE || "")
                .split(/\s+/)
                .map((s) => s.trim())
                .filter(Boolean);
            state.disksize = parseInt(kv.DISKSIZE || "0", 10) || 0;
            state.swapSizeKb = parseInt(kv.SWAP_SIZE_KB || "0", 10) || 0;
            state.swapUsedKb = parseInt(kv.SWAP_USED_KB || "0", 10) || 0;
            state.swapPrio = kv.SWAP_PRIORITY || "";
            state.recomp = (kv.RECOMP || "").trim();
            state.recompImmediate = (kv.RECOMP_IMMEDIATE || "").trim();

            if (state.available.length === 0 && state.current) {
                state.available = [state.current];
            }

            if (state.configured && state.available.includes(state.configured)) {
                state.selected = state.configured;
            } else if (state.current && state.available.includes(state.current)) {
                state.selected = state.current;
            } else {
                state.selected = state.available[0] || "";
            }

            if (state.configuredSizeMb > 0) {
                state.sizeMode = "custom";
                state.customSizeMb = state.configuredSizeMb;
                state.selectedSizeMb = state.configuredSizeMb;
            } else {
                state.sizeMode = "auto";
                state.selectedSizeMb = 0;
                const baseMb = Math.round((vendorDefaultBytes() || 8 * 1024 * 1024 * 1024) / 1048576);
                state.customSizeMb = clampMb(baseMb);
            }

            state.loaded = true;
            showError("");
            render();
        } catch (e) {
            state.loaded = false;
            showError("读取状态失败：" + (e && e.message ? e.message : String(e)));
            render();
        } finally {
            setRefreshing(false);
        }
    }

    function setRefreshing(busy) {
        $("refreshBtn").classList.toggle("spinning", Boolean(busy));
    }

    function setBusy(busy) {
        state.busy = Boolean(busy);
        render();
    }

    function render() {
        renderHero();
        renderSize();
        renderAlgorithms();
        renderAdvanced();
        renderApplyButton();
    }

    function renderHero() {
        const chip = $("statusChip");
        const currentTitle = state.current ? algMeta(state.current).title : "—";
        $("currentAlg").textContent = state.zramExists ? currentTitle : "未找到 zram0";
        $("currentDesc").textContent = state.current
            ? algMeta(state.current).desc
            : "未检测到可用的 zram0 设备";
        $("diskSize").textContent = formatBytes(state.disksize);
        $("swapUsed").textContent = state.swapSizeKb > 0
            ? formatKb(state.swapUsedKb) + " / " + formatKb(state.swapSizeKb)
            : "未启用";
        $("configuredAlg").textContent = state.configured ? algMeta(state.configured).title : "—";

        chip.classList.remove("chip-synced", "chip-pending", "chip-error");
        if (!state.loaded) {
            chip.textContent = "读取失败";
            chip.classList.add("chip-error");
        } else if (!state.zramExists) {
            chip.textContent = "无 zram0";
            chip.classList.add("chip-error");
        } else if (runtimeMatchesConfig()) {
            chip.textContent = "已同步";
            chip.classList.add("chip-synced");
        } else {
            chip.textContent = "重启后生效";
            chip.classList.add("chip-pending");
        }
    }

    function renderSize() {
        const currentLabel = state.disksize > 0 ? formatBytes(state.disksize) : "—";
        $("currentSizeLabel").textContent = "当前 " + currentLabel;

        const vendorBytes = vendorDefaultBytes();
        $("vendorSizeHint").textContent = vendorBytes > 0 ? formatBytes(vendorBytes) : "厂商默认";

        const isAuto = state.sizeMode === "auto";
        const autoInput = $("sizeModeAuto").querySelector("input");
        const customInput = $("sizeModeCustom").querySelector("input");
        $("sizeModeAuto").classList.toggle("selected", isAuto);
        $("sizeModeCustom").classList.toggle("selected", !isAuto);
        autoInput.checked = isAuto;
        customInput.checked = !isAuto;

        const panel = $("customSizePanel");
        panel.classList.toggle("disabled", isAuto);
        const slider = $("sizeSlider");
        slider.disabled = isAuto;
        const sliderValue = Math.min(SLIDER_MAX_MB, Math.max(SLIDER_MIN_MB, state.customSizeMb));
        slider.value = String(sliderValue);

        document.querySelectorAll(".preset-chip").forEach((btn) => {
            const mb = parseInt(btn.dataset.mb, 10);
            btn.disabled = isAuto;
            btn.classList.toggle("selected", !isAuto && mb === state.customSizeMb);
        });

        if (isAuto) {
            $("sizeValueLabel").textContent = vendorBytes > 0 ? formatBytes(vendorBytes) : "跟随系统";
            $("sizeSubLabel").textContent = "使用厂商 init 默认容量";
        } else {
            $("sizeValueLabel").textContent = formatSizeMb(state.customSizeMb);
            $("sizeSubLabel").textContent = state.customSizeMb + " MB";
        }
    }

    function renderAlgorithms() {
        const list = $("algList");
        list.textContent = "";

        if (!state.loaded) {
            return;
        }
        if (state.available.length === 0) {
            const empty = document.createElement("div");
            empty.className = "error-banner";
            empty.textContent = "当前内核没有可用的 ZRAM 压缩算法。";
            list.appendChild(empty);
            return;
        }

        for (const alg of state.available) {
            const meta = algMeta(alg);
            const selected = alg === state.selected;
            const isCurrent = alg === state.current;
            const isConfigured = alg === state.configured;

            const label = document.createElement("label");
            label.className = "alg-item" + (selected ? " selected" : "");
            label.setAttribute("role", "radio");
            label.setAttribute("aria-checked", selected ? "true" : "false");
            label.setAttribute("tabindex", selected ? "0" : "-1");

            const input = document.createElement("input");
            input.type = "radio";
            input.name = "zram-algorithm";
            input.value = alg;
            input.className = "alg-radio";
            input.checked = selected;
            input.addEventListener("change", () => {
                if (state.selected !== alg) {
                    state.selected = alg;
                    renderAlgorithms();
                    renderApplyButton();
                }
            });
            label.appendChild(input);

            const radio = document.createElement("span");
            radio.className = "radio-visual";
            radio.setAttribute("aria-hidden", "true");
            label.appendChild(radio);

            const main = document.createElement("span");
            main.className = "alg-main";

            const titleRow = document.createElement("span");
            titleRow.className = "alg-title-row";

            const name = document.createElement("span");
            name.className = "alg-name";
            name.textContent = meta.title;
            titleRow.appendChild(name);

            if (alg === "lz4kd") {
                const badge = document.createElement("span");
                badge.className = "badge";
                badge.textContent = "内核默认";
                titleRow.appendChild(badge);
            }
            if (alg === "lz4") {
                const badge = document.createElement("span");
                badge.className = "badge";
                badge.textContent = "厂商 init";
                titleRow.appendChild(badge);
            }
            if (isConfigured && !isCurrent) {
                const badge = document.createElement("span");
                badge.className = "badge";
                badge.textContent = "已配置";
                titleRow.appendChild(badge);
            }
            if (isCurrent) {
                const badge = document.createElement("span");
                badge.className = "badge badge-live";
                badge.textContent = "运行中";
                titleRow.appendChild(badge);
            }

            const desc = document.createElement("span");
            desc.className = "alg-desc";
            desc.textContent = meta.desc;

            main.appendChild(titleRow);
            main.appendChild(desc);
            label.appendChild(main);

            label.addEventListener("keydown", (ev) => {
                if (ev.key === " " || ev.key === "Enter") {
                    ev.preventDefault();
                    input.click();
                }
            });

            list.appendChild(label);
        }
    }

    function renderAdvanced() {
        const vendorBytes = vendorDefaultBytes();
        $("infoVendorSize").textContent = vendorBytes > 0 ? formatBytes(vendorBytes) : "未知（跟随当前容量）";
        $("infoAvailable").textContent = state.available.length
            ? state.available.join("  ·  ")
            : "—";
        $("infoRecomp").textContent = state.recomp || "—";
        $("infoRecompImmediate").textContent = state.recompImmediate !== ""
            ? state.recompImmediate + "（0..3）"
            : "—";
        $("infoPrio").textContent = state.swapPrio !== "" ? state.swapPrio : "—";
    }

    function renderApplyButton() {
        const btn = $("applyBtn");
        if (!state.loaded || !state.selected) {
            btn.disabled = true;
            btn.textContent = "请选择算法";
            return;
        }
        if (state.busy) {
            btn.disabled = true;
            btn.textContent = "应用中…";
            return;
        }
        if (liveMatches() && configMatches()) {
            btn.disabled = true;
            btn.textContent = "已生效";
            return;
        }
        btn.disabled = false;
        btn.textContent = liveMatches() ? "保存配置" : "应用并立即切换";
    }

    async function doApply(alg, sizeMb) {
        setBusy(true);
        const cmd = "ASH_STANDALONE=1 " + BUSYBOX + " sh " +
            shellQuote(state.modDir + "/apply.sh") + " " +
            shellQuote(alg) + " " + shellQuote(String(sizeMb));
        try {
            const res = await runAsync(cmd);
            const output = [res.stdout, res.stderr]
                .filter((s) => s && s.trim())
                .join("\n")
                .trim();
            showLog(output || "(无输出)");
            await loadState();
            if (res.code === 0) {
                showSnackbar("操作完成：" + algMeta(alg).title + " · " +
                    (sizeMb > 0 ? formatSizeMb(sizeMb) : "跟随系统"));
            } else {
                showSnackbar("操作失败（退出码 " + res.code + "）");
            }
        } catch (e) {
            showSnackbar("执行失败：" + (e && e.message ? e.message : String(e)));
        } finally {
            setBusy(false);
        }
    }

    function onApplyClick() {
        if (state.busy || !state.selected) {
            return;
        }
        const alg = state.selected;
        const sizeMb = state.selectedSizeMb;
        const algChanged = alg !== state.current;
        const desired = desiredSizeBytes();
        const sizeChanged = desired > 0 && state.disksize > 0 && desired !== state.disksize;

        if (algChanged || sizeChanged) {
            const parts = [];
            if (algChanged) {
                parts.push("压缩算法切换为 " + algMeta(alg).title);
            }
            if (sizeChanged) {
                parts.push("容量由 " + formatBytes(state.disksize) + " 调整为 " + formatBytes(desired));
            }
            const usedText = state.swapUsedKb > 0
                ? "（当前 swap 已用 " + formatKb(state.swapUsedKb) + "，会先换回内存）"
                : "";
            openConfirm(
                "立即应用设置？",
                "将" + parts.join("，") +
                    "。zram0 会短暂 swapoff、reset 并重建，然后重新启用 swap" + usedText +
                    "。该设置也会在下次开机时自动应用。",
                () => doApply(alg, sizeMb)
            );
        } else {
            doApply(alg, sizeMb);
        }
    }

    function bindEvents() {
        $("refreshBtn").addEventListener("click", () => {
            if (!state.busy) {
                loadState();
            }
        });
        $("applyBtn").addEventListener("click", onApplyClick);
        $("closeLogBtn").addEventListener("click", () => {
            $("logCard").hidden = true;
        });

        $("sizeModeAuto").querySelector("input").addEventListener("change", () => {
            state.sizeMode = "auto";
            state.selectedSizeMb = 0;
            renderSize();
            renderApplyButton();
        });
        $("sizeModeCustom").querySelector("input").addEventListener("change", () => {
            state.sizeMode = "custom";
            state.selectedSizeMb = state.customSizeMb;
            renderSize();
            renderApplyButton();
        });
        $("sizeSlider").addEventListener("input", (ev) => {
            const mb = parseInt(ev.target.value, 10) || SLIDER_MIN_MB;
            state.customSizeMb = mb;
            if (state.sizeMode === "custom") {
                state.selectedSizeMb = mb;
            }
            renderSize();
            renderApplyButton();
        });
        document.querySelectorAll(".preset-chip").forEach((btn) => {
            btn.addEventListener("click", () => {
                const mb = parseInt(btn.dataset.mb, 10);
                if (!Number.isFinite(mb)) {
                    return;
                }
                state.sizeMode = "custom";
                state.customSizeMb = mb;
                state.selectedSizeMb = mb;
                renderSize();
                renderApplyButton();
            });
        });

        $("dialogCancel").addEventListener("click", closeConfirm);
        $("dialogScrim").addEventListener("click", (ev) => {
            if (ev.target === $("dialogScrim")) {
                closeConfirm();
            }
        });
        $("dialogConfirm").addEventListener("click", () => {
            const action = confirmAction;
            closeConfirm();
            if (typeof action === "function") {
                action();
            }
        });
        document.addEventListener("keydown", (ev) => {
            if (ev.key === "Escape" && !$("dialogScrim").hidden) {
                closeConfirm();
            }
        });
    }

    function init() {
        initModuleDir();
        bindEvents();
        loadState();
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", init);
    } else {
        init();
    }
})();

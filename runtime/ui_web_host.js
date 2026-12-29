// Grace Native UI Browser Host Runtime (`--target web`)
// Zero dependencies, native CSS Flexbox/Grid + Shadow DOM WebView + HiDPI Canvas2D driven from WASM.
(function () {
  "use strict";

  const SANS = "'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif";
  const MONO = "'JetBrains Mono',ui-monospace,'SFMono-Regular',Menlo,Consolas,monospace";

  const K_BOX = 0, K_TEXT = 1, K_BUTTON = 2, K_SCROLL = 3, K_INPUT = 4, K_TEXTAREA = 5;
  const K_CHECKBOX = 6, K_SWITCH = 7, K_SLIDER = 8, K_PROGRESS = 9, K_IMAGE = 10;
  const K_CANVAS = 11, K_WEBVIEW = 12, K_DIVIDER = 13, K_LINK = 14;

  const td = new TextDecoder("utf-8");
  const te = new TextEncoder();

  const measureCanvas = document.createElement("canvas");
  const measureCtx = measureCanvas.getContext("2d");
  const measureCache = new Map();

  let wasm = null;
  let mem = null;
  let rootHost = null;
  let ssrActive = false;
  let ssrStateMap = Object.create(null);
  let rafId = 0;
  let lastTs = 0;
  let currentDark = 1;
  const nodes = new Map(); // uidKey ("hi:lo") -> record
  const timers = new Map(); // id -> { handle, repeating }

  // Pure CSS stylesheet engine (matches SSR 1:1 — zero inline `style="..."` attributes!)
  let uiStyleEl = null, uiSheet = null;
  let dynStyleEl = null, dynSheet = null;
  const cssClassMap = new Map(); // "base|hov|act|foc" -> "gwN"
  let nextCssId = 0;
  let nextDynId = 0;
  const freeDynSlots = [];

  function fmtPx(v) {
    if (!v || Math.abs(v) < 0.005) return "0";
    const r = Math.round(v * 100) / 100;
    return r === 0 ? "0" : (r + "px");
  }

  function ensureStyleSheets() {
    if (uiStyleEl) return;
    const head = document.head || document.documentElement || document.body;
    uiStyleEl = document.createElement("style");
    uiStyleEl.id = "grace-ui-css";
    uiStyleEl.textContent =
      ":root{--g-sans:" + SANS + ";--g-mono:" + MONO + "}" +
      "*,*::before,*::after{box-sizing:border-box}" +
      "html,body{margin:0;padding:0;min-height:100%;width:100%;overflow-x:clip;font-family:var(--g-sans);-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale}" +
      "#grace-root,.gn-root{position:relative;width:100%;min-height:100vh;display:flex;flex-direction:column}" +
      "button{appearance:none;-webkit-appearance:none;background:transparent;border:0;padding:0;margin:0;color:inherit;font:inherit;text-align:inherit;outline:none;user-select:none;-webkit-user-select:none}" +
      "input,textarea{appearance:none;-webkit-appearance:none;outline:none;resize:none;margin:0;font:inherit;color:inherit}" +
      "a{color:inherit;text-decoration:none;outline:none}" +
      "h1,h2,h3,p,code{margin:0;font-size:inherit;font-weight:inherit;font-family:inherit}" +
      ".gn-nosel{user-select:none;-webkit-user-select:none}" +
      ".gn-chk>svg{pointer-events:none;opacity:0}" +
      ".gn-chk[data-checked=\"1\"]>svg{opacity:1}" +
      ".gn-sw-knob{position:absolute;border-radius:9999px;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.32);pointer-events:none}" +
      ".gn-sl-track{position:absolute;left:8px;right:8px;top:50%;height:4px;margin-top:-2px;border-radius:9999px;pointer-events:none}" +
      ".gn-sl-fill{position:absolute;left:0;top:0;height:4px;border-radius:9999px;background:#6366f1}" +
      ".gn-sl-thumb{position:absolute;top:50%;margin-top:-8px;width:16px;height:16px;border-radius:9999px;background:#fff;border:1.5px solid #6366f1;box-shadow:0 1px 4px rgba(0,0,0,.28);pointer-events:none}" +
      ".gn-prog-fill{height:100%;border-radius:9999px;pointer-events:none}" +
      "::selection{background:#ff3b1f;color:#050505}";
    head.appendChild(uiStyleEl);
    uiSheet = uiStyleEl.sheet || null;

    dynStyleEl = document.createElement("style");
    dynStyleEl.id = "grace-dyn-css";
    head.appendChild(dynStyleEl);
    dynSheet = dynStyleEl.sheet || null;
  }

  function appendRule(sheet, styleEl, rule) {
    if (sheet && sheet.insertRule) {
      try { sheet.insertRule(rule, sheet.cssRules.length); return; } catch (_) {}
    }
    if (styleEl) styleEl.textContent += rule;
  }

  function internCssClass(base, hov, act, foc) {
    if (!base && !hov && !act && !foc) return "";
    const key = base + "|" + hov + "|" + act + "|" + foc;
    let cls = cssClassMap.get(key);
    if (cls) return cls;
    cls = "gw" + (nextCssId++);
    cssClassMap.set(key, cls);
    if (base) appendRule(uiSheet, uiStyleEl, "." + cls + "{" + base + "}");
    if (hov)  appendRule(uiSheet, uiStyleEl, "." + cls + ":hover{" + hov + "}");
    if (act)  appendRule(uiSheet, uiStyleEl, "." + cls + ":active{" + act + "}");
    if (foc)  appendRule(uiSheet, uiStyleEl, "." + cls + ":focus{" + foc + "}");
    return cls;
  }

  function allocDynSlot() {
    if (freeDynSlots.length > 0) return freeDynSlots.pop();
    const cls = "gd" + (nextDynId++);
    let rule = null;
    if (dynSheet && dynSheet.insertRule) {
      try {
        const idx = dynSheet.insertRule("." + cls + "{}", dynSheet.cssRules.length);
        rule = dynSheet.cssRules[idx] || null;
      } catch (_) {}
    }
    return { cls, rule, prev: "" };
  }

  function setDynCss(slot, el, cssText) {
    if (slot.prev === cssText) return;
    slot.prev = cssText;
    if (slot.rule && slot.rule.style) {
      slot.rule.style.cssText = cssText;
    } else if (el && el.style) {
      el.style.cssText = cssText;
    }
  }

  function freeDynSlot(slot) {
    if (!slot) return;
    if (slot.prev) {
      slot.prev = "";
      if (slot.rule && slot.rule.style) slot.rule.style.cssText = "";
    }
    freeDynSlots.push(slot);
  }

  function uidKey(lo, hi) { return hi + ":" + lo; }

  function rgbaCss(r, g, b, a) {
    if (a <= 0.001) return "transparent";
    const rr = Math.round(Math.max(0, Math.min(1, r)) * 255);
    const gg = Math.round(Math.max(0, Math.min(1, g)) * 255);
    const bb = Math.round(Math.max(0, Math.min(1, b)) * 255);
    if (a >= 0.999) {
      return "#" + ((1 << 24) | (rr << 16) | (gg << 8) | bb).toString(16).slice(1);
    }
    return "rgba(" + rr + "," + gg + "," + bb + "," + a.toFixed(3) + ")";
  }

  function readStr(ptr, len) {
    if (!len) return "";
    return td.decode(new Uint8Array(mem.buffer, ptr, len));
  }

  function passStr(str, fn) {
    const bytes = te.encode(str);
    const ptr = wasm.grace_web_alloc(bytes.length || 1);
    if (bytes.length) new Uint8Array(mem.buffer, ptr, bytes.length).set(bytes);
    try {
      return fn(ptr, bytes.length);
    } finally {
      wasm.grace_web_free(ptr);
    }
  }

  // Fallback text metrics for WASM layout calculations (Canvas / box_w / tests)
  function measureText(text, fontSize, weight, mono, letterSpacing, lineHeight, maxW) {
    const lhMul = lineHeight > 0 ? lineHeight : (fontSize >= 48 ? 1.04 : 1.35);
    if (!text) return [0, fontSize * lhMul];
    const lsKey = letterSpacing ? letterSpacing.toFixed(4) : "0";
    const lhKey = lhMul.toFixed(3);
    const cacheKey = weight + "|" + fontSize + "|" + mono + "|" + lsKey + "|" + lhKey + "|" + Math.round(maxW) + "|" + text;
    const hit = measureCache.get(cacheKey);
    if (hit) return hit;

    const fam = mono ? MONO : SANS;
    measureCtx.font = weight + " " + fontSize + "px " + fam;
    const lsPx = letterSpacing ? (letterSpacing * fontSize) : 0;
    const hasNativeLs = "letterSpacing" in measureCtx;
    if (hasNativeLs) measureCtx.letterSpacing = lsPx ? (lsPx.toFixed(3) + "px") : "0px";
    const measW = (str) => {
      const w = measureCtx.measureText(str).width;
      return (!hasNativeLs && lsPx && str.length > 0) ? Math.max(0, w + str.length * lsPx) : w;
    };

    const lineH = fontSize * lhMul;
    const rawLines = text.split("\n");
    const limitW = maxW + 0.01;
    let maxLineW = 0;
    let totalLines = 0;

    for (let li = 0; li < rawLines.length; li++) {
      const line = rawLines[li];
      if (!line) { totalLines++; continue; }
      const fullW = measW(line);
      if (maxW <= 0 || fullW <= limitW) {
        if (fullW > maxLineW) maxLineW = fullW;
        totalLines++;
        continue;
      }
      const words = line.split(" ");
      let cur = "";
      let curW = 0;
      const pushCharWrapped = (word) => {
        const chars = Array.from(word);
        let seg = "", segW = 0;
        for (let ci = 0; ci < chars.length; ci++) {
          const next = seg + chars[ci];
          const nw = measW(next);
          if (seg && nw > limitW) {
            if (segW > maxLineW) maxLineW = segW;
            totalLines++;
            seg = chars[ci];
            segW = measW(seg);
          } else {
            seg = next;
            segW = nw;
          }
        }
        cur = seg; curW = segW;
      };
      for (let wi = 0; wi < words.length; wi++) {
        const word = words[wi];
        const piece = cur ? (" " + word) : word;
        const nextLine = cur + piece;
        const nw = measW(nextLine);
        if (cur && nw > limitW) {
          if (curW > maxLineW) maxLineW = curW;
          totalLines++;
          const ww = measW(word);
          if (ww > limitW) pushCharWrapped(word);
          else { cur = word; curW = ww; }
        } else if (!cur && nw > limitW) {
          pushCharWrapped(word);
        } else {
          cur = nextLine; curW = nw;
        }
      }
      if (curW > maxLineW) maxLineW = curW;
      totalLines++;
    }

    if (hasNativeLs && lsPx) measureCtx.letterSpacing = "0px";
    const resW = (mono && totalLines === 1 && (maxW <= 0 || maxLineW + 2 < maxW))
      ? (maxLineW + 0.25) : (Math.ceil(maxLineW) + 1.0);
    const res = [resW, Math.max(1, totalLines) * lineH];
    if (measureCache.size > 4096) measureCache.clear();
    measureCache.set(cacheKey, res);
    return res;
  }

  // Shadow DOM WebView renderer (matches SSR Declarative Shadow DOM 1:1 — zero iframe flash!)
  function rewriteShadowCss(css) {
    return css
      .replace(/:root(?![a-zA-Z0-9_-])/g, ":host")
      .replace(/(^|[},;\s])(html|body)(?=[\s,{])/g, "$1.grace-wv-body");
  }

  function renderShadowWebView(rec, html, lo, hi) {
    const el = rec.el;
    const sr = rec.shadow || (el.shadowRoot || (el.attachShadow ? el.attachShadow({ mode: "open" }) : null));
    if (!sr) return false;
    rec.shadow = sr;

    const isFullPage = html.indexOf("data-grace-shadow") >= 0;
    let cssParts = isFullPage
      ? ":host{display:block;min-width:0;box-sizing:border-box;}"
      : ":host{display:block;overflow-y:auto;height:100%;min-height:0;box-sizing:border-box;}";
    const styleRe = /<style[^>]*>([\s\S]*?)<\/style>/gi;
    let sm;
    while ((sm = styleRe.exec(html)) !== null) {
      cssParts += rewriteShadowCss(sm[1]);
    }

    let bodyHtml = html;
    const bm = /<body[^>]*>([\s\S]*?)<\/body>/i.exec(html);
    if (bm) bodyHtml = bm[1];
    bodyHtml = bodyHtml.replace(/<script[\s\S]*?<\/script>/gi, "");

    sr.innerHTML = "<style>" + cssParts + "</style><div class=\"grace-wv-body\">" + bodyHtml + "</div>";

    // Wire code copy buttons inside ShadowRoot
    if (sr.querySelectorAll) {
      sr.querySelectorAll("pre").forEach((p) => {
        const c = p.querySelector("code");
        if (!c) return;
        const b = document.createElement("button");
        b.type = "button";
        b.className = "copy-btn";
        b.textContent = "copy";
        b.addEventListener("click", () => {
          const t = c.textContent || "";
          if (wasm && wasm.grace_web_webview_msg) {
            passStr("copy:" + t, (ptr, n) => wasm.grace_web_webview_msg(lo, hi, ptr, n));
          }
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(t).catch(() => {});
          }
          b.textContent = "copied";
          b.classList.add("ok");
          setTimeout(() => { b.textContent = "copy"; b.classList.remove("ok"); }, 1100);
        });
        p.appendChild(b);
      });
    }

    if (!rec.shadowBound) {
      rec.shadowBound = true;
      sr.addEventListener("click", (e) => {
        if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) return;
        const a = e.target && e.target.closest ? e.target.closest("a") : null;
        if (!a) return;
        const h = a.getAttribute("href") || "";
        if (!h) return;
        if (h.startsWith("#")) {
          e.preventDefault();
          const id = h.slice(1);
          if (!id) {
            if (isFullPage) window.scrollTo({ top: 0, behavior: "smooth" });
            else el.scrollTo({ top: 0, behavior: "smooth" });
            return;
          }
          let t = sr.getElementById ? sr.getElementById(id) : null;
          if (!t && sr.getElementById) {
            try { t = sr.getElementById(decodeURIComponent(id)); } catch (_) {}
          }
          if (t && t.scrollIntoView) t.scrollIntoView({ behavior: "smooth", block: "start" });
          return;
        }
        if (h.startsWith("http://") || h.startsWith("https://")) {
          e.preventDefault();
          if (wasm && wasm.grace_web_webview_msg) {
            passStr("open:" + h, (ptr, n) => wasm.grace_web_webview_msg(lo, hi, ptr, n));
          }
          return;
        }
        e.preventDefault();
        if (wasm && wasm.grace_web_webview_msg) {
          passStr("nav:" + h, (ptr, n) => wasm.grace_web_webview_msg(lo, hi, ptr, n));
        }
      });
    }
    return true;
  }

  function injectWebViewBridge(html, lo, hi) {
    const key = uidKey(lo, hi);
    const bridge = "<script>(function(){const k=" + JSON.stringify(key) +
      ";window.grace={postMessage:function(m){window.parent.postMessage({__grace_wv:k,msg:String(m)},'*');}};" +
      "document.addEventListener('click',function(e){" +
      "if(e.defaultPrevented||e.metaKey||e.ctrlKey||e.shiftKey||e.altKey||e.button!==0)return;" +
      "var a=e.target&&e.target.closest?e.target.closest('a[href^=\"#\"]'):null;" +
      "if(!a)return;var h=a.getAttribute('href')||'';e.preventDefault();" +
      "var id=h.slice(1);if(!id){window.scrollTo({top:0,behavior:'smooth'});return;}" +
      "var t=document.getElementById(id);if(!t){try{t=document.getElementById(decodeURIComponent(id));}catch(_){}}" +
      "if(t&&t.scrollIntoView)t.scrollIntoView({behavior:'smooth',block:'start'});" +
      "});})();<\/script>";
    const hiIdx = html.toLowerCase().indexOf("</head>");
    if (hiIdx >= 0) return html.slice(0, hiIdx) + bridge + html.slice(hiIdx);
    return bridge + html;
  }

  function drawRoundedRectPath(ctx, x, y, w, h, r) {
    const rr = Math.max(0, Math.min(r, w * 0.5, h * 0.5));
    ctx.beginPath();
    if (ctx.roundRect) {
      ctx.roundRect(x, y, w, h, rr);
    } else {
      ctx.moveTo(x + rr, y);
      ctx.arcTo(x + w, y, x + w, y + h, rr);
      ctx.arcTo(x + w, y + h, x, y + h, rr);
      ctx.arcTo(x, y + h, x, y, rr);
      ctx.arcTo(x, y, x + w, y, rr);
      ctx.closePath();
    }
  }

  function paintCanvas(canvas, w, h, cmds) {
    const dpr = window.devicePixelRatio || 1;
    const cssW = canvas.clientWidth > 1 ? canvas.clientWidth : (w > 1 ? w : 600);
    const cssH = canvas.clientHeight > 1 ? canvas.clientHeight : (h > 1 ? h : 200);
    const srcW = w > 1 ? w : cssW;
    const srcH = h > 1 ? h : cssH;
    const pw = Math.max(1, Math.round(cssW * dpr));
    const ph = Math.max(1, Math.round(cssH * dpr));
    if (canvas.width !== pw || canvas.height !== ph) {
      canvas.width = pw;
      canvas.height = ph;
    }
    const ctx = canvas.getContext("2d");
    const sx = (cssW / srcW) * dpr;
    const sy = (cssH / srcH) * dpr;
    ctx.setTransform(sx, 0, 0, sy, 0, 0);
    ctx.clearRect(0, 0, srcW, srcH);

    for (let i = 0; i < cmds.length; i++) {
      const c = cmds[i];
      switch (c.op) {
        case 0:
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fillRect(0, 0, srcW, srcH);
          break;
        case 1:
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fillRect(c.a, c.b, c.c, c.d);
          break;
        case 2:
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.e;
          ctx.strokeRect(c.a, c.b, c.c, c.d);
          break;
        case 3:
          drawRoundedRectPath(ctx, c.a, c.b, c.c, c.d, c.e);
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fill();
          break;
        case 4:
          drawRoundedRectPath(ctx, c.a, c.b, c.c, c.d, c.e);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.f;
          ctx.stroke();
          break;
        case 5:
          ctx.beginPath();
          ctx.arc(c.a, c.b, Math.max(0, c.c), 0, Math.PI * 2);
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fill();
          break;
        case 6:
          ctx.beginPath();
          ctx.arc(c.a, c.b, Math.max(0, c.c), 0, Math.PI * 2);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.d;
          ctx.stroke();
          break;
        case 7:
          ctx.beginPath();
          ctx.moveTo(c.a, c.b);
          ctx.lineTo(c.c, c.d);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.e;
          ctx.stroke();
          break;
        case 8: {
          const rad = (c.f - 90) * Math.PI / 180;
          const dx = Math.cos(rad), dy = Math.sin(rad);
          const cx = c.a + c.c * 0.5, cy = c.b + c.d * 0.5;
          const half = (Math.abs(dx) * c.c + Math.abs(dy) * c.d) * 0.5;
          const g = ctx.createLinearGradient(cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half);
          g.addColorStop(0, rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]));
          g.addColorStop(1, rgbaCss(c.c2[0], c.c2[1], c.c2[2], c.c2[3]));
          drawRoundedRectPath(ctx, c.a, c.b, c.c, c.d, c.e);
          ctx.fillStyle = g;
          ctx.fill();
          break;
        }
        case 9: {
          const tFlags = Math.round(c.d || 0);
          const isMono = (tFlags & 1) !== 0;
          const isRight = (tFlags & 2) !== 0;
          const wgt = isMono ? (isRight ? "700 " : "600 ") : "500 ";
          ctx.font = wgt + c.c + "px " + (isMono ? MONO : SANS);
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.textBaseline = "top";
          ctx.textAlign = isRight ? "right" : "left";
          ctx.fillText(c.text || "", c.a, c.b);
          ctx.textAlign = "left";
          break;
        }
        case 10: ctx.beginPath(); break;
        case 11: ctx.moveTo(c.a, c.b); break;
        case 12: ctx.lineTo(c.a, c.b); break;
        case 13: ctx.closePath(); break;
        case 14:
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fill();
          break;
        case 15:
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.a;
          ctx.lineJoin = "round";
          ctx.lineCap = "round";
          ctx.stroke();
          break;
        case 16: ctx.save(); break;
        case 17: ctx.restore(); break;
        case 18: ctx.translate(c.a, c.b); break;
        case 19: ctx.scale(c.a, c.b); break;
        case 20: ctx.rotate(c.a); break;
      }
    }
  }

  let canvasRO = null;
  function observeCanvas(el, lo, hi) {
    if (typeof ResizeObserver === "undefined") return;
    if (!canvasRO) {
      canvasRO = new ResizeObserver((entries) => {
        if (!wasm || !wasm.grace_web_canvas_resize) return;
        for (let i = 0; i < entries.length; i++) {
          const e = entries[i];
          const t = e.target;
          const r = e.contentRect;
          if (t && t._graceUid && r.width > 1 && r.height > 1) {
            wasm.grace_web_canvas_resize(t._graceUid[0], t._graceUid[1], r.width, r.height);
          }
        }
      });
    }
    el._graceUid = [lo, hi];
    canvasRO.observe(el);
  }

  function createDomRecord(lo, hi, kind, tag, isIframeWv) {
    const domTag = (kind === K_WEBVIEW) ? (isIframeWv ? "iframe" : "div") : (tag || "div");
    const el = document.createElement(domTag);
    const rec = {
      lo, hi, kind, domTag, el, seenGen: 0,
      htmlKey: null, urlKey: null, prevCls: "", extraCls: "",
      hasClick: false, hasHover: false, clickBound: false, hoverBound: false,
      subSlots: null, shadow: null, shadowBound: false
    };

    if (kind === K_BUTTON) {
      el.type = "button";
    } else if (kind === K_INPUT) {
      el.dataset.graceNativeInput = "1";
      el.addEventListener("input", () => {
        passStr(el.value, (p, n) => wasm.grace_web_input(lo, hi, p, n));
      });
      el.addEventListener("keydown", (e) => {
        if (e.key === "Enter") {
          e.preventDefault();
          wasm.grace_web_submit(lo, hi);
        }
      });
      el.addEventListener("focus", () => wasm.grace_web_focus(lo, hi, 1));
      el.addEventListener("blur", () => wasm.grace_web_focus(lo, hi, 0));
    } else if (kind === K_TEXTAREA) {
      el.dataset.graceNativeInput = "1";
      el.addEventListener("input", () => {
        passStr(el.value, (p, n) => wasm.grace_web_input(lo, hi, p, n));
      });
      el.addEventListener("focus", () => wasm.grace_web_focus(lo, hi, 1));
      el.addEventListener("blur", () => wasm.grace_web_focus(lo, hi, 0));
    } else if (kind === K_SCROLL) {
      el.addEventListener("scroll", () => {
        wasm.grace_web_scroll(lo, hi, el.scrollLeft, el.scrollTop);
      }, { passive: true });
    } else if (kind === K_SWITCH) {
      rec.extraCls = "gn-nosel";
      el.setAttribute("role", "switch");
      const kSlot = allocDynSlot();
      const knob = document.createElement("div");
      knob.className = "gn-sw-knob " + kSlot.cls;
      el.appendChild(knob);
      rec.knob = knob; rec.knobSlot = kSlot;
      rec.subSlots = [kSlot];
    } else if (kind === K_CHECKBOX) {
      rec.extraCls = "gn-chk gn-nosel";
      el.setAttribute("role", "checkbox");
      el.innerHTML = "<svg width='12' height='12' viewBox='0 0 12 12' fill='none'><path d='M2.2 6.3L4.8 8.8L9.8 3.2' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'/></svg>";
    } else if (kind === K_SLIDER) {
      rec.extraCls = "gn-nosel";
      el.setAttribute("role", "slider");
      const trSlot = allocDynSlot();
      const fiSlot = allocDynSlot();
      const thSlot = allocDynSlot();
      const track = document.createElement("div");
      track.className = "gn-sl-track " + trSlot.cls;
      const fill = document.createElement("div");
      fill.className = "gn-sl-fill " + fiSlot.cls;
      track.appendChild(fill);
      const thumb = document.createElement("div");
      thumb.className = "gn-sl-thumb " + thSlot.cls;
      el.appendChild(track);
      el.appendChild(thumb);
      rec.track = track; rec.trackSlot = trSlot;
      rec.fill = fill; rec.fillSlot = fiSlot;
      rec.thumb = thumb; rec.thumbSlot = thSlot;
      rec.subSlots = [trSlot, fiSlot, thSlot];

      let dragging = false;
      const sendSlide = (e) => {
        if (!wasm || !wasm.grace_web_slide_uid) return;
        const r = el.getBoundingClientRect();
        const span = Math.max(1, r.width - 16);
        const t = Math.max(0, Math.min(1, (e.clientX - r.left - 8) / span));
        wasm.grace_web_slide_uid(lo, hi, t);
      };
      el.addEventListener("pointerdown", (e) => {
        if (e.button !== 0) return;
        dragging = true;
        try { el.setPointerCapture(e.pointerId); } catch (_) {}
        sendSlide(e);
      });
      el.addEventListener("pointermove", (e) => {
        if (dragging) sendSlide(e);
      });
      const stopDrag = (e) => {
        if (!dragging) return;
        dragging = false;
        try { el.releasePointerCapture(e.pointerId); } catch (_) {}
      };
      el.addEventListener("pointerup", stopDrag);
      el.addEventListener("pointercancel", stopDrag);
    } else if (kind === K_PROGRESS) {
      el.setAttribute("role", "progressbar");
      const fiSlot = allocDynSlot();
      const fill = document.createElement("div");
      fill.className = "gn-prog-fill " + fiSlot.cls;
      el.appendChild(fill);
      rec.fill = fill; rec.fillSlot = fiSlot;
      rec.subSlots = [fiSlot];
    } else if (kind === K_CANVAS) {
      rec.extraCls = "gn-nosel";
      observeCanvas(el, lo, hi);
    } else if (kind === K_WEBVIEW && isIframeWv) {
      el.dataset.graceNativeWebview = "1";
      el.setAttribute("sandbox", "allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox");
    } else if (kind === K_DIVIDER) {
      el.setAttribute("role", "separator");
    }

    return rec;
  }

  function ensureInteractiveListeners(rec) {
    const el = rec.el;
    if (rec.hasClick && !rec.clickBound) {
      rec.clickBound = true;
      el.addEventListener("click", (e) => {
        if (rec.kind === K_LINK) {
          if (el.dataset.graceExternal === "1" || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) {
            return;
          }
          e.preventDefault();
        }
        e.stopPropagation();
        if (wasm && wasm.grace_web_click_uid) {
          wasm.grace_web_click_uid(rec.lo, rec.hi);
        }
      });
    }
    if (rec.hasHover && !rec.hoverBound) {
      rec.hoverBound = true;
      el.addEventListener("pointerenter", () => {
        if (wasm && wasm.grace_web_hover_uid) wasm.grace_web_hover_uid(rec.lo, rec.hi, 1);
      });
      el.addEventListener("pointerleave", () => {
        if (wasm && wasm.grace_web_hover_uid) wasm.grace_web_hover_uid(rec.lo, rec.hi, 0);
      });
    }
  }

  function flushBinary(ptr, len) {
    const dv = new DataView(mem.buffer, ptr, len);
    const bytes = new Uint8Array(mem.buffer, ptr, len);
    let off = 0;

    const u8 = () => bytes[off++];
    const u32 = () => { const v = dv.getUint32(off, true); off += 4; return v; };
    const f32 = () => { const v = dv.getFloat32(off, true); off += 4; return v; };
    const str = () => {
      const n = u32();
      if (!n) return "";
      const s = td.decode(bytes.subarray(off, off + n));
      off += n;
      return s;
    };

    const frameGen = u32();
    const rootLo = u32(), rootHi = u32();
    currentDark = u8();
    off += 3;

    // Seamless zero-shift atomic hydration: snapshot scroll offsets before replacing SSR DOM
    let savedWinY = 0;
    const savedScrolls = Object.create(null);
    if (ssrActive) {
      savedWinY = window.scrollY || 0;
      const trackIds = ["page", "docs-sidebar", "std-sidebar", "spec-sidebar", "doc-webview", "std-webview", "spec-webview"];
      for (let i = 0; i < trackIds.length; i++) {
        const sEl = rootHost.querySelector ? rootHost.querySelector("#" + trackIds[i]) : null;
        if (sEl && sEl.scrollTop > 0) savedScrolls[trackIds[i]] = sEl.scrollTop;
      }
      rootHost.innerHTML = "";
      rootHost.removeAttribute("data-grace-ssr");
      ssrActive = false;
    }

    const rootKey = uidKey(rootLo, rootHi);

    while (off < len) {
      const op = u8();
      if (op === 0) break;
      if (op !== 1) break;

      const lo = u32(), hi = u32();
      const plo = u32(), phi = u32();
      const childIdx = u32();
      const kind = u8();
      const flags = u8();

      const w = f32(), h = f32();
      const scrollX = f32(), scrollY = f32();
      const scrollGen = u32();
      const thumbVal = f32();
      const radius = f32();

      const cssBase = str();
      const cssHov  = str();
      const cssAct  = str();
      const cssFoc  = str();
      const tag     = str();
      const accent  = str();

      const id = str();
      const text = str();
      const value = str();
      const placeholder = str();
      const url = str();
      const html = str();
      const src = str();
      const ariaLabel = str();

      let linkHref = "", linkTarget = "";
      if (kind === K_LINK) {
        linkHref = str();
        linkTarget = str();
      }

      let canvasCmds = null;
      if (kind === K_CANVAS) {
        const cn = u32();
        canvasCmds = new Array(cn);
        for (let ci = 0; ci < cn; ci++) {
          const cop = u8();
          const a = f32(), b = f32(), c = f32(), d = f32(), e = f32(), f = f32();
          const c1 = [f32(), f32(), f32(), f32()];
          const c2 = [f32(), f32(), f32(), f32()];
          const ctext = str();
          canvasCmds[ci] = { op: cop, a, b, c, d, e, f, c1, c2, text: ctext };
        }
      }

      const disabled    = (flags & 1) !== 0;
      const checked     = (flags & 2) !== 0;
      const isPassword  = (flags & 4) !== 0;
      const hasClick    = (flags & 8) !== 0;
      const hasHover    = (flags & 16) !== 0;
      const linkExt     = (flags & 32) !== 0;
      const radiusFull  = (flags & 128) !== 0;

      // Use Shadow DOM for editorial / script-free HTML WebViews (matches SSR 1:1 with zero flash);
      // use <iframe> for external URLs or WebViews carrying custom app <script>.
      const useShadowWv = (kind === K_WEBVIEW) && !!html &&
        (html.indexOf("data-grace-shadow") >= 0 || html.toLowerCase().indexOf("<script") < 0);
      const isIframeWv = (kind === K_WEBVIEW) && !useShadowWv;
      const wantDomTag = (kind === K_WEBVIEW) ? (isIframeWv ? "iframe" : "div") : (tag || "div");

      const key = uidKey(lo, hi);
      let rec = nodes.get(key);
      if (!rec || rec.kind !== kind || rec.domTag !== wantDomTag) {
        if (rec) {
          if (rec.el.parentNode) rec.el.parentNode.removeChild(rec.el);
          if (rec.subSlots) {
            for (let si = 0; si < rec.subSlots.length; si++) freeDynSlot(rec.subSlots[si]);
          }
          if (canvasRO && rec.kind === K_CANVAS) {
            try { canvasRO.unobserve(rec.el); } catch (_) {}
          }
        }
        rec = createDomRecord(lo, hi, kind, tag, isIframeWv);
        nodes.set(key, rec);
      }
      rec.seenGen = frameGen;
      rec.hasClick = hasClick;
      rec.hasHover = hasHover;
      ensureInteractiveListeners(rec);

      const el = rec.el;
      if (id) el.id = id;
      if (ariaLabel) el.setAttribute("aria-label", ariaLabel);

      // Mount into parent DOM element in exact child order
      const isRoot = (plo === 0 && phi === 0) || key === rootKey;
      const parentRec = isRoot ? null : nodes.get(uidKey(plo, phi));
      const parentDom = isRoot ? rootHost : (parentRec ? parentRec.el : rootHost);

      if (el.parentNode !== parentDom || parentDom.children[childIdx] !== el) {
        const ref = parentDom.children[childIdx] || null;
        parentDom.insertBefore(el, ref);
      }

      // Apply single deduplicated CSS class (zero inline `style="..."`!)
      const gCls = internCssClass(cssBase, cssHov, cssAct, cssFoc);
      const cls = rec.extraCls ? (gCls ? rec.extraCls + " " + gCls : rec.extraCls) : gCls;
      if (rec.prevCls !== cls) {
        rec.prevCls = cls;
        el.className = cls;
      }

      // Kind-specific content & dynamic widget sub-parts
      if (kind === K_TEXT) {
        if (el.textContent !== text) el.textContent = text;
      } else if (kind === K_BUTTON) {
        el.disabled = disabled;
        if (text && el.childElementCount === 0) {
          if (el.textContent !== text) el.textContent = text;
        }
      } else if (kind === K_LINK) {
        const hrefVal = linkHref || "#";
        if (el.getAttribute("href") !== hrefVal) el.setAttribute("href", hrefVal);
        if (linkTarget) {
          el.setAttribute("target", linkTarget);
          if (linkTarget === "_blank") el.setAttribute("rel", "noopener noreferrer");
        } else {
          el.removeAttribute("target");
          el.removeAttribute("rel");
        }
        el.dataset.graceExternal = linkExt ? "1" : "0";
        if (text && el.childElementCount === 0) {
          if (el.textContent !== text) el.textContent = text;
        }
      } else if (kind === K_SCROLL) {
        if (rec.scrollGen !== scrollGen) {
          rec.scrollGen = scrollGen;
          el.scrollLeft = scrollX;
          el.scrollTop = scrollY;
        }
      } else if (kind === K_SWITCH) {
        const t = Math.max(0, Math.min(1, thumbVal));
        el.setAttribute("aria-checked", checked ? "true" : "false");
        const sh = h > 1 ? h : 24;
        const sw = w > 1 ? w : 44;
        const knobSz = Math.max(12, sh - 4);
        const kx = 2 + t * Math.max(0, sw - knobSz - 4);
        setDynCss(rec.knobSlot, rec.knob,
          "width:" + fmtPx(knobSz) + ";height:" + fmtPx(knobSz) +
          ";top:" + fmtPx((sh - knobSz) * 0.5) + ";left:" + fmtPx(kx));
      } else if (kind === K_CHECKBOX) {
        el.setAttribute("aria-checked", checked ? "true" : "false");
        el.dataset.checked = checked ? "1" : "0";
      } else if (kind === K_SLIDER) {
        const t = Math.max(0, Math.min(1, thumbVal));
        const fillCol = accent || "#6366f1";
        setDynCss(rec.trackSlot, rec.track, "background:" + (currentDark ? "#27272a" : "#e4e4e7"));
        setDynCss(rec.fillSlot, rec.fill, "background:" + fillCol + ";width:" + (t * 100).toFixed(2) + "%");
        setDynCss(rec.thumbSlot, rec.thumb,
          "border-color:" + fillCol + ";left:calc(8px + (100% - 16px) * " + t.toFixed(4) + " - 8px)");
      } else if (kind === K_PROGRESS) {
        const t = Math.max(0, Math.min(1, thumbVal));
        const fillCol = accent || "#6366f1";
        const radCss = radiusFull ? ";border-radius:9999px" : (radius > 0 ? ";border-radius:" + fmtPx(radius) : ";border-radius:0");
        setDynCss(rec.fillSlot, rec.fill, "background:" + fillCol + radCss + ";width:" + (t * 100).toFixed(2) + "%");
      } else if (kind === K_INPUT) {
        el.type = isPassword ? "password" : "text";
        el.disabled = disabled;
        el.placeholder = placeholder;
        if (el.value !== value) el.value = value;
      } else if (kind === K_TEXTAREA) {
        el.disabled = disabled;
        el.placeholder = placeholder;
        if (el.value !== value) el.value = value;
      } else if (kind === K_IMAGE) {
        if (src && el.getAttribute("src") !== src) el.src = src;
      } else if (kind === K_CANVAS) {
        if (canvasCmds) paintCanvas(el, w, h, canvasCmds);
      } else if (kind === K_WEBVIEW) {
        if (useShadowWv) {
          if (rec.htmlKey !== html) {
            rec.htmlKey = html;
            rec.urlKey = null;
            renderShadowWebView(rec, html, lo, hi);
          }
        } else if (html) {
          if (rec.htmlKey !== html) {
            rec.htmlKey = html;
            rec.urlKey = null;
            el.srcdoc = injectWebViewBridge(html, lo, hi);
          }
        } else if (url && rec.urlKey !== url) {
          rec.urlKey = url;
          rec.htmlKey = null;
          el.removeAttribute("srcdoc");
          el.src = url;
        }
      }
    }

    // Prune unmounted DOM nodes & recycle dynamic widget CSSOM slots
    for (const [k, rec] of nodes) {
      if (rec.seenGen !== frameGen) {
        if (rec.el.parentNode) rec.el.parentNode.removeChild(rec.el);
        if (rec.subSlots) {
          for (let si = 0; si < rec.subSlots.length; si++) freeDynSlot(rec.subSlots[si]);
        }
        if (canvasRO && rec.kind === K_CANVAS) {
          try { canvasRO.unobserve(rec.el); } catch (_) {}
        }
        nodes.delete(k);
      }
    }

    // Restore scroll offsets seamlessly after hydration
    if (savedWinY > 0 && window.scrollTo) {
      window.scrollTo(0, savedWinY);
    }
    for (const sid of Object.keys(savedScrolls)) {
      const liveEl = rootHost.querySelector ? rootHost.querySelector("#" + sid) : null;
      if (liveEl) liveEl.scrollTop = savedScrolls[sid];
    }
  }

  function scheduleFrame() {
    if (rafId) return;
    rafId = requestAnimationFrame((ts) => {
      rafId = 0;
      const dt = lastTs ? Math.min(50, Math.max(1, ts - lastTs)) : 16;
      lastTs = ts;
      if (wasm && wasm.grace_web_frame(dt)) {
        scheduleFrame();
      }
    });
  }

  function attachBrowserEvents() {
    window.addEventListener("resize", () => {
      if (wasm) wasm.grace_web_resize(window.innerWidth, window.innerHeight, window.devicePixelRatio || 1);
    });

    const syncPopstate = () => {
      if (!wasm || !wasm.grace_web_popstate) return;
      const loc = (window.location.pathname || "/") + (window.location.search || "") + (window.location.hash || "");
      passStr(loc, (p, n) => wasm.grace_web_popstate(p, n));
    };
    window.addEventListener("popstate", syncPopstate);
    window.addEventListener("hashchange", syncPopstate);

    const handleKey = (e, isDown) => {
      if (!wasm) return;
      const inInput = document.activeElement && document.activeElement.dataset && document.activeElement.dataset.graceNativeInput;
      const mods = (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0);
      if (inInput && !e.ctrlKey && !e.metaKey && e.key !== "Escape") return;
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "d") e.preventDefault();
      const k = e.key.length === 1 ? e.key.toLowerCase() : e.key;
      const txt = e.key.length === 1 ? e.key : "";
      passStr(k, (kp, kl) => passStr(txt, (tp, tl) => wasm.grace_web_key(kp, kl, tp, tl, mods, isDown ? 1 : 0)));
    };
    window.addEventListener("keydown", (e) => handleKey(e, true));
    window.addEventListener("keyup", (e) => handleKey(e, false));

    window.addEventListener("message", (e) => {
      if (!wasm || !e.data || !e.data.__grace_wv) return;
      const parts = String(e.data.__grace_wv).split(":");
      if (parts.length !== 2) return;
      const hi = parseInt(parts[0], 10) >>> 0;
      const lo = parseInt(parts[1], 10) >>> 0;
      passStr(String(e.data.msg ?? ""), (p, n) => wasm.grace_web_webview_msg(lo, hi, p, n));
    });

    const mq = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)");
    if (mq && mq.addEventListener) {
      mq.addEventListener("change", (e) => {
        if (wasm) wasm.grace_web_theme_changed(e.matches ? 1 : 0);
      });
    }
  }

  function makeImports() {
    const wasiBase = {
      fd_write(fd, iovsPtr, iovsLen, nwrittenPtr) {
        const dv = new DataView(mem.buffer);
        let written = 0, out = "";
        for (let i = 0; i < iovsLen; i++) {
          const ptr = dv.getUint32(iovsPtr + i * 8, true);
          const len = dv.getUint32(iovsPtr + i * 8 + 4, true);
          out += readStr(ptr, len);
          written += len;
        }
        if (out) {
          if (fd === 2) console.error(out.replace(/\n$/, ""));
          else console.log(out.replace(/\n$/, ""));
        }
        dv.setUint32(nwrittenPtr, written, true);
        return 0;
      },
      fd_close() { return 0; },
      fd_seek() { return 0; },
      fd_read() { return 0; },
      fd_prestat_get() { return 8; },
      fd_prestat_dir_name() { return 8; },
      fd_fdstat_get(fd, bufPtr) {
        if (fd > 2) return 8;
        const dv = new DataView(mem.buffer);
        dv.setUint8(bufPtr, 2);
        dv.setUint16(bufPtr + 2, 0, true);
        dv.setBigUint64(bufPtr + 8, 0n, true);
        dv.setBigUint64(bufPtr + 16, 0n, true);
        return 0;
      },
      clock_time_get(_id, _prec, outPtr) {
        const dv = new DataView(mem.buffer);
        dv.setBigUint64(outPtr, BigInt(Math.round(Date.now())) * 1000000n, true);
        return 0;
      },
      random_get(ptr, len) {
        crypto.getRandomValues(new Uint8Array(mem.buffer, ptr, len));
        return 0;
      },
      environ_sizes_get(cPtr, bPtr) {
        const dv = new DataView(mem.buffer);
        dv.setUint32(cPtr, 0, true); dv.setUint32(bPtr, 0, true); return 0;
      },
      environ_get() { return 0; },
      args_sizes_get(cPtr, bPtr) {
        const dv = new DataView(mem.buffer);
        dv.setUint32(cPtr, 0, true); dv.setUint32(bPtr, 0, true); return 0;
      },
      args_get() { return 0; },
      proc_exit(code) { if (code !== 0) console.error("Grace exited with code", code); }
    };
    const wasi = new Proxy(wasiBase, {
      get(target, prop) { return (prop in target) ? target[prop] : (() => 8); }
    });

    const grace_web = {
      init(wPtr, hPtr, dprPtr, darkPtr) {
        const dv = new DataView(mem.buffer);
        dv.setInt32(wPtr, window.innerWidth || 1080, true);
        dv.setInt32(hPtr, window.innerHeight || 720, true);
        dv.setFloat64(dprPtr, window.devicePixelRatio || 1, true);
        const dk = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? 1 : 0;
        dv.setInt32(darkPtr, dk, true);
        attachBrowserEvents();
      },
      flush(ptr, len) { flushBinary(ptr, len); },
      request_frame() { scheduleFrame(); },
      set_title(ptr, len) { document.title = readStr(ptr, len); },
      measure_text(ptr, len, fontSize, weight, mono, letterSpacing, lineHeight, maxW, outWPtr, outHPtr) {
        const [mw, mh] = measureText(readStr(ptr, len), fontSize, weight, mono, letterSpacing, lineHeight, maxW);
        const dv = new DataView(mem.buffer);
        dv.setFloat64(outWPtr, mw, true);
        dv.setFloat64(outHPtr, mh, true);
      },
      is_dark() {
        return (window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches) ? 1 : 0;
      },
      timer_set(id, ms, repeating) {
        const prev = timers.get(id);
        if (prev) {
          if (prev.repeating) clearInterval(prev.handle);
          else clearTimeout(prev.handle);
        }
        const delay = Math.max(1, ms);
        const fn = () => {
          if (!repeating) timers.delete(id);
          if (wasm) wasm.grace_web_timer(id);
        };
        const handle = repeating ? setInterval(fn, delay) : setTimeout(fn, delay);
        timers.set(id, { handle, repeating: !!repeating });
      },
      timer_cancel(id) {
        const prev = timers.get(id);
        if (!prev) return;
        if (prev.repeating) clearInterval(prev.handle);
        else clearTimeout(prev.handle);
        timers.delete(id);
      },
      webview_cmd(lo, hi, cmd, aPtr, aLen, bPtr, bLen) {
        const rec = nodes.get(uidKey(lo, hi));
        if (!rec || rec.kind !== K_WEBVIEW) return;
        const a = readStr(aPtr, aLen);
        void bPtr; void bLen;
        if (rec.domTag === "div") {
          if (cmd === 2) { rec.htmlKey = a; rec.urlKey = null; renderShadowWebView(rec, a, lo, hi); }
          return;
        }
        const iframe = rec.el;
        if (cmd === 1) { rec.urlKey = a; rec.htmlKey = null; iframe.removeAttribute("srcdoc"); iframe.src = a; }
        else if (cmd === 2) { rec.htmlKey = a; rec.urlKey = null; iframe.srcdoc = injectWebViewBridge(a, lo, hi); }
        else if (cmd === 3) { try { iframe.contentWindow && iframe.contentWindow.eval(a); } catch (e) { console.warn("WebView eval_js:", e); } }
        else if (cmd === 4) { try { iframe.contentWindow && iframe.contentWindow.history.back(); } catch (_) {} }
        else if (cmd === 5) { try { iframe.contentWindow && iframe.contentWindow.history.forward(); } catch (_) {} }
        else if (cmd === 6) { try { iframe.contentWindow && iframe.contentWindow.location.reload(); } catch (_) {} }
      },
      clipboard_set(ptr, len) {
        const txt = readStr(ptr, len);
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(txt).catch(() => {});
        }
      },
      open_url(ptr, len) {
        const u = readStr(ptr, len);
        if (u.startsWith("http://") || u.startsWith("https://")) {
          return window.open(u, "_blank", "noopener,noreferrer") ? 1 : 0;
        }
        window.location.assign(u);
        return 1;
      },
      get_location(bufPtr, cap) {
        const loc = (window.location.pathname || "/") + (window.location.search || "") + (window.location.hash || "");
        const bytes = te.encode(loc);
        const n = Math.min(bytes.length, Math.max(0, cap - 1));
        if (n > 0) new Uint8Array(mem.buffer, bufPtr, n).set(bytes.subarray(0, n));
        if (cap > 0) new Uint8Array(mem.buffer, bufPtr + n, 1)[0] = 0;
        return n;
      },
      history_push(ptr, len) {
        const url = readStr(ptr, len) || "/";
        const cur = (window.location.pathname || "/") + (window.location.search || "") + (window.location.hash || "");
        if (cur !== url && window.history && window.history.pushState) {
          window.history.pushState(null, "", url);
          if (window.scrollTo) window.scrollTo(0, 0);
        }
      },
      history_replace(ptr, len) {
        const url = readStr(ptr, len) || "/";
        if (window.history && window.history.replaceState) {
          window.history.replaceState(null, "", url);
        }
      },
      history_go(delta) {
        if (window.history && window.history.go) window.history.go(delta);
      },
      set_meta(nPtr, nLen, vPtr, vLen) {
        const name = readStr(nPtr, nLen);
        const val = readStr(vPtr, vLen);
        if (!name) return;
        let tag = document.head.querySelector('meta[name="' + name + '"]');
        if (!tag) {
          tag = document.createElement("meta");
          tag.setAttribute("name", name);
          document.head.appendChild(tag);
        }
        tag.setAttribute("content", val);
      },
      fetch(reqId, mPtr, mLen, uPtr, uLen, bPtr, bLen, cPtr, cLen) {
        const method = (readStr(mPtr, mLen) || "GET").toUpperCase();
        const url = readStr(uPtr, uLen) || "/";
        const body = readStr(bPtr, bLen);
        const ctype = readStr(cPtr, cLen);
        const headers = { "X-Grace-Rpc": "1" };
        if (ctype) headers["Content-Type"] = ctype;
        const init = { method, headers, credentials: "same-origin" };
        if (method !== "GET" && method !== "HEAD" && body.length > 0) init.body = body;
        Promise.resolve().then(() => fetch(url, init)).then(async (resp) => {
          const text = await resp.text();
          if (wasm && wasm.grace_web_fetch_done) {
            passStr(text, (p, n) => wasm.grace_web_fetch_done(reqId, resp.status | 0, p, n));
          }
        }).catch((err) => {
          const msg = (err && err.message) ? String(err.message) : "network error";
          if (wasm && wasm.grace_web_fetch_done) {
            passStr(msg, (p, n) => wasm.grace_web_fetch_done(reqId, 0, p, n));
          }
        });
      },
      get_ssr_data(kPtr, kLen, bufPtr, cap) {
        const key = readStr(kPtr, kLen);
        if (!key || !Object.prototype.hasOwnProperty.call(ssrStateMap, key)) return 0;
        const val = String(ssrStateMap[key] ?? "");
        const bytes = te.encode(val);
        if (!bufPtr || cap <= 0) return bytes.length;
        const n = Math.min(bytes.length, Math.max(0, cap - 1));
        if (n > 0) new Uint8Array(mem.buffer, bufPtr, n).set(bytes.subarray(0, n));
        new Uint8Array(mem.buffer, bufPtr + n, 1)[0] = 0;
        return n;
      },
      has_ssr_data(kPtr, kLen) {
        const key = readStr(kPtr, kLen);
        return (key && Object.prototype.hasOwnProperty.call(ssrStateMap, key)) ? 1 : 0;
      }
    };

    return { wasi_snapshot_preview1: wasi, grace_web };
  }

  window.__graceBootWeb = async function (opts) {
    ensureStyleSheets();
    rootHost = document.getElementById("grace-root") || document.body;
    ssrActive = rootHost.getAttribute("data-grace-ssr") === "1" || rootHost.childElementCount > 0;
    ssrStateMap = Object.create(null);
    const stateEl = document.getElementById("__grace-state");
    if (stateEl && stateEl.textContent) {
      try {
        const parsed = JSON.parse(stateEl.textContent);
        if (parsed && typeof parsed === "object") {
          for (const k of Object.keys(parsed)) ssrStateMap[k] = String(parsed[k] ?? "");
        }
      } catch (_) {}
    }
    if (rootHost.classList) rootHost.classList.add("gn-root");
    else rootHost.className = (rootHost.className ? rootHost.className + " " : "") + "gn-root";

    const imports = makeImports();
    let inst;
    if (opts.wasmBase64) {
      const bin = atob(opts.wasmBase64);
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      inst = (await WebAssembly.instantiate(bytes, imports)).instance;
    } else if (WebAssembly.instantiateStreaming) {
      try {
        inst = (await WebAssembly.instantiateStreaming(fetch(opts.wasmUrl), imports)).instance;
      } catch (_) {
        const resp = await fetch(opts.wasmUrl);
        inst = (await WebAssembly.instantiate(await resp.arrayBuffer(), imports)).instance;
      }
    } else {
      const resp = await fetch(opts.wasmUrl);
      inst = (await WebAssembly.instantiate(await resp.arrayBuffer(), imports)).instance;
    }

    wasm = inst.exports;
    mem = wasm.memory;
    if (wasm._initialize) wasm._initialize();
    wasm.grace_web_start();
    window.__graceWeb = { wasm, nodes };
  };
})();

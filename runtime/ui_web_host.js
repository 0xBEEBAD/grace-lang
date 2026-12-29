// Grace Native UI Browser Host Runtime (`--target web`)
// Zero dependencies, ~7 KB, drives real DOM + HiDPI Canvas2D + `<iframe>` WebView IPC from WASM.
(function () {
  "use strict";

  const SANS = "'Inter', 'Helvetica Neue', 'Neue Haas Grotesk', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif";
  const MONO = "'JetBrains Mono', ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace";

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

  let uiStyleEl = null, uiSheet = null;
  let layoutStyleEl = null, layoutSheet = null;
  const visClassMap = new Map(); // cssDecl -> "gsN"
  let nextVisId = 0;
  let nextLayoutId = 0;
  const freeLayoutSlots = [];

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
      ".gn-root{position:relative;width:100vw;height:100vh;overflow:hidden;margin:0;padding:0;font-family:var(--g-sans)}" +
      ".gn{position:absolute;box-sizing:border-box;margin:0;display:block}" +
      ".gn-flex{display:flex;align-items:center}" +
      ".gn-btn,.gn-link{border:0;padding:0;outline:none;background:none;color:inherit;text-decoration:none;justify-content:center;user-select:none;-webkit-user-select:none}" +
      ".gn-btn{font-family:inherit;text-align:left}" +
      ".gn-inp{border:0;padding:0;outline:none;background:none;color:inherit;resize:none;appearance:none;-webkit-appearance:none;font-family:inherit}" +
      ".gn-scroll{overflow-x:hidden;overflow-y:auto}" +
      ".gn-nosel{user-select:none;-webkit-user-select:none}" +
      ".gn-chk{justify-content:center}" +
      ".gn-chk>svg{pointer-events:none;opacity:0}" +
      ".gn-chk[data-checked=\"1\"]>svg{opacity:1}" +
      ".gn-prog{overflow:hidden}" +
      ".gn-wv{border:0}" +
      ".gn-img{object-fit:cover}" +
      ".gn-txt{white-space:pre-wrap;word-break:break-word}" +
      ".gn-trunc{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}" +
      ".gn-mono{font-family:var(--g-mono)}" +
      ".gn-ptr{cursor:pointer}" +
      ".gn-dis{cursor:not-allowed}" +
      ".gn-pe0{pointer-events:none}" +
      ".gn-hide{display:none!important}" +
      ".gn-spacer{position:absolute;left:0;top:0;width:1px;height:1px;pointer-events:none}" +
      ".gn-sw-knob{position:absolute;border-radius:9999px;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.32);pointer-events:none}" +
      ".gn-sl-track{position:absolute;left:8px;right:8px;height:4px;border-radius:9999px;pointer-events:none}" +
      ".gn-sl-fill{position:absolute;left:0;top:0;height:4px;border-radius:9999px;background:#6366f1}" +
      ".gn-sl-thumb{position:absolute;width:16px;height:16px;border-radius:9999px;background:#fff;border:1.5px solid #6366f1;box-shadow:0 1px 4px rgba(0,0,0,.28);pointer-events:none}" +
      ".gn-prog-fill{position:absolute;left:0;top:0;height:100%;border-radius:9999px;pointer-events:none}";
    head.appendChild(uiStyleEl);
    uiSheet = uiStyleEl.sheet || null;

    layoutStyleEl = document.createElement("style");
    layoutStyleEl.id = "grace-layout-css";
    head.appendChild(layoutStyleEl);
    layoutSheet = layoutStyleEl.sheet || null;
  }

  function internVisClass(decl) {
    if (!decl) return "";
    let cls = visClassMap.get(decl);
    if (cls) return cls;
    cls = "gs" + (nextVisId++);
    visClassMap.set(decl, cls);
    const rule = "." + cls + "{" + decl + "}";
    if (uiSheet && uiSheet.insertRule) {
      try { uiSheet.insertRule(rule, uiSheet.cssRules.length); }
      catch (_) { uiStyleEl.textContent += rule; }
    } else if (uiStyleEl) {
      uiStyleEl.textContent += rule;
    }
    return cls;
  }

  function allocLayoutSlot() {
    if (freeLayoutSlots.length > 0) return freeLayoutSlots.pop();
    const cls = "gu" + (nextLayoutId++);
    let rule = null;
    if (layoutSheet && layoutSheet.insertRule) {
      try {
        const idx = layoutSheet.insertRule("." + cls + "{}", layoutSheet.cssRules.length);
        rule = layoutSheet.cssRules[idx] || null;
      } catch (_) {}
    }
    return { cls, rule, prev: "" };
  }

  function setSlotCss(slot, el, cssText) {
    if (slot.prev === cssText) return;
    slot.prev = cssText;
    if (slot.rule && slot.rule.style) {
      slot.rule.style.cssText = cssText;
    } else if (el && el.style) {
      el.style.cssText = cssText;
    }
  }

  function freeLayoutSlot(slot) {
    if (!slot) return;
    if (slot.prev) {
      slot.prev = "";
      if (slot.rule && slot.rule.style) slot.rule.style.cssText = "";
    }
    freeLayoutSlots.push(slot);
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
      // Word-wrap with real character-level fallback (matches CSS `word-break: break-word`)
      const words = line.split(" ");
      let cur = "";
      let curW = 0;
      const pushCharWrapped = (word) => {
        const chars = Array.from(word);
        let seg = "";
        let segW = 0;
        for (let ci = 0; ci < chars.length; ci++) {
          const ch = chars[ci];
          const next = seg + ch;
          const nw = measW(next);
          if (seg && nw > limitW) {
            if (segW > maxLineW) maxLineW = segW;
            totalLines++;
            seg = ch;
            segW = measW(ch);
          } else {
            seg = next;
            segW = nw;
          }
        }
        cur = seg;
        curW = segW;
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
          if (ww > limitW) {
            pushCharWrapped(word);
          } else {
            cur = word;
            curW = ww;
          }
        } else if (!cur && nw > limitW) {
          pushCharWrapped(word);
        } else {
          cur = nextLine;
          curW = nw;
        }
      }
      if (curW > maxLineW) maxLineW = curW;
      totalLines++;
    }

    if (hasNativeLs && lsPx) measureCtx.letterSpacing = "0px";
    const resW = (mono && totalLines === 1 && (maxW <= 0 || maxLineW + 2 < maxW))
      ? (maxLineW + 0.25)
      : (Math.ceil(maxLineW) + 1.0);
    const res = [resW, Math.max(1, totalLines) * lineH];
    if (measureCache.size > 4096) measureCache.clear();
    measureCache.set(cacheKey, res);
    return res;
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
    const pw = Math.max(1, Math.round(w * dpr));
    const ph = Math.max(1, Math.round(h * dpr));
    if (canvas.width !== pw || canvas.height !== ph) {
      canvas.width = pw;
      canvas.height = ph;
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    for (let i = 0; i < cmds.length; i++) {
      const c = cmds[i];
      switch (c.op) {
        case 0: // CLEAR
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fillRect(0, 0, w, h);
          break;
        case 1: // FILL_RECT
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fillRect(c.a, c.b, c.c, c.d);
          break;
        case 2: // STROKE_RECT
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.e;
          ctx.strokeRect(c.a, c.b, c.c, c.d);
          break;
        case 3: // FILL_RRECT
          drawRoundedRectPath(ctx, c.a, c.b, c.c, c.d, c.e);
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fill();
          break;
        case 4: // STROKE_RRECT
          drawRoundedRectPath(ctx, c.a, c.b, c.c, c.d, c.e);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.f;
          ctx.stroke();
          break;
        case 5: // FILL_CIRCLE
          ctx.beginPath();
          ctx.arc(c.a, c.b, Math.max(0, c.c), 0, Math.PI * 2);
          ctx.fillStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.fill();
          break;
        case 6: // STROKE_CIRCLE
          ctx.beginPath();
          ctx.arc(c.a, c.b, Math.max(0, c.c), 0, Math.PI * 2);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.d;
          ctx.stroke();
          break;
        case 7: // LINE
          ctx.beginPath();
          ctx.moveTo(c.a, c.b);
          ctx.lineTo(c.c, c.d);
          ctx.strokeStyle = rgbaCss(c.c1[0], c.c1[1], c.c1[2], c.c1[3]);
          ctx.lineWidth = c.e;
          ctx.stroke();
          break;
        case 8: { // FILL_GRAD_RECT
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
        case 9: { // FILL_TEXT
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

  function createDomRecord(lo, hi, kind) {
    let el;
    const slot = allocLayoutSlot();
    const rec = {
      lo, hi, kind, el: null, seenGen: 0, bt: 0, bl: 0, br: 0, bb: 0,
      htmlKey: null, urlKey: null, slot, subSlots: null, baseCls: "gn", prevCls: ""
    };

    if (kind === K_BUTTON) {
      el = document.createElement("button");
      el.type = "button";
      el.addEventListener("click", (e) => {
        if (!e.detail && wasm && wasm.grace_web_click_uid) {
          wasm.grace_web_click_uid(lo, hi);
        }
      });
    } else if (kind === K_LINK) {
      el = document.createElement("a");
      el.addEventListener("click", (e) => {
        if (el.dataset.graceExternal === "1" || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) {
          return;
        }
        e.preventDefault();
        if (!e.detail && wasm && wasm.grace_web_click_uid) {
          wasm.grace_web_click_uid(lo, hi);
        }
      });
    } else if (kind === K_INPUT) {
      el = document.createElement("input");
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
      el = document.createElement("textarea");
      el.dataset.graceNativeInput = "1";
      el.addEventListener("input", () => {
        passStr(el.value, (p, n) => wasm.grace_web_input(lo, hi, p, n));
      });
      el.addEventListener("focus", () => wasm.grace_web_focus(lo, hi, 1));
      el.addEventListener("blur", () => wasm.grace_web_focus(lo, hi, 0));
    } else if (kind === K_IMAGE) {
      el = document.createElement("img");
    } else if (kind === K_CANVAS) {
      el = document.createElement("canvas");
    } else if (kind === K_WEBVIEW) {
      el = document.createElement("iframe");
      el.dataset.graceNativeWebview = "1";
      el.setAttribute("sandbox", "allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox");
    } else {
      el = document.createElement("div");
    }

    if (kind === K_BUTTON) {
      rec.baseCls = "gn gn-flex gn-btn";
    } else if (kind === K_LINK) {
      rec.baseCls = "gn gn-flex gn-link";
    } else if (kind === K_INPUT || kind === K_TEXTAREA) {
      rec.baseCls = "gn gn-inp";
    } else if (kind === K_SCROLL) {
      rec.baseCls = "gn gn-scroll";
      const spSlot = allocLayoutSlot();
      const spacer = document.createElement("div");
      spacer.className = "gn-spacer " + spSlot.cls;
      el.appendChild(spacer);
      rec.spacer = spacer;
      rec.spacerSlot = spSlot;
      rec.subSlots = [spSlot];
      el.addEventListener("scroll", () => {
        wasm.grace_web_scroll(lo, hi, el.scrollLeft, el.scrollTop);
      }, { passive: true });
    } else if (kind === K_SWITCH) {
      rec.baseCls = "gn gn-nosel";
      el.setAttribute("role", "switch");
      const kSlot = allocLayoutSlot();
      const knob = document.createElement("div");
      knob.className = "gn-sw-knob " + kSlot.cls;
      el.appendChild(knob);
      rec.knob = knob;
      rec.knobSlot = kSlot;
      rec.subSlots = [kSlot];
    } else if (kind === K_CHECKBOX) {
      rec.baseCls = "gn gn-flex gn-chk gn-nosel";
      el.setAttribute("role", "checkbox");
      el.innerHTML = "<svg width='12' height='12' viewBox='0 0 12 12' fill='none'><path d='M2.2 6.3L4.8 8.8L9.8 3.2' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'/></svg>";
    } else if (kind === K_SLIDER) {
      rec.baseCls = "gn gn-nosel";
      el.dataset.graceCapture = "1";
      const trSlot = allocLayoutSlot();
      const fiSlot = allocLayoutSlot();
      const thSlot = allocLayoutSlot();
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
    } else if (kind === K_CANVAS) {
      rec.baseCls = "gn gn-nosel";
      el.dataset.graceCapture = "1";
    } else if (kind === K_PROGRESS) {
      rec.baseCls = "gn gn-prog";
      const fiSlot = allocLayoutSlot();
      const fill = document.createElement("div");
      fill.className = "gn-prog-fill " + fiSlot.cls;
      el.appendChild(fill);
      rec.fill = fill;
      rec.fillSlot = fiSlot;
      rec.subSlots = [fiSlot];
    } else if (kind === K_WEBVIEW) {
      rec.baseCls = "gn gn-wv";
    } else if (kind === K_DIVIDER) {
      el.setAttribute("role", "separator");
    } else if (kind === K_IMAGE) {
      rec.baseCls = "gn gn-img";
    }

    rec.el = el;
    return rec;
  }

  function flushBinary(ptr, len) {
    const dv = new DataView(mem.buffer, ptr, len);
    const bytes = new Uint8Array(mem.buffer, ptr, len);
    let off = 0;

    const u8 = () => bytes[off++];
    const u32 = () => { const v = dv.getUint32(off, true); off += 4; return v; };
    const i32 = () => { const v = dv.getInt32(off, true); off += 4; return v; };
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

    // Seamless atomic hydration: replace SSR static DOM with live WASM DOM in one paint frame
    let restoredScrollTop = 0;
    if (ssrActive) {
      const ssrPage = rootHost.querySelector("#page");
      if (ssrPage && ssrPage.scrollTop > 0) restoredScrollTop = ssrPage.scrollTop;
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
      const flags2 = u8();
      const alignPack = u8();
      const zIndex = i32();
      const fontWeight = i32();

      const x = f32(), y = f32(), w = f32(), h = f32();
      const cw = f32(), ch = f32();
      const scrollX = f32(), scrollY = f32();
      const scrollGen = u32();
      const pt = f32(), pr = f32(), pb = f32(), pl = f32();
      const bt = f32(), br = f32(), bb = f32(), bl = f32();
      const bgR = f32(), bgG = f32(), bgB = f32(), bgA = f32();
      const bdR = f32(), bdG = f32(), bdB = f32(), bdA = f32();
      const fgR = f32(), fgG = f32(), fgB = f32(), fgA = f32();
      const gfR = f32(), gfG = f32(), gfB = f32(), gfA = f32();
      const gtR = f32(), gtG = f32(), gtB = f32(), gtA = f32();
      const gradAngle = f32();
      const shX = f32(), shY = f32(), shBlur = f32();
      const shR = f32(), shG = f32(), shB = f32(), shA = f32();
      const opacity = f32(), scale = f32(), tx = f32(), ty = f32(), rot = f32();
      const radius = f32(), thumbVal = f32(), fontSize = f32(), letterSpacing = f32(), lineHeight = f32();

      const id = str();
      const text = str();
      const value = str();
      const placeholder = str();
      const url = str();
      const html = str();
      const src = str();
      const ariaLabel = str();

      let linkExternal = false;
      let linkHref = "";
      let linkTarget = "";
      if (kind === K_LINK) {
        linkExternal = u8() !== 0;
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

      const key = uidKey(lo, hi);
      let rec = nodes.get(key);
      if (!rec || rec.kind !== kind) {
        if (rec) {
          if (rec.el.parentNode) rec.el.parentNode.removeChild(rec.el);
          freeLayoutSlot(rec.slot);
          if (rec.subSlots) {
            for (let si = 0; si < rec.subSlots.length; si++) freeLayoutSlot(rec.subSlots[si]);
          }
        }
        rec = createDomRecord(lo, hi, kind);
        nodes.set(key, rec);
      }
      rec.seenGen = frameGen;
      rec.bt = bt;
      rec.bl = bl;
      rec.br = br;
      rec.bb = bb;

      const el = rec.el;
      if (id) el.id = id;
      if (ariaLabel) el.setAttribute("aria-label", ariaLabel);

      // Mount into parent DOM element
      const isRoot = (plo === 0 && phi === 0) || key === rootKey;
      const parentRec = isRoot ? null : nodes.get(uidKey(plo, phi));
      const parentDom = isRoot ? rootHost : (parentRec ? parentRec.el : rootHost);

      const pbt = parentRec ? parentRec.bt : 0;
      const pbl = parentRec ? parentRec.bl : 0;
      const pbr = parentRec ? parentRec.br : 0;
      const pbb = parentRec ? parentRec.bb : 0;

      // Keep WebView cleanly inset inside parent border so parent's 1px rounded outline stays crisp!
      let leftPx = x - pbl;
      let topPx = y - pbt;
      let widthPx = w;
      let heightPx = h;
      if (kind === K_WEBVIEW && parentRec && (pbt > 0 || pbr > 0 || pbb > 0 || pbl > 0)) {
        leftPx = Math.max(0, x - pbl);
        topPx = Math.max(0, y - pbt);
        widthPx = Math.max(0, w - pbl - pbr);
        heightPx = Math.max(0, h - pbt - pbb);
      }

      const domIdxOffset = (parentRec && parentRec.spacer) ? 1 : 0;
      const targetIdx = childIdx + domIdxOffset;
      if (el.parentNode !== parentDom || parentDom.children[targetIdx] !== el) {
        const ref = parentDom.children[targetIdx] || null;
        parentDom.insertBefore(el, ref);
      }

      const disabled = (flags & 1) !== 0;
      const checked = (flags & 2) !== 0;
      const isPassword = (flags & 4) !== 0;
      const radiusFull = (flags & 8) !== 0;
      const hasGrad = (flags & 16) !== 0;
      const hasShadow = (flags & 32) !== 0;
      const cursorPtr = (flags & 64) !== 0;
      const ptrNone = (flags & 128) !== 0;

      const fontMono = (flags2 & 1) !== 0;
      const truncate = (flags2 & 2) !== 0;
      const displayNone = (flags2 & 4) !== 0;
      const ovXHidden = (flags2 & 16) !== 0, ovXScroll = (flags2 & 32) !== 0;
      const ovYHidden = (flags2 & 64) !== 0, ovYScroll = (flags2 & 128) !== 0;

      const textAlign = alignPack & 3;
      const justify = (alignPack >> 2) & 7;

      // Build per-node CSSOM layout rule (.guN) + deduplicated visual style class (.gsN)
      let geo = "left:" + fmtPx(leftPx) + ";top:" + fmtPx(topPx) + ";width:" + fmtPx(widthPx) + ";height:" + fmtPx(heightPx);
      if (opacity < 0.999) geo += ";opacity:" + Number(opacity.toFixed(3));
      if (scale !== 1 || tx !== 0 || ty !== 0 || rot !== 0) {
        geo += ";transform:translate(" + fmtPx(tx) + "," + fmtPx(ty) + ") scale(" +
          Number(scale.toFixed(4)) + ") rotate(" + Number(rot.toFixed(2)) + "deg)";
      }

      let vis = "";
      if (zIndex !== 0) vis += "z-index:" + zIndex + ";";

      const radCss = radiusFull ? "9999px" : (radius > 0 ? fmtPx(radius) : "");
      if (radCss) vis += "border-radius:" + radCss + ";";

      // Overflow
      if (kind === K_SCROLL) {
        if (ovXScroll) vis += "overflow-x:auto;";
        if (rec.spacer && rec.spacerSlot) {
          setSlotCss(rec.spacerSlot, rec.spacer, "width:" + fmtPx(Math.max(1, cw)) + ";height:" + fmtPx(Math.max(1, ch)));
        }
        if (rec.scrollGen !== scrollGen) {
          rec.scrollGen = scrollGen;
          el.scrollLeft = scrollX;
          el.scrollTop = scrollY;
        }
      } else if (kind !== K_PROGRESS) {
        if (ovXHidden && ovYHidden && !ovXScroll && !ovYScroll) {
          vis += "overflow:hidden;";
        } else {
          if (ovXScroll) vis += "overflow-x:auto;";
          else if (ovXHidden) vis += "overflow-x:hidden;";
          if (ovYScroll) vis += "overflow-y:auto;";
          else if (ovYHidden) vis += "overflow-y:hidden;";
        }
      }

      // Background & interactive widget sub-parts
      if (kind === K_SWITCH) {
        const t = Math.max(0, Math.min(1, thumbVal));
        const offR = currentDark ? 63 : 212, offG = currentDark ? 63 : 212, offB = currentDark ? 70 : 216;
        const r = Math.round(offR + (99 - offR) * t);
        const g = Math.round(offG + (102 - offG) * t);
        const b = Math.round(offB + (241 - offB) * t);
        geo += ";background:rgb(" + r + "," + g + "," + b + ")";
        el.setAttribute("aria-checked", checked ? "true" : "false");
        const knobSz = Math.max(12, h - 4);
        const kx = 2 + t * Math.max(0, w - knobSz - 4);
        setSlotCss(rec.knobSlot, rec.knob,
          "width:" + fmtPx(knobSz) + ";height:" + fmtPx(knobSz) +
          ";top:" + fmtPx((h - knobSz) * 0.5) + ";left:" + fmtPx(kx));
      } else if (kind === K_CHECKBOX) {
        const t = Math.max(0, Math.min(1, thumbVal));
        el.setAttribute("aria-checked", checked ? "true" : "false");
        if (t > 0.05) {
          geo += ";background:rgba(99,102,241," + t.toFixed(3) + ");border:1.5px solid #6366f1";
        } else {
          geo += ";border:1.5px solid " + (currentDark ? "#52525b" : "#a1a1aa");
        }
        el.dataset.checked = t > 0.35 ? "1" : "0";
      } else if (kind === K_SLIDER) {
        const t = Math.max(0, Math.min(1, thumbVal));
        const fillCol = (fgA > 0.001 && (fgR !== 1 || fgG !== 1 || fgB !== 1)) ? rgbaCss(fgR, fgG, fgB, fgA) : "#6366f1";
        setSlotCss(rec.trackSlot, rec.track,
          "top:" + fmtPx((h - 4) * 0.5) + ";background:" + (currentDark ? "#27272a" : "#e4e4e7"));
        setSlotCss(rec.fillSlot, rec.fill,
          "background:" + fillCol + ";width:" + (t * 100).toFixed(2) + "%");
        const span = Math.max(1, w - 16);
        setSlotCss(rec.thumbSlot, rec.thumb,
          "border-color:" + fillCol + ";top:" + fmtPx((h - 16) * 0.5) + ";left:" + fmtPx(8 + t * span - 8));
      } else if (kind === K_PROGRESS) {
        const t = Math.max(0, Math.min(1, thumbVal));
        vis += "background:" + (bgA > 0.001 ? rgbaCss(bgR, bgG, bgB, bgA) : (currentDark ? "#27272a" : "#e4e4e7")) + ";";
        const fillCol = (fgA > 0.001 && (fgR !== 1 || fgG !== 1 || fgB !== 1)) ? rgbaCss(fgR, fgG, fgB, fgA) : "#6366f1";
        setSlotCss(rec.fillSlot, rec.fill,
          "background:" + fillCol + (radCss ? ";border-radius:" + radCss : "") + ";width:" + (t * 100).toFixed(2) + "%");
      } else if (kind !== K_CANVAS && kind !== K_WEBVIEW && kind !== K_IMAGE) {
        if (hasGrad) {
          vis += "background:linear-gradient(" + Number(gradAngle.toFixed(1)) + "deg," +
            rgbaCss(gfR, gfG, gfB, gfA) + "," + rgbaCss(gtR, gtG, gtB, gtA) + ");";
        } else if (bgA > 0.001) {
          vis += "background:" + rgbaCss(bgR, bgG, bgB, bgA) + ";";
        }
      }

      // Borders (emit only non-zero sides; shorthand when uniform)
      if (kind !== K_CHECKBOX && kind !== K_SWITCH && kind !== K_SLIDER) {
        if (bt > 0 || br > 0 || bb > 0 || bl > 0) {
          const bcol = rgbaCss(bdR, bdG, bdB, bdA);
          if (bt === br && br === bb && bb === bl) {
            vis += "border:" + fmtPx(bt) + " solid " + bcol + ";";
          } else {
            if (bt > 0) vis += "border-top:" + fmtPx(bt) + " solid " + bcol + ";";
            if (br > 0) vis += "border-right:" + fmtPx(br) + " solid " + bcol + ";";
            if (bb > 0) vis += "border-bottom:" + fmtPx(bb) + " solid " + bcol + ";";
            if (bl > 0) vis += "border-left:" + fmtPx(bl) + " solid " + bcol + ";";
          }
        }
      }

      // Shadow
      if (hasShadow && shA > 0.001) {
        vis += "box-shadow:" + fmtPx(shX) + " " + fmtPx(shY) + " " + fmtPx(shBlur) + " " +
          rgbaCss(shR, shG, shB, shA) + ";";
      }

      // Typography & Padding
      if (kind === K_TEXT || kind === K_BUTTON || kind === K_LINK || kind === K_INPUT || kind === K_TEXTAREA) {
        vis += "color:" + rgbaCss(fgR, fgG, fgB, fgA) + ";font-size:" + fmtPx(fontSize) + ";";
        if (fontWeight && fontWeight !== 400) vis += "font-weight:" + fontWeight + ";";
        if (Math.abs(letterSpacing) > 0.0001) vis += "letter-spacing:" + Number(letterSpacing.toFixed(4)) + "em;";
        const lh = lineHeight > 0 ? lineHeight : (fontSize >= 48 ? 1.04 : 1.35);
        vis += "line-height:" + (Math.round(lh * 1000) / 1000) + ";";
        if (pt > 0 || pr > 0 || pb > 0 || pl > 0) {
          if (pt === pr && pr === pb && pb === pl) vis += "padding:" + fmtPx(pt) + ";";
          else if (pt === pb && pl === pr) vis += "padding:" + fmtPx(pt) + " " + fmtPx(pr) + ";";
          else vis += "padding:" + fmtPx(pt) + " " + fmtPx(pr) + " " + fmtPx(pb) + " " + fmtPx(pl) + ";";
        }
        if (textAlign === 1) vis += "text-align:center;";
        else if (textAlign === 2) vis += "text-align:right;";
      }

      if (kind === K_BUTTON || kind === K_LINK) {
        if (justify === 0) vis += "justify-content:flex-start;";
        else if (justify === 2) vis += "justify-content:flex-end;";
        else if (justify === 3) vis += "justify-content:space-between;";
      }

      // Commit layout CSSOM rule & semantic class list (zero inline `style="..."`!)
      setSlotCss(rec.slot, el, geo);

      let cls = rec.baseCls;
      if (kind === K_TEXT) cls += truncate ? " gn-trunc" : " gn-txt";
      if (fontMono) cls += " gn-mono";
      if (disabled) cls += " gn-dis";
      else if (cursorPtr) cls += " gn-ptr";
      if (ptrNone) cls += " gn-pe0";
      if (displayNone) cls += " gn-hide";
      const visCls = internVisClass(vis);
      if (visCls) cls += " " + visCls;
      cls += " " + rec.slot.cls;
      if (rec.prevCls !== cls) {
        rec.prevCls = cls;
        el.className = cls;
      }

      // Kind-specific DOM properties & content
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
        el.dataset.graceExternal = linkExternal ? "1" : "0";
        if (text && el.childElementCount === 0) {
          if (el.textContent !== text) el.textContent = text;
        }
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
        if (html) {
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

    // Prune unmounted DOM nodes & recycle their layout CSSOM slots
    for (const [k, rec] of nodes) {
      if (rec.seenGen !== frameGen) {
        if (rec.el.parentNode) rec.el.parentNode.removeChild(rec.el);
        freeLayoutSlot(rec.slot);
        if (rec.subSlots) {
          for (let si = 0; si < rec.subSlots.length; si++) freeLayoutSlot(rec.subSlots[si]);
        }
        nodes.delete(k);
      }
    }

    if (restoredScrollTop > 0) {
      const livePage = rootHost.querySelector("#page");
      if (livePage) livePage.scrollTop = restoredScrollTop;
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
    let capturedPointer = false;
    let pointerDownActive = false;

    window.addEventListener("resize", () => {
      if (wasm) wasm.grace_web_resize(window.innerWidth, window.innerHeight, window.devicePixelRatio || 1);
    });

    rootHost.addEventListener("pointermove", (e) => {
      if (!wasm) return;
      const rect = rootHost.getBoundingClientRect();
      wasm.grace_web_pointer(0, e.clientX - rect.left, e.clientY - rect.top);
    });

    const isNativePassThrough = (e) => {
      const t = e.target;
      if (!t) return false;
      if (t.dataset && (t.dataset.graceNativeInput || t.dataset.graceNativeWebview)) return true;
      const a = t.closest ? t.closest("a[href]") : null;
      if (a) {
        if (a.dataset.graceExternal === "1") return true;
        if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return true;
      }
      return false;
    };

    rootHost.addEventListener("pointerdown", (e) => {
      if (!wasm || e.button !== 0) return;
      if (isNativePassThrough(e)) return;
      pointerDownActive = true;
      const rect = rootHost.getBoundingClientRect();
      // Only capture pointer on draggable widgets (Slider / Canvas); never on text/containers,
      // otherwise browsers retarget drag hit-testing to `#grace-root` and break native text selection.
      const needsCapture = e.target && e.target.closest && e.target.closest("[data-grace-capture='1']");
      if (needsCapture) {
        try { rootHost.setPointerCapture(e.pointerId); capturedPointer = true; } catch (_) {}
      }
      wasm.grace_web_pointer(1, e.clientX - rect.left, e.clientY - rect.top);
    });

    window.addEventListener("pointerup", (e) => {
      if (!wasm || !pointerDownActive || e.button !== 0) return;
      pointerDownActive = false;
      if (capturedPointer) {
        try { rootHost.releasePointerCapture(e.pointerId); } catch (_) {}
        capturedPointer = false;
      }
      if (isNativePassThrough(e)) return;
      const rect = rootHost.getBoundingClientRect();
      wasm.grace_web_pointer(2, e.clientX - rect.left, e.clientY - rect.top);
    });

    rootHost.addEventListener("click", (e) => {
      if (!wasm) return;
      const a = e.target && e.target.closest ? e.target.closest("a[href]") : null;
      if (a && a.dataset.graceExternal !== "1" && !e.metaKey && !e.ctrlKey && !e.shiftKey && !e.altKey && e.button === 0) {
        e.preventDefault();
      }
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
        let written = 0;
        let out = "";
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
      fd_prestat_get() { return 8; }, // __WASI_ERRNO_BADF -> ends preopen scan immediately
      fd_prestat_dir_name() { return 8; },
      fd_fdstat_get(fd, bufPtr) {
        if (fd > 2) return 8;
        const dv = new DataView(mem.buffer);
        dv.setUint8(bufPtr, 2); // character device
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
      get(target, prop) {
        if (prop in target) return target[prop];
        return () => 8; // EBADF / ENOSYS safe fallback for unused WASI syscalls
      }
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
        const iframe = rec.el;
        const a = readStr(aPtr, aLen);
        void bPtr; void bLen;
        if (cmd === 1) { // LOAD_URL
          rec.urlKey = a; rec.htmlKey = null;
          iframe.removeAttribute("srcdoc");
          iframe.src = a;
        } else if (cmd === 2) { // LOAD_HTML
          rec.htmlKey = a; rec.urlKey = null;
          iframe.srcdoc = injectWebViewBridge(a, lo, hi);
        } else if (cmd === 3) { // EVAL_JS
          try { iframe.contentWindow && iframe.contentWindow.eval(a); } catch (e) { console.warn("WebView eval_js:", e); }
        } else if (cmd === 4) {
          try { iframe.contentWindow && iframe.contentWindow.history.back(); } catch (_) {}
        } else if (cmd === 5) {
          try { iframe.contentWindow && iframe.contentWindow.history.forward(); } catch (_) {}
        } else if (cmd === 6) {
          try { iframe.contentWindow && iframe.contentWindow.location.reload(); } catch (_) {}
        }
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
        }
      },
      history_replace(ptr, len) {
        const url = readStr(ptr, len) || "/";
        if (window.history && window.history.replaceState) {
          window.history.replaceState(null, "", url);
        }
      },
      history_go(delta) {
        if (window.history && window.history.go) {
          window.history.go(delta);
        }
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
        if (method !== "GET" && method !== "HEAD" && body.length > 0) {
          init.body = body;
        }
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
    if (document.fonts && document.fonts.ready) {
      document.fonts.ready.then(() => {
        measureCache.clear();
        if (wasm) wasm.grace_web_resize(window.innerWidth || 1080, window.innerHeight || 720, window.devicePixelRatio || 1);
      });
    }
    // Expose thin debug hook for automated browser inspection & testing
    window.__graceWeb = { wasm, nodes };
  };
})();

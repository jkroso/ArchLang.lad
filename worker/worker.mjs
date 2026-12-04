import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import * as readline from "node:readline";

// Never allow stray console output to corrupt the NDJSON stdout protocol.
console.log = (...args) => process.stderr.write(args.map(String).join(" ") + "\n");
console.info = console.log;
console.warn = console.log;
console.debug = console.log;

let archlangMod = null;
async function loadArchLang() {
  if (!archlangMod) {
    try {
      archlangMod = await import("@chanmeng666/archlang");
    } catch (e) {
      throw new Error(`@chanmeng666/archlang is not available: ${e?.message || e}`);
    }
  }
  return archlangMod;
}

let archlang3dMod = null;
let archlangGlbMod = null;
async function loadArchLang3d() {
  if (!archlang3dMod || !archlangGlbMod) {
    try {
      archlang3dMod = await import("@chanmeng666/archlang-3d");
      archlangGlbMod = await import("@chanmeng666/archlang-3d/glb");
    } catch (e) {
      throw new Error(`@chanmeng666/archlang-3d is not available: ${e?.message || e}`);
    }
  }
  return {
    adaptPlan: archlang3dMod.adaptPlan,
    buildMesh: archlang3dMod.buildMesh,
    writeGlb: archlangGlbMod.writeGlb,
  };
}

// Convert a 0-based UTF-16 code-unit offset to a 0-based UTF-8 byte offset.
function utf8Offset(source, off) {
  if (typeof off !== "number" || !Number.isFinite(off) || off <= 0) return 0;
  return Buffer.byteLength(source.slice(0, Math.min(off, source.length)), "utf8");
}

// Convert a 0-based UTF-16 span [start, end) to a 0-based half-open UTF-8 byte span [start, end), or [0, 0] if absent.
function utf8Span(source, start, end) {
  if (
    typeof start !== "number" ||
    typeof end !== "number" ||
    !Number.isFinite(start) ||
    !Number.isFinite(end) ||
    end <= start
  ) {
    return [0, 0];
  }
  return [utf8Offset(source, start), utf8Offset(source, end)];
}

function safeLineCol(A, source, utf16Offset) {
  if (typeof utf16Offset !== "number" || !Number.isFinite(utf16Offset) || utf16Offset < 0) {
    return { line: 0, col: 0 };
  }
  try {
    const lc = A.offsetToLineCol(source, Math.min(utf16Offset, source.length));
    return { line: lc?.line ?? 0, col: lc?.col ?? 0 };
  } catch {
    return { line: 0, col: 0 };
  }
}

function parseViewBox(svg) {
  if (typeof svg !== "string" || !svg) return [0, 0, 0, 0];
  const m = svg.match(/viewBox\s*=\s*["']\s*([^"']+)\s*["']/i);
  if (!m) return [0, 0, 0, 0];
  const nums = m[1].trim().split(/[\s,]+/).map(Number);
  if (nums.length === 4 && nums.every(Number.isFinite)) return nums;
  return [0, 0, 0, 0];
}

const AUTO_ID_KINDS = new Set(["room", "door", "window", "opening", "wall"]);

function collectAstSpans(A, ast, resolved, source) {
  const spans = new Map();
  const autoCounts = Object.create(null);

  function walkList(list) {
    if (!Array.isArray(list)) return;
    for (const node of list) {
      if (!node || typeof node !== "object") continue;
      const kind = node.kind || "";
      const rawStart = typeof node.span?.start === "number" ? node.span.start : 0;
      const rawEnd = typeof node.span?.end === "number" ? node.span.end : 0;
      const rawSizeStart = typeof node.sizeSpan?.start === "number" ? node.sizeSpan.start : 0;
      const rawSizeEnd = typeof node.sizeSpan?.end === "number" ? node.sizeSpan.end : 0;

      const [spanStart, spanEnd] = utf8Span(source, rawStart, rawEnd);
      const [sizeSpanStart, sizeSpanEnd] = utf8Span(source, rawSizeStart, rawSizeEnd);
      const line =
        typeof node.line === "number" && node.line > 0
          ? node.line
          : rawEnd > rawStart
            ? safeLineCol(A, source, rawStart).line
            : 0;

      const info = {
        kind,
        line,
        span_start: spanStart,
        span_end: spanEnd,
        size_span_start: sizeSpanStart,
        size_span_end: sizeSpanEnd,
      };

      const rawId = typeof node.id === "string" ? node.id.trim() : "";
      if (rawId) {
        spans.set(rawId, info);
      } else if (AUTO_ID_KINDS.has(kind)) {
        autoCounts[kind] = (autoCounts[kind] || 0) + 1;
        spans.set(`${kind}_${autoCounts[kind]}`, info);
      }

      // Recurse into nested statement containers (level, zone, strip, for, if, etc.)
      if (Array.isArray(node.body)) walkList(node.body);
      if (Array.isArray(node.rooms)) walkList(node.rooms);
      if (Array.isArray(node.stmts)) walkList(node.stmts);
      if (Array.isArray(node.children)) walkList(node.children);
      if (Array.isArray(node.then)) walkList(node.then);
      if (Array.isArray(node.else)) walkList(node.else);
    }
  }

  if (ast && Array.isArray(ast.body)) {
    walkList(ast.body);
  }

  // Authoritative fallback from resolved IR elements & walls for any ID missing from AST map
  function addIrFallback(list) {
    if (!Array.isArray(list)) return;
    for (const el of list) {
      if (!el || typeof el !== "object") continue;
      const id = typeof el.id === "string" ? el.id.trim() : "";
      if (!id || spans.has(id)) continue;
      const rawStart = typeof el.span?.start === "number" ? el.span.start : 0;
      const rawEnd = typeof el.span?.end === "number" ? el.span.end : 0;
      const [spanStart, spanEnd] = utf8Span(source, rawStart, rawEnd);
      const line = rawEnd > rawStart ? safeLineCol(A, source, rawStart).line : 0;
      spans.set(id, {
        kind: el.kind || "",
        line,
        span_start: spanStart,
        span_end: spanEnd,
        size_span_start: 0,
        size_span_end: 0,
      });
    }
  }

  addIrFallback(resolved?.ir?.elements);
  addIrFallback(resolved?.ir?.walls);
  return spans;
}

function normalizeDiagnostic(A, d, source, fallbackSeverity = "warning") {
  if (!d || typeof d !== "object") return null;
  const rawSev = String(d.severity || fallbackSeverity).toLowerCase();
  const severity = rawSev === "error" ? "error" : rawSev === "info" ? "info" : "warning";
  const code = typeof d.code === "string" ? d.code : "";
  const message = typeof d.message === "string" ? d.message : String(d.message || "");

  let rawStart = 0;
  let rawEnd = 0;
  if (Array.isArray(d.span) && d.span.length >= 2) {
    rawStart = Number(d.span[0]) || 0;
    rawEnd = Number(d.span[1]) || 0;
  } else if (d.span && typeof d.span === "object") {
    rawStart = Number(d.span.start) || 0;
    rawEnd = Number(d.span.end) || 0;
  }

  let line = typeof d.line === "number" && d.line > 0 ? d.line : 0;
  let col = typeof d.col === "number" && d.col > 0 ? d.col : 0;
  if (line === 0 && (rawEnd > rawStart || rawStart > 0)) {
    const lc = safeLineCol(A, source, rawStart);
    line = lc.line;
    if (col === 0) col = lc.col;
  }

  const [spanStart, spanEnd] = utf8Span(source, rawStart, rawEnd);

  let hint = "";
  if (Array.isArray(d.hints) && d.hints.length > 0) {
    hint = String(d.hints[0] ?? "");
  } else if (typeof d.hint === "string") {
    hint = d.hint;
  }

  let fix = "";
  if (typeof d.fix === "string") {
    fix = d.fix;
  } else if (Array.isArray(d.fixes) && d.fixes.length > 0) {
    const f0 = d.fixes[0];
    fix = typeof f0 === "string" ? f0 : String(f0?.title || "");
  }

  return {
    severity,
    code,
    message,
    line,
    col,
    span_start: spanStart,
    span_end: spanEnd,
    hint,
    fix,
  };
}

function mergeDiagnostics(A, source, lint, comp) {
  const out = [];
  const seen = new Map();

  function addList(list, fallbackSeverity) {
    if (!Array.isArray(list)) return;
    for (const raw of list) {
      const item = normalizeDiagnostic(A, raw, source, fallbackSeverity);
      if (!item || !item.message) continue;
      const key = `${item.severity}|${item.line}|${item.message}`;
      const existing = seen.get(key);
      if (!existing) {
        seen.set(key, item);
        out.push(item);
      } else {
        if (!existing.code && item.code) existing.code = item.code;
        if (!existing.col && item.col) existing.col = item.col;
        if (existing.span_end === 0 && item.span_end > 0) {
          existing.span_start = item.span_start;
          existing.span_end = item.span_end;
        }
        if (!existing.hint && item.hint) existing.hint = item.hint;
        if (!existing.fix && item.fix) existing.fix = item.fix;
      }
    }
  }

  // Prefer lint diagnostics first since they carry line, col, code, hints, and fix.
  addList(lint?.diagnostics, "warning");
  addList(comp?.diagnostics, "warning");
  addList(comp?.errors, "error");
  addList(comp?.warnings, "warning");
  return out;
}

function computeBounds(rooms, walls, desc, viewBox) {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;

  for (const r of rooms) {
    if (r.x < minX) minX = r.x;
    if (r.y < minY) minY = r.y;
    if (r.x + r.w > maxX) maxX = r.x + r.w;
    if (r.y + r.h > maxY) maxY = r.y + r.h;
  }
  for (const w of walls) {
    for (const [px, py] of w.points) {
      if (px < minX) minX = px;
      if (py < minY) minY = py;
      if (px > maxX) maxX = px;
      if (py > maxY) maxY = py;
    }
  }
  if (Number.isFinite(minX) && Number.isFinite(maxX)) {
    return [minX, minY, maxX - minX, maxY - minY];
  }
  if (desc?.bbox && typeof desc.bbox.w === "number" && typeof desc.bbox.h === "number") {
    return [0, 0, desc.bbox.w, desc.bbox.h];
  }
  return viewBox;
}

async function handleCompile(req) {
  const A = await loadArchLang();
  const source = typeof req.source === "string" ? req.source : "";
  const options = req.options && typeof req.options === "object" ? req.options : {};
  const sourceHash = createHash("sha256").update(source).digest("hex");

  let comp = null;
  let compThrow = null;
  try {
    comp = A.compile(source, { annotate: true, ...options });
  } catch (e) {
    compThrow = e;
  }

  let desc = null;
  try {
    desc = A.describe(source);
  } catch {
    desc = null;
  }

  let resolved = null;
  try {
    resolved = A.resolvePlan(source);
  } catch {
    resolved = null;
  }

  let lint = null;
  try {
    lint = A.lintReport(source);
  } catch {
    lint = null;
  }

  const hasCompileError =
    compThrow !== null ||
    !comp ||
    (Array.isArray(comp.errors) && comp.errors.length > 0) ||
    typeof comp.svg !== "string" ||
    comp.svg.length === 0;

  const okCompile = !hasCompileError;
  const svg = okCompile ? comp.svg : "";
  const viewBox = parseViewBox(svg);
  const astSpans = collectAstSpans(A, comp?.ast, resolved, source);

  const descDoors = Array.isArray(desc?.doors) ? desc.doors : [];
  const descWindows = Array.isArray(desc?.windows) ? desc.windows : [];
  const descOpenings = Array.isArray(desc?.openings) ? desc.openings : [];

  const doorCountByRoom = Object.create(null);
  for (const d of descDoors) {
    if (Array.isArray(d.between)) {
      for (const rid of d.between) {
        if (rid && rid !== "exterior") {
          doorCountByRoom[rid] = (doorCountByRoom[rid] || 0) + 1;
        }
      }
    }
  }
  const winCountByRoom = Object.create(null);
  for (const w of descWindows) {
    if (w.room) {
      winCountByRoom[w.room] = (winCountByRoom[w.room] || 0) + 1;
    }
  }

  const rooms = (Array.isArray(desc?.rooms) ? desc.rooms : []).map((r) => {
    const sp = astSpans.get(r.id);
    const bbox = r.bbox || { x: 0, y: 0, w: 0, h: 0 };
    return {
      id: String(r.id || ""),
      label: String(r.label || r.id || ""),
      x: Number(bbox.x) || 0,
      y: Number(bbox.y) || 0,
      w: Number(bbox.w) || 0,
      h: Number(bbox.h) || 0,
      area_m2: Number(r.area_m2) || 0,
      net_area_m2: Number(r.net_area_m2) || 0,
      doors: doorCountByRoom[r.id] || 0,
      windows: winCountByRoom[r.id] || 0,
      adjacent: Array.isArray(r.adjacent) ? r.adjacent.map(String) : [],
      line: sp?.line ?? 0,
      span_start: sp?.span_start ?? 0,
      span_end: sp?.span_end ?? 0,
      size_span_start: sp?.size_span_start ?? 0,
      size_span_end: sp?.size_span_end ?? 0,
    };
  });

  const irWalls = Array.isArray(resolved?.ir?.walls) ? resolved.ir.walls : [];
  const walls = irWalls.map((w) => {
    const sp = astSpans.get(w.id);
    let spanStart = sp?.span_start ?? 0;
    let spanEnd = sp?.span_end ?? 0;
    let line = sp?.line ?? 0;
    if (spanEnd === 0 && typeof w.span?.start === "number" && typeof w.span?.end === "number") {
      [spanStart, spanEnd] = utf8Span(source, w.span.start, w.span.end);
      if (line === 0 && w.span.end > w.span.start) {
        line = safeLineCol(A, source, w.span.start).line;
      }
    }
    const points = Array.isArray(w.points)
      ? w.points.map((p) => [Number(p.x) || 0, Number(p.y) || 0])
      : [];
    return {
      id: String(w.id || ""),
      category: String(w.category || ""),
      thickness: Number(w.thickness) || 0,
      closed: Boolean(w.closed),
      points,
      line,
      span_start: spanStart,
      span_end: spanEnd,
    };
  });

  const doorMap = new Map(descDoors.map((d) => [d.id, d]));
  const winMap = new Map(descWindows.map((w) => [w.id, w]));
  const openMap = new Map(descOpenings.map((o) => [o.id, o]));

  const openings = [];
  for (const w of irWalls) {
    if (!Array.isArray(w.openings)) continue;
    for (const op of w.openings) {
      const id = String(op.ownerId || op.id || "");
      const kind = String(op.kind || "opening");
      const sp = astSpans.get(id);
      let roomOrBetween = "";
      if (doorMap.has(id)) {
        const d = doorMap.get(id);
        roomOrBetween = Array.isArray(d.between) ? d.between.join(" / ") : String(d.relation || "");
      } else if (winMap.has(id)) {
        const win = winMap.get(id);
        roomOrBetween = String(win.room || win.relation || "");
      } else if (openMap.has(id)) {
        const o = openMap.get(id);
        roomOrBetween = Array.isArray(o.between) ? o.between.join(" / ") : String(o.room || o.relation || "");
      }
      openings.push({
        id,
        kind,
        x: Number(op.at?.x) || 0,
        y: Number(op.at?.y) || 0,
        width: Number(op.width) || 0,
        room_or_between: roomOrBetween,
        line: sp?.line ?? 0,
        span_start: sp?.span_start ?? 0,
        span_end: sp?.span_end ?? 0,
      });
    }
  }

  const diagnostics = mergeDiagnostics(A, source, lint, comp);
  if (compThrow && !diagnostics.some((d) => d.severity === "error")) {
    diagnostics.unshift({
      severity: "error",
      code: "E_COMPILE",
      message: String(compThrow.message || compThrow),
      line: 1,
      col: 1,
      span_start: 0,
      span_end: 0,
      hint: "",
      fix: "",
    });
  }

  const bounds = computeBounds(rooms, walls, desc, viewBox);
  let title = String(desc?.plan || comp?.ast?.name || "");
  if (!title) {
    const tm = source.match(/\bplan\s+"([^"]*)"/);
    if (tm) title = tm[1];
  }

  const totals = desc?.totals || {};
  return {
    ok_compile: okCompile,
    title,
    svg,
    view_box: viewBox,
    bounds,
    rooms,
    walls,
    openings,
    diagnostics,
    total_area_m2: Number(totals.floor_area_m2) || 0,
    net_area_m2: Number(totals.net_floor_area_m2 ?? totals.gross_internal_area_m2) || 0,
    room_count: Number(totals.rooms ?? rooms.length) || 0,
    door_count: Number(totals.doors ?? openings.filter((o) => o.kind === "door").length) || 0,
    window_count: Number(totals.windows ?? openings.filter((o) => o.kind === "window").length) || 0,
    source_hash: sourceHash,
  };
}

async function buildGlbBuffer(source, opts = {}) {
  const { adaptPlan, buildMesh, writeGlb } = await loadArchLang3d();
  const a3 = adaptPlan(source);
  if (!a3 || !a3.ok) {
    const msg =
      a3?.refusal?.message ||
      a3?.diagnostics?.[0]?.message ||
      "3D adaptation refused plan";
    throw new Error(msg);
  }
  const includeRoof = opts?.roof !== false;
  const rawMesh = buildMesh(a3.scene);
  const mesh = includeRoof
    ? rawMesh
    : { ...rawMesh, nodes: rawMesh.nodes.filter((n) => n.kind !== "roof") };
  const glbBytes = await writeGlb(mesh);
  return Buffer.from(glbBytes);
}

async function handleCompileGlb(req) {
  const source = typeof req.source === "string" ? req.source : "";
  const opts = req.options && typeof req.options === "object" ? req.options : {};
  const buf = await buildGlbBuffer(source, opts);
  return {
    glb_base64: buf.toString("base64"),
    byte_length: buf.byteLength,
  };
}

const EXPORT_FORMATS = new Set(["svg", "dxf", "pdf", "glb", "png"]);

async function handleExport(req) {
  const source = typeof req.source === "string" ? req.source : "";
  const format = String(req.format || "").toLowerCase();
  const outPath = String(req.path || "");
  if (!outPath) throw new Error("Export path is required");
  if (!EXPORT_FORMATS.has(format)) {
    throw new Error(`Unsupported export format: ${format}`);
  }

  let buf;
  if (format === "glb") {
    const opts = req.options && typeof req.options === "object" ? req.options : {};
    buf = await buildGlbBuffer(source, opts);
  } else {
    const A = await loadArchLang();
    const comp = A.compile(source, { annotate: true });
    if ((Array.isArray(comp.errors) && comp.errors.length > 0) || !comp.svg) {
      const msg = comp.errors?.[0]?.message || "Plan failed to compile";
      throw new Error(msg);
    }
    if (format === "svg") {
      buf = Buffer.from(comp.svg, "utf8");
    } else if (format === "dxf") {
      buf = Buffer.from(A.toDxf(comp.scene), "utf8");
    } else if (format === "pdf") {
      buf = Buffer.from(await A.toPdf(comp.scene));
    } else if (format === "png") {
      if (typeof A.renderPngFromSvg !== "function") {
        throw new Error("PNG renderer not available in @chanmeng666/archlang");
      }
      buf = Buffer.from(await A.renderPngFromSvg(comp.svg));
    }
  }

  mkdirSync(dirname(outPath), { recursive: true });
  writeFileSync(outPath, buf);
  return { path: outPath, bytes: buf.byteLength };
}

async function handleFinish(req) {
  const A = await loadArchLang();
  const source = typeof req.source === "string" ? req.source : "";
  const res = A.finish(source);
  return {
    source: typeof res?.source === "string" ? res.source : source,
    changed: Boolean(res?.changed),
    changes_count: Array.isArray(res?.changes) ? res.changes.length : 0,
  };
}

async function dispatch(req) {
  switch (req.op) {
    case "ping":
      return { ready: true };
    case "compile":
      return await handleCompile(req);
    case "compile_glb":
      return await handleCompileGlb(req);
    case "export":
      return await handleExport(req);
    case "finish":
      return await handleFinish(req);
    default:
      throw new Error(`Unknown op: ${String(req.op)}`);
  }
}

function sendResponse(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

async function main() {
  const rl = readline.createInterface({
    input: process.stdin,
    crlfDelay: Infinity,
  });

  for await (const line of rl) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let req;
    try {
      req = JSON.parse(trimmed);
    } catch (e) {
      sendResponse({ id: null, ok: false, error: `Invalid JSON: ${e.message}` });
      continue;
    }
    if (!req || typeof req !== "object" || Array.isArray(req)) {
      sendResponse({ id: null, ok: false, error: "Request must be a JSON object" });
      continue;
    }
    const id = req.id ?? null;
    try {
      const data = await dispatch(req);
      sendResponse({ id, ok: true, data });
    } catch (e) {
      process.stderr.write(`[archlang-worker] ${req.op} error: ${e?.stack || e}\n`);
      sendResponse({ id, ok: false, error: String(e?.message || e) });
    }
  }
}

main().catch((e) => {
  process.stderr.write(`[archlang-worker] fatal: ${e?.stack || e}\n`);
  process.exit(1);
});

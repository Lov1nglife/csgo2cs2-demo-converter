"use strict";

// Exports a single CS:GO (Source 1) round window into a DemoTracer v13 `.dtr`
// replay archive (`CSDTRPAK`) with embedded v12 (`CSDTRREC`) player tracks,
// plus a companion `.director.json` manifest for Phase 2 exact kill/smoke sync.
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const os = require("os");
const http = require("http");
const https = require("https");
const tls = require("tls");
const { execFileSync } = require("child_process");

const PAK_MAGIC = Buffer.from("CSDTRPAK", "ascii");
const REC_MAGIC = Buffer.from("CSDTRREC", "ascii");
const PAK_VERSION = 13;
const PAK_HEADER_BYTES = 64;
const REC_VERSION = 12;
const MANIFEST_ABI = 20;

const SECTION_SNAPSHOTS = 1;
const SECTION_TICK_METADATA = 2;
const SECTION_HIGH_FIDELITY_JSON = 4;
const SECTION_SUBTICKS = 5;
const SECTION_COMMAND_FRAMES = 6;
const SECTION_INPUT_HISTORY = 8;
const SECTION_SOURCE_STATE = 9;

const IN_ATTACK = 1n;
const IN_JUMP = 1n << 1n;
const IN_DUCK = 1n << 2n;
const IN_FORWARD = 1n << 3n;
const IN_BACK = 1n << 4n;
const IN_USE = 1n << 5n;
const IN_MOVELEFT = 1n << 9n;
const IN_MOVERIGHT = 1n << 10n;
const IN_ATTACK2 = 1n << 11n;
const IN_RELOAD = 1n << 13n;
const IN_SPEED = 1n << 16n;
const IN_LOOKATWEAPON = 0x800000000n;
const U64_MASK = (1n << 64n) - 1n;

const f32Buf = Buffer.allocUnsafe(4);
function f32Bits(value) {
  const n = Number.isFinite(value) ? value : 0;
  f32Buf.writeFloatLE(n, 0);
  return f32Buf.readUInt32LE(0);
}

function bitsToF32(bits) {
  f32Buf.writeUInt32LE(bits >>> 0, 0);
  return f32Buf.readFloatLE(0);
}

function sha256Bytes(buf) {
  return crypto.createHash("sha256").update(buf).digest();
}

function sha256Hex(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

function stringifyJsonWithBigInt(value, space = 2) {
  const raw = JSON.stringify(
    value,
    (_, v) => (typeof v === "bigint" ? `__BIGINT_${v.toString()}__` : v),
    space
  );
  return raw.replace(/"__BIGINT_(-?\d+)__"/g, "$1");
}

function writeUleb128U32(out, value) {
  let v = value >>> 0;
  while (true) {
    let b = v & 0x7f;
    v >>>= 7;
    if (v !== 0) b |= 0x80;
    out.push(b);
    if (v === 0) return;
  }
}

function writeUleb128U64(out, value) {
  let v = BigInt.asUintN(64, value);
  while (true) {
    let b = Number(v & 0x7fn);
    v >>= 7n;
    if (v !== 0n) b |= 0x80;
    out.push(b);
    if (v === 0n) return;
  }
}

function encodeDeltaU32Column(values) {
  if (values.length === 0) return Buffer.alloc(0);
  let prev = values[0] >>> 0;
  const head = Buffer.allocUnsafe(4);
  head.writeUInt32LE(prev, 0);
  const out = [];
  for (let i = 1; i < values.length; i++) {
    const cur = values[i] >>> 0;
    const deltaI32 = (cur - prev) | 0;
    const zz = ((deltaI32 << 1) ^ (deltaI32 >> 31)) >>> 0;
    writeUleb128U32(out, zz);
    prev = cur;
  }
  return Buffer.concat([head, Buffer.from(out)]);
}

function encodeDeltaU64Column(values) {
  if (values.length === 0) return Buffer.alloc(0);
  let prev = BigInt.asUintN(64, values[0]);
  const head = Buffer.allocUnsafe(8);
  head.writeBigUInt64LE(prev, 0);
  const out = [];
  for (let i = 1; i < values.length; i++) {
    const cur = BigInt.asUintN(64, values[i]);
    const deltaI64 = BigInt.asIntN(64, (cur - prev) & U64_MASK);
    const zz = BigInt.asUintN(64, (deltaI64 << 1n) ^ (deltaI64 >> 63n));
    writeUleb128U64(out, zz);
    prev = cur;
  }
  return Buffer.concat([head, Buffer.from(out)]);
}

function encodeDeltaU8Column(values) {
  if (values.length === 0) return Buffer.alloc(0);
  let prev = values[0] & 0xff;
  const head = Buffer.from([prev]);
  const out = [];
  for (let i = 1; i < values.length; i++) {
    const cur = values[i] & 0xff;
    const deltaU8 = (cur - prev) & 0xff;
    const deltaI8 = deltaU8 >= 128 ? deltaU8 - 256 : deltaU8;
    const zz = ((deltaU8 << 1) ^ (deltaI8 >> 7)) & 0xff;
    writeUleb128U32(out, zz);
    prev = cur;
  }
  return Buffer.concat([head, Buffer.from(out)]);
}

function isKnifeDefIndex(def) {
  return def === 42 || def === 59 || (def >= 500 && def <= 526);
}

function isExactNonStockKnifeDefIndex(def) {
  return def >= 500 && def <= 526;
}

function isGrenadeDefIndex(def) {
  return def >= 43 && def <= 48;
}

function normalizeWeaponDefIndex(def) {
  if (!Number.isInteger(def) || def <= 0 || def > 65535) return -1;
  return isKnifeDefIndex(def) ? 42 : def;
}

const CSGO_WEAPON_AMMO_DEFAULTS = {
  1:  { maxClip: 7,  maxReserve: 35 },  // deagle
  2:  { maxClip: 30, maxReserve: 120 }, // elite
  3:  { maxClip: 20, maxReserve: 100 }, // fiveseven
  4:  { maxClip: 20, maxReserve: 120 }, // glock
  7:  { maxClip: 30, maxReserve: 90 },  // ak47
  8:  { maxClip: 30, maxReserve: 90 },  // aug
  9:  { maxClip: 10, maxReserve: 30 },  // awp
  10: { maxClip: 25, maxReserve: 90 },  // famas
  11: { maxClip: 20, maxReserve: 90 },  // g3sg1
  13: { maxClip: 35, maxReserve: 90 },  // galilar
  14: { maxClip: 100, maxReserve: 200 }, // m249
  16: { maxClip: 30, maxReserve: 90 },  // m4a1
  17: { maxClip: 30, maxReserve: 100 }, // mac10
  19: { maxClip: 50, maxReserve: 100 }, // p90
  23: { maxClip: 30, maxReserve: 120 }, // mp5sd
  24: { maxClip: 25, maxReserve: 100 }, // ump45
  25: { maxClip: 7,  maxReserve: 32 },  // xm1014
  26: { maxClip: 64, maxReserve: 120 }, // bizon
  27: { maxClip: 5,  maxReserve: 32 },  // mag7
  28: { maxClip: 150, maxReserve: 300 }, // negev
  29: { maxClip: 7,  maxReserve: 32 },  // sawedoff
  30: { maxClip: 18, maxReserve: 90 },  // tec9
  32: { maxClip: 13, maxReserve: 52 },  // hkp2000
  33: { maxClip: 30, maxReserve: 120 }, // mp7
  34: { maxClip: 30, maxReserve: 120 }, // mp9
  35: { maxClip: 8,  maxReserve: 32 },  // nova
  36: { maxClip: 13, maxReserve: 26 },  // p250
  38: { maxClip: 20, maxReserve: 90 },  // scar20
  39: { maxClip: 30, maxReserve: 90 },  // sg556
  40: { maxClip: 10, maxReserve: 90 },  // ssg08
  60: { maxClip: 25, maxReserve: 75 },  // m4a1_silencer
  61: { maxClip: 12, maxReserve: 24 },  // usp_silencer
  63: { maxClip: 12, maxReserve: 12 },  // cz75a
  64: { maxClip: 8,  maxReserve: 8 }    // revolver
};

const ZOOMABLE_WEAPON_DEFS = new Set([8, 9, 11, 38, 39, 40]);

const WEAPON_DEF_TO_CS2_DESIGNER = {
  1: "weapon_deagle", 2: "weapon_elite", 3: "weapon_fiveseven", 4: "weapon_glock",
  7: "weapon_ak47", 8: "weapon_aug", 9: "weapon_awp", 10: "weapon_famas",
  11: "weapon_g3sg1", 13: "weapon_galilar", 14: "weapon_m249", 16: "weapon_m4a1",
  17: "weapon_mac10", 19: "weapon_p90", 23: "weapon_mp5sd", 24: "weapon_ump45",
  25: "weapon_xm1014", 26: "weapon_bizon", 27: "weapon_mag7", 28: "weapon_negev",
  29: "weapon_sawedoff", 30: "weapon_tec9", 32: "weapon_hkp2000", 33: "weapon_mp7",
  34: "weapon_mp9", 35: "weapon_nova", 36: "weapon_p250", 38: "weapon_scar20",
  39: "weapon_sg556", 40: "weapon_ssg08", 60: "weapon_m4a1_silencer", 61: "weapon_usp_silencer",
  63: "weapon_cz75a", 64: "weapon_revolver"
};

const PNG_MAGIC = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const MAX_AVATAR_PNG_BYTES = 16 * 1024;
function detectDefaultCs2Root() {
  const candidates = [];
  if (process.env.CS2_ROOT) candidates.push(process.env.CS2_ROOT);
  const vdfCandidates = [
    path.join(process.env["ProgramFiles(x86)"] || "C:\\Program Files (x86)", "Steam", "steamapps", "libraryfolders.vdf"),
    path.join(process.env.ProgramFiles || "C:\\Program Files", "Steam", "steamapps", "libraryfolders.vdf"),
    "C:\\Steam\\steamapps\\libraryfolders.vdf",
    "D:\\Steam\\steamapps\\libraryfolders.vdf",
    "E:\\Steam\\steamapps\\libraryfolders.vdf"
  ];
  for (const vdfPath of vdfCandidates) {
    try {
      if (!fs.existsSync(vdfPath)) continue;
      const txt = fs.readFileSync(vdfPath, "utf8");
      const re = /"path"\s+"([^"]+)"/g;
      let m;
      while ((m = re.exec(txt)) !== null) {
        const libRoot = m[1].replace(/\\\\/g, "\\");
        candidates.push(path.join(libRoot, "steamapps", "common", "Counter-Strike Global Offensive"));
      }
    } catch {}
  }
  for (const drv of ["C:", "D:", "E:", "F:", "G:", "H:"]) {
    candidates.push(
      path.join(drv + "\\", "Program Files (x86)", "Steam", "steamapps", "common", "Counter-Strike Global Offensive"),
      path.join(drv + "\\", "Program Files", "Steam", "steamapps", "common", "Counter-Strike Global Offensive"),
      path.join(drv + "\\", "Steam", "steamapps", "common", "Counter-Strike Global Offensive"),
      path.join(drv + "\\", "SteamLibrary", "steamapps", "common", "Counter-Strike Global Offensive"),
      path.join(drv + "\\", "Apps", "Steam", "steamapps", "common", "Counter-Strike Global Offensive")
    );
  }
  for (const c of candidates) {
    try {
      if (c && fs.existsSync(path.join(c, "game", "bin", "win64", "cs2.exe"))) return c;
    } catch {}
  }
  return path.join(process.env["ProgramFiles(x86)"] || "C:\\Program Files (x86)", "Steam", "steamapps", "common", "Counter-Strike Global Offensive");
}

function getDefaultCs2EconIndexPaths(cs2Root) {
  const root = cs2Root || detectDefaultCs2Root();
  return [
    path.join(root, "game", "csgo", "addons", "counterstrikesharp", "plugins", "DemoTracer", "cs2-lib-econ-index.v1.json"),
    path.join(root, "game", "csgo", "addons", "counterstrikesharp", "plugins", "BotRandomizer", "cs2-lib-econ-index.v1.json")
  ];
}

function loadEconIndex(customPath, cs2Root) {
  const candidates = [];
  if (customPath) candidates.push(customPath);
  candidates.push(...getDefaultCs2EconIndexPaths(cs2Root));
  for (const p of candidates) {
    try {
      if (!p || !fs.existsSync(p)) continue;
      const raw = JSON.parse(fs.readFileSync(p, "utf8"));
      const weaponPaintSet = new Set();
      for (const wp of raw.weapon_paints || []) {
        weaponPaintSet.add(`${Number(wp.weapon_defidx)}:${Number(wp.paint_kit)}`);
      }
      return {
        path: p,
        weaponPaintSet,
        paintKitSet: new Set((raw.paint_kit_ids || []).map(Number)),
        knifeDefSet: new Set((raw.knife_defidx || []).map(Number)),
        gloveDefSet: new Set((raw.glove_defidx || []).map(Number)),
        stickerIdSet: new Set((raw.sticker_ids || []).map(Number))
      };
    } catch {
      // ignore malformed candidate and try next
    }
  }
  return null;
}

function cleanCosmeticCustomName(rawName) {
  if (!rawName || typeof rawName !== "string") return null;
  const decoded = Buffer.from(rawName, "latin1").toString("utf8").replace(/\0.*$/, "");
  let cleaned = "";
  for (const ch of decoded.trim()) {
    const code = ch.codePointAt(0);
    if ((code >= 0x20 && code !== 0x7f) || ch === "\t") cleaned += ch;
  }
  cleaned = cleaned.trim().slice(0, 128).trim();
  return cleaned.length > 0 ? cleaned : null;
}

function decodeEconEntityCosmetic(ent) {
  if (!ent || !ent.props) return null;
  const sci = ent.props.DT_ScriptCreatedItem || {};
  const ee = ent.props.DT_EconEntity || {};
  const itemDef = Number(sci.m_iItemDefinitionIndex || 0) | 0;
  if (itemDef <= 0 || itemDef > 65535) return null;

  const entityQuality = sci.m_iEntityQuality !== undefined && sci.m_iEntityQuality !== null
    ? Number(sci.m_iEntityQuality)
    : null;
  const accountId = Number(sci.m_iAccountID || 0) >>> 0;
  const itemIdHigh = Number(sci.m_iItemIDHigh || 0) >>> 0;
  const itemIdLow = Number(sci.m_iItemIDLow || 0) >>> 0;
  const xuidHigh = Number(ee.m_OriginalOwnerXuidHigh || 0) >>> 0;
  const xuidLow = Number(ee.m_OriginalOwnerXuidLow || 0) >>> 0;
  const customName = cleanCosmeticCustomName(sci.m_szCustomName);

  let attrPaintKit = null;
  let attrSeed = null;
  let attrWear = null;
  let attrStatTrak = null;
  const stickersBySlot = new Map();

  for (const [tblName, tbl] of Object.entries(ent.props)) {
    if (!tblName.startsWith("DT_ScriptCreatedAttribute#") || !tbl) continue;
    const def = Number(tbl.m_iAttributeDefinitionIndex);
    if (!Number.isInteger(def) || def <= 0) continue;
    const rawU32 = tbl.m_iRawValue32 !== undefined && tbl.m_iRawValue32 !== null
      ? (Number(tbl.m_iRawValue32) >>> 0)
      : null;
    const flVal = typeof tbl.m_flValue === "number" && Number.isFinite(tbl.m_flValue)
      ? tbl.m_flValue
      : (rawU32 !== null ? bitsToF32(rawU32) : NaN);

    if (def === 6 && Number.isFinite(flVal) && flVal > 0) {
      attrPaintKit = Math.round(flVal);
    } else if (def === 7 && Number.isFinite(flVal) && flVal >= 0) {
      attrSeed = Math.round(flVal);
    } else if (def === 8 && Number.isFinite(flVal) && flVal >= 0 && flVal <= 1) {
      attrWear = flVal;
    } else if (def === 80) {
      const stVal = rawU32 !== null ? rawU32 : (Number.isFinite(flVal) && flVal >= 0 ? f32Bits(flVal) : null);
      if (stVal !== null && stVal >= 0 && stVal <= 100000000) attrStatTrak = stVal;
    } else if (def >= 113 && def <= 132) {
      const slot = Math.floor((def - 113) / 4);
      const sub = (def - 113) % 4;
      const cur = stickersBySlot.get(slot) || { slot, sticker_id: 0, wear: 0, offset_x: 0, offset_y: 0 };
      if (sub === 0) {
        const sid = rawU32 !== null && rawU32 > 0
          ? rawU32
          : (Number.isFinite(flVal) && flVal > 0 ? Math.round(flVal) : 0);
        if (sid > 0) cur.sticker_id = sid;
      } else if (sub === 1 && Number.isFinite(flVal)) {
        cur.wear = Math.max(0, Math.min(1, flVal));
      } else if (sub === 2 && Number.isFinite(flVal)) {
        cur.scale = flVal;
      } else if (sub === 3 && Number.isFinite(flVal)) {
        cur.rotation = flVal;
      }
      stickersBySlot.set(slot, cur);
    }
  }

  const fbKit = Number(ee.m_nFallbackPaintKit);
  const fbSeed = Number(ee.m_nFallbackSeed);
  const fbWear = Number(ee.m_flFallbackWear);
  const fbSt = Number(ee.m_nFallbackStatTrak);

  let paintKit = attrPaintKit !== null ? attrPaintKit : (Number.isInteger(fbKit) && fbKit > 0 ? fbKit : 0);
  let seed = attrSeed !== null ? attrSeed : (Number.isInteger(fbSeed) && fbSeed >= 0 ? fbSeed : 0);
  let wear = attrWear !== null ? attrWear : (Number.isFinite(fbWear) && fbWear >= 0 && fbWear <= 1 ? fbWear : 0);
  if (paintKit <= 0) {
    paintKit = 0;
    seed = 0;
    wear = 0;
  } else {
    seed = Math.max(0, seed >>> 0);
    wear = Number.isFinite(wear) ? Math.max(0, Math.min(1, wear)) : 0;
  }

  const stattrakCounter = attrStatTrak !== null
    ? attrStatTrak
    : (Number.isInteger(fbSt) && fbSt >= 0 ? fbSt : null);
  const quality = (entityQuality === 9 || stattrakCounter !== null) ? 9 : null;
  const originalOwnerSteamId = (xuidHigh > 0 || xuidLow > 0)
    ? ((BigInt(xuidHigh) << 32n) | BigInt(xuidLow))
    : null;
  const itemId = (itemIdHigh > 0 || itemIdLow > 0)
    ? ((BigInt(itemIdHigh) << 32n) | BigInt(itemIdLow))
    : null;
  const itemAccountId = accountId > 0 ? accountId : null;

  const stickers = [...stickersBySlot.values()]
    .filter(s => s.slot >= 0 && s.slot <= 4 && s.sticker_id > 0 && Number.isFinite(s.wear) && s.wear >= 0 && s.wear <= 1)
    .sort((a, b) => a.slot - b.slot);

  return {
    itemDef,
    paintKit,
    seed,
    wear,
    quality,
    stattrakCounter,
    originalOwnerSteamId,
    itemAccountId,
    itemId,
    customName,
    stickers
  };
}

function slugifyName(name, fallback) {
  const cleaned = String(name || "")
    .replace(/[^a-zA-Z0-9_-]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 32);
  return cleaned || fallback;
}

function clampFinite(v, fallback = 0) {
  return typeof v === "number" && Number.isFinite(v) ? v : fallback;
}

function normalizeAngleYaw(deg) {
  let a = clampFinite(deg, 0) % 360;
  if (a > 180) a -= 360;
  if (a < -180) a += 360;
  return a;
}

function normalizePitch(deg) {
  let p = clampFinite(deg, 0);
  if (p > 180) p -= 360;
  if (p > 89) p = 89;
  if (p < -89) p = -89;
  return p;
}

function sanitizeVelocity(v) {
  const x = clampFinite(v && v.x, 0);
  const y = clampFinite(v && v.y, 0);
  const z = clampFinite(v && v.z, 0);
  if (Math.abs(x) > 4096 || Math.abs(y) > 4096 || Math.abs(z) > 4096) {
    return [0, 0, 0];
  }
  return [x, y, z];
}

function safeProp(player, table, prop, fallback) {
  try {
    const val = player.getProp(table, prop);
    return val === undefined || val === null ? fallback : val;
  } catch {
    return fallback;
  }
}

const CROSS_ENGINE_GROUND_Z_LIFT = 0.5;
const CROSS_ENGINE_CROUCH_Z_LIFT = 0.25;
const BAKED_GROUND_SKIN_CLEARANCE = 0.0; // TickGroundProbe already records CS2 resting pawn.AbsOrigin.Z (includes 1/32 skin offset); extra +0.25 causes midair snaps and false landing viewmodel dips
const GROUND_CACHE_VERSION = 2;
const CS2_NATIVE_SMOKE_TICKS = 1412;
const CS2_VISUAL_CLEAR_SMOKE_TICKS = 1283; // 20.05s perceptual visual clear (~1.00s before server.dll 0x9d1b0f SetRenderAlpha(0) at 21.05s / 1347 ticks)
const SMART_SMOKE_CLEAR_LEAD_TICKS = 64;
const DEFAULT_CS2_ROOT = detectDefaultCs2Root();
const DEFAULT_CS2_MAPS_DIR = path.join(DEFAULT_CS2_ROOT, "game", "csgo", "maps");
const DEFAULT_GROUND_CACHE_DIR = path.resolve(__dirname, "..", "tools", "cs2-replay-cache", "ground-cache");

function round3(v) {
  const n = Math.round(Number(v || 0) * 1000) / 1000;
  return n === 0 ? 0 : n;
}

function groundQueryKey(x, y, refZ) {
  let qx = Math.round(x / 2) * 2;
  let qy = Math.round(y / 2) * 2;
  let qz = Math.round(refZ / 8) * 8;
  if (qx === 0) qx = 0;
  if (qy === 0) qy = 0;
  if (qz === 0) qz = 0;
  return `${qx}_${qy}_${qz}`;
}

function computeMapVpkSig(cs2MapsDir, mapName) {
  if (!cs2MapsDir || !mapName) return "";
  try {
    const cleanMap = String(mapName).trim();
    const wsMatch = cleanMap.match(/^(?:workshop[:/])?(\d{6,})$/);
    if (wsMatch) {
      const wsDir = path.resolve(cs2MapsDir, "..", "..", "..", "..", "..", "workshop", "content", "730", wsMatch[1]);
      if (fs.existsSync(wsDir)) {
        const entries = fs.readdirSync(wsDir).filter(f => /\.vpk$/i.test(f)).sort();
        const dirFile = entries.find(f => /_dir\.vpk$/i.test(f)) || entries[0];
        if (dirFile) {
          const st = fs.statSync(path.join(wsDir, dirFile));
          if (st.isFile()) return `${st.size}_${Math.floor(st.mtimeMs)}`;
        }
      }
      return "";
    }
    const vpkPath = path.join(cs2MapsDir, cleanMap.endsWith(".vpk") ? cleanMap : `${cleanMap}.vpk`);
    if (!fs.existsSync(vpkPath)) return "";
    const st = fs.statSync(vpkPath);
    if (!st.isFile()) return "";
    return `${st.size}_${Math.floor(st.mtimeMs)}`;
  } catch {
    return "";
  }
}

function defaultGroundCachePath(mapName) {
  const safeMap = slugifyName(String(mapName || "unknown").replace(/\.vpk$/i, ""), "unknown");
  return path.join(DEFAULT_GROUND_CACHE_DIR, `${safeMap}.json`);
}

function loadGroundCache(cachePath, mapName, vpkSig) {
  const empty = { version: GROUND_CACHE_VERSION, map: mapName, vpkSig: vpkSig || "", updatedAt: new Date().toISOString(), entries: {} };
  if (!cachePath || !fs.existsSync(cachePath)) return empty;
  try {
    const raw = fs.readFileSync(cachePath, "utf8").replace(/^\uFEFF/, "");
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || typeof parsed.entries !== "object" || parsed.entries === null) {
      return empty;
    }
    if (Number(parsed.version) !== GROUND_CACHE_VERSION) {
      return empty;
    }
    if (String(parsed.map || "") !== String(mapName || "")) {
      return empty;
    }
    if (vpkSig && String(parsed.vpkSig || "") !== vpkSig) {
      return empty;
    }
    const cleanEntries = {};
    for (const [k, v] of Object.entries(parsed.entries)) {
      if (v && v.hit === true && Number(v.pass) === 1 && Number.isFinite(v.z)) {
        const parts = k.split("_");
        const refZ = parts.length >= 3 ? Number(parts[2]) : NaN;
        if (Number.isFinite(refZ) && (v.z - refZ) > 12.0) {
          continue;
        }
      }
      cleanEntries[k] = v;
    }
    return {
      version: GROUND_CACHE_VERSION,
      map: mapName,
      vpkSig: vpkSig || String(parsed.vpkSig || ""),
      updatedAt: String(parsed.updatedAt || ""),
      entries: cleanEntries
    };
  } catch {
    return empty;
  }
}

function saveGroundCache(cachePath, cacheObj) {
  if (!cachePath) return;
  fs.mkdirSync(path.dirname(cachePath), { recursive: true });
  const outObj = {
    version: GROUND_CACHE_VERSION,
    map: cacheObj.map || "",
    vpkSig: cacheObj.vpkSig || "",
    updatedAt: new Date().toISOString(),
    entries: cacheObj.entries || {}
  };
  const tmp = `${cachePath}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, JSON.stringify(outObj, null, 2), "utf8");
  fs.renameSync(tmp, cachePath);
}

function extractTrackGroundPlan(rawRows, offset) {
  const n = rawRows.length;
  const xs = new Array(n);
  const ys = new Array(n);
  const baseZ = new Array(n);
  const baseVz = new Array(n);
  const isGrounded = new Array(n);
  const isCrouched = new Array(n);

  for (let i = 0; i < n; i++) {
    const r = rawRows[i].raw;
    xs[i] = r.origin[0] + offset[0];
    ys[i] = r.origin[1] + offset[1];
    baseZ[i] = round3(r.origin[2] + offset[2]);
    baseVz[i] = round3(r.velocity[2]);
    const grounded = ((r.entityFlags & 1) !== 0) && (r.moveType !== 9);
    isGrounded[i] = grounded ? 1 : 0;
    isCrouched[i] = (r.ducked || r.duckAmount > 0.5) ? 1 : 0;
  }

  const groundedRuns = [];
  let runStart = -1;
  for (let i = 0; i < n; i++) {
    if (!isGrounded[i]) {
      if (runStart !== -1) {
        groundedRuns.push([runStart, i - 1]);
        runStart = -1;
      }
      continue;
    }
    if (runStart === -1) {
      runStart = i;
    } else if (Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]) >= 64) {
      groundedRuns.push([runStart, i - 1]);
      runStart = i;
    }
  }
  if (runStart !== -1) {
    groundedRuns.push([runStart, n - 1]);
  }

  const cumXyDist = new Array(n).fill(0);
  const keyframes = [];
  for (const [rStart, rEnd] of groundedRuns) {
    cumXyDist[rStart] = 0;
    for (let i = rStart + 1; i <= rEnd; i++) {
      cumXyDist[i] = round3(cumXyDist[i - 1] + Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]));
    }
    const pushKf = idx => {
      const x = round3(xs[idx]);
      const y = round3(ys[idx]);
      const csgoZ = baseZ[idx];
      keyframes.push({
        snapIdx: idx,
        runStart: rStart,
        key: groundQueryKey(x, y, csgoZ),
        x,
        y,
        csgoZ,
        crouched: isCrouched[idx] === 1
      });
    };
    pushKf(rStart);
    let lastKfIdx = rStart;
    for (let i = rStart + 1; i < rEnd; i++) {
      const xyDistFromLast = cumXyDist[i] - cumXyDist[lastKfIdx];
      const dzStep = Math.abs(baseZ[i] - baseZ[i - 1]);
      const dzFromLast = Math.abs(baseZ[i] - baseZ[lastKfIdx]);
      if (
        xyDistFromLast >= 24 ||
        ((dzStep >= 0.35 || dzFromLast >= 1.5) && xyDistFromLast >= 8) ||
        dzFromLast >= 4.0
      ) {
        pushKf(i);
        lastKfIdx = i;
      }
    }
    if (rEnd > rStart) {
      pushKf(rEnd);
    }
  }

  return {
    snapCount: n,
    baseZ,
    baseVz,
    isGrounded,
    isCrouched,
    cumXyDist,
    groundedRuns,
    keyframes
  };
}

function computeBakedZAndVz(trackMeta, groundCacheEntries, groundZLift, crouchZLift) {
  const n = trackMeta.snapCount;
  const { baseZ, baseVz, isGrounded, isCrouched, cumXyDist, groundedRuns, keyframes } = trackMeta;
  const delta = new Array(n).fill(null);
  const floorZ = new Array(n).fill(null);

  let groundedSnaps = 0;
  let bakedGroundedSnaps = 0;
  let fallbackGroundedSnaps = 0;

  const kfsByRunStart = new Map();
  for (const kf of keyframes) {
    let arr = kfsByRunStart.get(kf.runStart);
    if (!arr) {
      arr = [];
      kfsByRunStart.set(kf.runStart, arr);
    }
    arr.push(kf);
  }

  for (const [rStart, rEnd] of groundedRuns) {
    const runLen = rEnd - rStart + 1;
    groundedSnaps += runLen;
    const runKfs = (kfsByRunStart.get(rStart) || []).slice().sort((a, b) => a.snapIdx - b.snapIdx);
    const rawValid = [];
    for (const kf of runKfs) {
      const entry = groundCacheEntries ? groundCacheEntries[kf.key] : null;
      if (
        entry &&
        entry.hit === true &&
        Number.isFinite(entry.z) &&
        (entry.z - kf.csgoZ) >= -36.0 &&
        (entry.z - kf.csgoZ) <= 24.0 &&
        !(Number(entry.pass) === 1 && (entry.z - kf.csgoZ) > 12.0) &&
        (entry.xyDrift === undefined || entry.xyDrift === null || entry.xyDrift <= 8.0)
      ) {
        rawValid.push({
          ...kf,
          cs2Z: entry.z,
          rawDelta: (entry.z + BAKED_GROUND_SKIN_CLEARANCE) - kf.csgoZ
        });
      }
    }

    let validKfs = rawValid;
    if (rawValid.length >= 3) {
      const dropped = new Set();
      for (let k = 1; k < rawValid.length - 1; k++) {
        const prev = rawValid[k - 1];
        const curr = rawValid[k];
        const next = rawValid[k + 1];
        const distSpan = cumXyDist[next.snapIdx] - cumXyDist[prev.snapIdx];
        if (distSpan <= 64) {
          const frac = distSpan > 1e-4
            ? (cumXyDist[curr.snapIdx] - cumXyDist[prev.snapIdx]) / distSpan
            : (curr.snapIdx - prev.snapIdx) / Math.max(1, next.snapIdx - prev.snapIdx);
          const expected = prev.rawDelta + frac * (next.rawDelta - prev.rawDelta);
          if (Math.abs(curr.rawDelta - expected) > 14.0) {
            dropped.add(k);
          }
        }
      }
      if (dropped.size > 0) {
        validKfs = rawValid.filter((_, idx) => !dropped.has(idx));
      }
    }

    // Reject contaminated tail/head endpoints (e.g., wall-adjacent ledge hit right before jump)
    while (validKfs.length >= 2) {
      const last = validKfs[validKfs.length - 1];
      const prev = validKfs[validKfs.length - 2];
      const dist = cumXyDist[last.snapIdx] - cumXyDist[prev.snapIdx];
      const csgoStep = Math.abs(last.csgoZ - prev.csgoZ);
      const deltaJump = Math.abs(last.rawDelta - prev.rawDelta);
      if (dist <= 48 && ((csgoStep <= 1.0 && deltaJump > 10.0) || deltaJump > 16.0)) {
        validKfs.pop();
      } else {
        break;
      }
    }
    while (validKfs.length >= 2) {
      const first = validKfs[0];
      const next = validKfs[1];
      const dist = cumXyDist[next.snapIdx] - cumXyDist[first.snapIdx];
      const csgoStep = Math.abs(next.csgoZ - first.csgoZ);
      const deltaJump = Math.abs(first.rawDelta - next.rawDelta);
      if (dist <= 48 && ((csgoStep <= 1.0 && deltaJump > 10.0) || deltaJump > 16.0)) {
        validKfs.shift();
      } else {
        break;
      }
    }

    if (validKfs.length === 0) {
      fallbackGroundedSnaps += runLen;
      for (let i = rStart; i <= rEnd; i++) {
        delta[i] = isCrouched[i] ? crouchZLift : groundZLift;
      }
      continue;
    }

    bakedGroundedSnaps += runLen;
    let kfCursor = 0;
    for (let i = rStart; i <= rEnd; i++) {
      let targetZ;
      if (i <= validKfs[0].snapIdx) {
        const kf0 = validKfs[0];
        targetZ = Math.abs(baseZ[i] - kf0.csgoZ) <= 0.5
          ? (kf0.cs2Z + BAKED_GROUND_SKIN_CLEARANCE)
          : (baseZ[i] + kf0.rawDelta);
      } else if (i >= validKfs[validKfs.length - 1].snapIdx) {
        const kfLast = validKfs[validKfs.length - 1];
        targetZ = Math.abs(baseZ[i] - kfLast.csgoZ) <= 0.5
          ? (kfLast.cs2Z + BAKED_GROUND_SKIN_CLEARANCE)
          : (baseZ[i] + kfLast.rawDelta);
      } else {
        while (kfCursor + 1 < validKfs.length && validKfs[kfCursor + 1].snapIdx < i) {
          kfCursor++;
        }
        const left = validKfs[kfCursor];
        const right = validKfs[kfCursor + 1];
        const dSpan = cumXyDist[right.snapIdx] - cumXyDist[left.snapIdx];
        const rawFrac = dSpan > 1e-4
          ? (cumXyDist[i] - cumXyDist[left.snapIdx]) / dSpan
          : (i - left.snapIdx) / Math.max(1, right.snapIdx - left.snapIdx);
        const frac = Math.max(0, Math.min(1, rawFrac));
        const cs2Diff = right.cs2Z - left.cs2Z;
        const csgoDiff = right.csgoZ - left.csgoZ;
        if (Math.abs(cs2Diff) <= 0.15 || (Math.abs(cs2Diff) <= 1.5 && Math.abs(csgoDiff) < 0.5)) {
          targetZ = left.cs2Z + frac * cs2Diff + BAKED_GROUND_SKIN_CLEARANCE;
        } else if (cs2Diff < -1.5 && Math.abs(csgoDiff) < 1.0) {
          const dropFrac = frac <= 0.7 ? 0 : (frac - 0.7) / 0.3;
          targetZ = left.cs2Z + dropFrac * cs2Diff + BAKED_GROUND_SKIN_CLEARANCE;
        } else {
          const zByDelta = baseZ[i] + (left.rawDelta + frac * (right.rawDelta - left.rawDelta));
          const zByDirect = left.cs2Z + frac * cs2Diff + BAKED_GROUND_SKIN_CLEARANCE;
          targetZ = Math.max(zByDelta, zByDirect);
        }
      }
      delta[i] = targetZ - baseZ[i];
      floorZ[i] = targetZ;
    }

    if (runLen >= 3) {
      let work = new Array(runLen);
      for (let k = 0; k < runLen; k++) work[k] = delta[rStart + k];

      // Exclude brief landing-settle head ticks (e.g. first grounded tick slightly above floor)
      // so negative landing-settle deltas don't smear downward into subsequent settled floor ticks.
      let smoothStart = 0;
      const maxHeadCheck = Math.min(4, runLen - 2);
      while (
        smoothStart < maxHeadCheck &&
        (baseZ[rStart + smoothStart] - baseZ[rStart + smoothStart + 1]) > 0.4 &&
        work[smoothStart] < work[smoothStart + 1] - 0.35
      ) {
        smoothStart++;
      }

      const smoothLen = runLen - smoothStart;
      if (smoothLen >= 5) {
        for (let pass = 0; pass < 2; pass++) {
          const nextWork = work.slice();
          for (let k = smoothStart + 2; k <= runLen - 3; k++) {
            nextWork[k] =
              (work[k - 2] + 2 * work[k - 1] + 3 * work[k] + 2 * work[k + 1] + work[k + 2]) / 9;
          }
          nextWork[smoothStart + 1] =
            (work[smoothStart] + 2 * work[smoothStart + 1] + work[smoothStart + 2]) / 4;
          nextWork[runLen - 2] =
            (work[runLen - 3] + 2 * work[runLen - 2] + work[runLen - 1]) / 4;
          work = nextWork;
        }
      }
      const maxDeltaStep = 1.2;
      for (let k = smoothStart + 1; k < runLen; k++) {
        const diff = work[k] - work[k - 1];
        if (diff > maxDeltaStep) work[k] = work[k - 1] + maxDeltaStep;
        else if (diff < -maxDeltaStep) work[k] = work[k - 1] - maxDeltaStep;
      }
      for (let k = runLen - 2; k >= smoothStart; k--) {
        const diff = work[k] - work[k + 1];
        if (diff > maxDeltaStep) work[k] = work[k + 1] + maxDeltaStep;
        else if (diff < -maxDeltaStep) work[k] = work[k + 1] - maxDeltaStep;
      }
      for (let k = 0; k < runLen; k++) {
        if (floorZ[rStart + k] !== null) {
          const minFloorDelta = (floorZ[rStart + k] - 0.15) - baseZ[rStart + k];
          if (work[k] < minFloorDelta) work[k] = minFloorDelta;
        }
        delta[rStart + k] = work[k];
      }
    }
  }

  const getSettledLandingDelta = startIdx => {
    let idx = startIdx;
    let steps = 0;
    while (
      steps < 4 &&
      idx + 1 < n &&
      delta[idx + 1] !== null &&
      (baseZ[idx] - baseZ[idx + 1]) > 0.4 &&
      delta[idx] < delta[idx + 1] - 0.35
    ) {
      idx++;
      steps++;
    }
    return delta[idx];
  };

  // Smoothly blend Z delta across non-grounded (airborne / ladder) intervals
  let idx = 0;
  while (idx < n) {
    if (delta[idx] !== null) {
      idx++;
      continue;
    }
    const gapStart = idx;
    while (idx < n && delta[idx] === null) idx++;
    const gapEnd = idx - 1;
    const prevIdx = gapStart - 1;
    const nextIdx = idx < n ? idx : -1;
    const hasPrev = prevIdx >= 0 && delta[prevIdx] !== null;
    const hasNext = nextIdx >= 0 && delta[nextIdx] !== null;
    const prevDelta = hasPrev ? delta[prevIdx] : 0;
    const nextDelta = hasNext ? getSettledLandingDelta(nextIdx) : 0;
    for (let g = gapStart; g <= gapEnd; g++) {
      if (hasPrev && hasNext) {
        const frac = (g - prevIdx) / (nextIdx - prevIdx);
        delta[g] = prevDelta + frac * (nextDelta - prevDelta);
      } else if (hasPrev) {
        delta[g] = prevDelta;
      } else if (hasNext) {
        delta[g] = nextDelta;
      } else {
        delta[g] = 0;
      }
    }
  }

  const newZ = new Array(n);
  const newVz = new Array(n);
  let sumAbsDelta = 0;
  let maxAbsDelta = 0;
  for (let i = 0; i < n; i++) {
    newZ[i] = baseZ[i] + delta[i];
    if (isGrounded[i]) {
      const ad = Math.abs(delta[i]);
      sumAbsDelta += ad;
      if (ad > maxAbsDelta) maxAbsDelta = ad;
    }
    newVz[i] = baseVz[i];
  }

  return {
    newZ,
    newVz,
    stats: {
      groundedSnaps,
      bakedGroundedSnaps,
      fallbackGroundedSnaps,
      sumAbsDelta,
      maxAbsDelta
    }
  };
}

const KTRACK_MAGIC = Buffer.from("CSKT", "ascii");
const KTRACK_VERSION = 1;
const KTRACK_HEADER_BYTES = 16;
const KTRACK_PLAYER_HDR_BYTES = 16;
const KTRACK_SAMPLE_BYTES = 32;

function computeKinematicVelocities(xs, ys, zs, flagsArr) {
  const n = xs.length;
  const vx = new Float32Array(n);
  const vy = new Float32Array(n);
  const vz = new Float32Array(n);

  const isAlive = i => (flagsArr[i] & 16) !== 0;
  const isOnGround = i => (flagsArr[i] & 1) !== 0;
  const stepValid = (a, b) => {
    if (!isAlive(a) || !isAlive(b)) return false;
    const dxy = Math.hypot(xs[b] - xs[a], ys[b] - ys[a]);
    const dz = Math.abs(zs[b] - zs[a]);
    return dxy <= 40.0 && dz <= 64.0;
  };

  for (let i = 0; i < n; i++) {
    if (!isAlive(i)) continue;
    const hasPrev = i > 0 && stepValid(i - 1, i);
    const hasNext = i + 1 < n && stepValid(i, i + 1);
    let rvx = 0;
    let rvy = 0;
    let rvz = 0;
    if (hasPrev && hasNext) {
      rvx = (xs[i + 1] - xs[i - 1]) * 32.0;
      rvy = (ys[i + 1] - ys[i - 1]) * 32.0;
      rvz = (zs[i + 1] - zs[i - 1]) * 32.0;
    } else if (hasNext) {
      rvx = (xs[i + 1] - xs[i]) * 64.0;
      rvy = (ys[i + 1] - ys[i]) * 64.0;
      rvz = (zs[i + 1] - zs[i]) * 64.0;
    } else if (hasPrev) {
      rvx = (xs[i] - xs[i - 1]) * 64.0;
      rvy = (ys[i] - ys[i - 1]) * 64.0;
      rvz = (zs[i] - zs[i - 1]) * 64.0;
    }
    const xySpd = Math.hypot(rvx, rvy);
    if (xySpd > 360.0) {
      const s = 360.0 / xySpd;
      rvx *= s;
      rvy *= s;
    }
    vx[i] = rvx;
    vy[i] = rvy;
    vz[i] = isOnGround(i) ? 0.0 : Math.max(-600.0, Math.min(350.0, rvz));
  }
  return { vx, vy, vz };
}

function buildKinematicPlayerSamples(track) {
  const n = track.snapshots.length;
  const xs = new Float64Array(n);
  const ys = new Float64Array(n);
  const zs = new Float64Array(n);
  const duckAmt = new Float32Array(n);
  const flagsArr = new Uint8Array(n);
  const aliveFlags = track.ktrackAlive || [];

  for (let i = 0; i < n; i++) {
    const s = track.snapshots[i];
    xs[i] = s.origin[0];
    ys[i] = s.origin[1];
    zs[i] = s.origin[2];
    duckAmt[i] = Math.max(0, Math.min(1, Number(s.duckAmount || 0)));
    const alive = aliveFlags[i] !== undefined ? Boolean(aliveFlags[i]) : true;
    const onGround = (s.entityFlags & 1) !== 0 && (s.moveType & 0xff) !== 9;
    let f = 0;
    if (onGround) f |= 1;
    if (s.ducked) f |= 2;
    if (s.ducking) f |= 4;
    if ((s.moveType & 0xff) === 9) f |= 8;
    if (alive) f |= 16;
    flagsArr[i] = f;
  }

  // Repair 1..8-tick GOTV / stale-packet freeze-then-jump bursts along active tracks
  for (let i = 2; i < n - 1; i++) {
    if ((flagsArr[i - 2] & 16) === 0 || (flagsArr[i - 1] & 16) === 0 || (flagsArr[i] & 16) === 0) {
      continue;
    }
    const prevStep = Math.hypot(xs[i - 1] - xs[i - 2], ys[i - 1] - ys[i - 2]);
    const curStep = Math.hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]);
    if (prevStep <= 1.0 || curStep >= 0.02) continue;

    let j = i;
    while (
      j + 1 < n - 1 &&
      (flagsArr[j + 1] & 16) !== 0 &&
      (j - i + 1) < 8 &&
      Math.hypot(xs[j + 1] - xs[i - 1], ys[j + 1] - ys[i - 1]) < 0.05
    ) {
      j++;
    }
    if (j + 1 >= n || (flagsArr[j + 1] & 16) === 0) continue;

    const kStall = j - i + 1;
    const nextStep = Math.hypot(xs[j + 1] - xs[i - 1], ys[j + 1] - ys[i - 1]);
    const minJump = Math.max(1.8 * prevStep, (kStall + 1) * Math.min(prevStep, 12.0) * 0.55);
    const maxJump = Math.max(40.0, (kStall + 1) * 18.0);
    if (nextStep > minJump && nextStep <= maxJump) {
      const span = (j + 1) - (i - 1);
      for (let m = i; m <= j; m++) {
        const frac = (m - (i - 1)) / span;
        xs[m] = xs[i - 1] + (xs[j + 1] - xs[i - 1]) * frac;
        ys[m] = ys[i - 1] + (ys[j + 1] - ys[i - 1]) * frac;
        zs[m] = zs[i - 1] + (zs[j + 1] - zs[i - 1]) * frac;
      }
      i = j;
    }
  }

  const { vx, vy, vz } = computeKinematicVelocities(xs, ys, zs, flagsArr);
  return { steamId: track.steamId, sampleCount: n, xs, ys, zs, vx, vy, vz, duckAmt, flagsArr };
}

function writeKinematicTrackFile(ktrackPath, tracks) {
  let maxSamples = 0;
  let totalBytes = KTRACK_HEADER_BYTES;
  const playersData = [];
  for (const tr of tracks) {
    const pd = buildKinematicPlayerSamples(tr);
    playersData.push(pd);
    if (pd.sampleCount > maxSamples) maxSamples = pd.sampleCount;
    totalBytes += KTRACK_PLAYER_HDR_BYTES + pd.sampleCount * KTRACK_SAMPLE_BYTES;
  }

  const out = Buffer.alloc(totalBytes);
  KTRACK_MAGIC.copy(out, 0);
  out.writeUInt32LE(KTRACK_VERSION, 4);
  out.writeUInt32LE(maxSamples >>> 0, 8);
  out.writeUInt32LE(playersData.length >>> 0, 12);

  let pos = KTRACK_HEADER_BYTES;
  for (const pd of playersData) {
    out.writeBigUInt64LE(pd.steamId, pos);
    out.writeInt32LE(0, pos + 8);
    out.writeUInt32LE(pd.sampleCount >>> 0, pos + 12);
    pos += KTRACK_PLAYER_HDR_BYTES;
    for (let i = 0; i < pd.sampleCount; i++) {
      out.writeFloatLE(pd.xs[i], pos);
      out.writeFloatLE(pd.ys[i], pos + 4);
      out.writeFloatLE(pd.zs[i], pos + 8);
      out.writeFloatLE(pd.vx[i], pos + 12);
      out.writeFloatLE(pd.vy[i], pos + 16);
      out.writeFloatLE(pd.vz[i], pos + 20);
      out.writeFloatLE(pd.duckAmt[i], pos + 24);
      out.writeUInt8(pd.flagsArr[i], pos + 28);
      out[pos + 29] = 0;
      out[pos + 30] = 0;
      out[pos + 31] = 0;
      pos += KTRACK_SAMPLE_BYTES;
    }
  }

  fs.mkdirSync(path.dirname(ktrackPath), { recursive: true });
  const tmp = `${ktrackPath}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, out);
  fs.renameSync(tmp, ktrackPath);
  return { ktrackPath, players: playersData.length, tickCount: maxSamples, bytes: out.length };
}

function rebakeKinematicTrackFile(ktrackPath, newZBySteam64) {
  if (!ktrackPath || !fs.existsSync(ktrackPath) || !newZBySteam64 || newZBySteam64.size === 0) {
    return false;
  }
  const buf = fs.readFileSync(ktrackPath);
  if (buf.length < KTRACK_HEADER_BYTES || !buf.subarray(0, 4).equals(KTRACK_MAGIC)) {
    return false;
  }
  const ver = buf.readUInt32LE(4);
  if (ver !== KTRACK_VERSION) return false;
  const playerCount = buf.readUInt32LE(12);
  let pos = KTRACK_HEADER_BYTES;
  let updatedPlayers = 0;

  for (let p = 0; p < playerCount; p++) {
    if (pos + KTRACK_PLAYER_HDR_BYTES > buf.length) break;
    const steamStr = buf.readBigUInt64LE(pos).toString();
    const sampleCount = buf.readUInt32LE(pos + 12);
    pos += KTRACK_PLAYER_HDR_BYTES;
    const bodyBytes = sampleCount * KTRACK_SAMPLE_BYTES;
    if (pos + bodyBytes > buf.length) break;

    const newZ = newZBySteam64.get(steamStr);
    if (newZ && newZ.length === sampleCount) {
      const xs = new Float64Array(sampleCount);
      const ys = new Float64Array(sampleCount);
      const zs = new Float64Array(sampleCount);
      const flagsArr = new Uint8Array(sampleCount);
      for (let i = 0; i < sampleCount; i++) {
        const sOff = pos + i * KTRACK_SAMPLE_BYTES;
        xs[i] = buf.readFloatLE(sOff);
        ys[i] = buf.readFloatLE(sOff + 4);
        zs[i] = newZ[i];
        flagsArr[i] = buf.readUInt8(sOff + 28);
      }
      const { vz } = computeKinematicVelocities(xs, ys, zs, flagsArr);
      for (let i = 0; i < sampleCount; i++) {
        const sOff = pos + i * KTRACK_SAMPLE_BYTES;
        buf.writeFloatLE(zs[i], sOff + 8);
        buf.writeFloatLE(vz[i], sOff + 20);
      }
      updatedPlayers++;
    }
    pos += bodyBytes;
  }

  if (updatedPlayers > 0) {
    const tmp = `${ktrackPath}.tmp.${process.pid}`;
    fs.writeFileSync(tmp, buf);
    fs.renameSync(tmp, ktrackPath);
    return true;
  }
  return false;
}

function patchPlayerRecSnapshotZAndVz(recBytes, resourcePath, newZ, newVz) {
  if (!recBytes.subarray(0, 8).equals(REC_MAGIC)) throw new Error(`${resourcePath}: bad rec magic`);
  const ver = recBytes.readUInt32LE(8);
  if (ver !== REC_VERSION) throw new Error(`${resourcePath}: version ${ver} != ${REC_VERSION}`);
  const tickCount = recBytes.readUInt32LE(33);
  if (newZ.length !== tickCount + 1 || newVz.length !== tickCount + 1) {
    throw new Error(`${resourcePath}: rebake length mismatch (${newZ.length} vs ${tickCount + 1})`);
  }

  let pos = 53;
  const mapLen = recBytes.readUInt16LE(pos); pos += 2 + mapLen;
  const nameLen = recBytes.readUInt16LE(pos); pos += 2 + nameLen;
  const sectionCount = recBytes.readUInt32LE(pos); pos += 4;

  for (let i = 0; i < sectionCount; i++) {
    const hdrOff = pos;
    const id = recBytes.readUInt32LE(pos);
    const sver = recBytes.readUInt32LE(pos + 4);
    const count = recBytes.readUInt32LE(pos + 16);
    const clen = Number(recBytes.readBigUInt64LE(pos + 28));
    pos += 36;
    const bodyStart = pos;
    const body = recBytes.subarray(bodyStart, bodyStart + clen);
    if (body.length !== clen) throw new Error(`${resourcePath}: truncated section ${id}`);
    pos += clen;

    if (id === SECTION_SNAPSHOTS) {
      if (sver !== 2 || count !== tickCount + 1) {
        throw new Error(`${resourcePath}: bad snapshots section (${sver}, ${count})`);
      }
      const st = { pos: 0 };
      const noop = () => {};
      readDeltaU32ColumnStrict(body, st, count, "snap_x", noop);
      readDeltaU32ColumnStrict(body, st, count, "snap_y", noop);
      const col2Start = st.pos;
      readDeltaU32ColumnStrict(body, st, count, "snap_z", noop);
      const col2End = st.pos;
      readDeltaU32ColumnStrict(body, st, count, "snap_vx", noop);
      readDeltaU32ColumnStrict(body, st, count, "snap_vy", noop);
      const col5Start = st.pos;
      readDeltaU32ColumnStrict(body, st, count, "snap_vz", noop);
      const col5End = st.pos;

      const newCol2 = encodeDeltaU32Column(newZ.map(f32Bits));
      const newCol5 = encodeDeltaU32Column(newVz.map(f32Bits));
      const newBody = Buffer.concat([
        body.subarray(0, col2Start),
        newCol2,
        body.subarray(col2End, col5Start),
        newCol5,
        body.subarray(col5End)
      ]);
      const newHdr = Buffer.from(recBytes.subarray(hdrOff, bodyStart));
      newHdr.writeBigUInt64LE(BigInt(newBody.length), 20);
      newHdr.writeBigUInt64LE(BigInt(newBody.length), 28);
      return Buffer.concat([
        recBytes.subarray(0, hdrOff),
        newHdr,
        newBody,
        recBytes.subarray(bodyStart + clen)
      ]);
    }
  }
  throw new Error(`${resourcePath}: missing SECTION_SNAPSHOTS`);
}

function readDtrContainerResources(dtrPath) {
  const buf = fs.readFileSync(dtrPath);
  if (buf.length < PAK_HEADER_BYTES || !buf.subarray(0, 8).equals(PAK_MAGIC)) {
    throw new Error(`Bad CSDTRPAK magic: ${dtrPath}`);
  }
  const idxOffset = Number(buf.readBigUInt64LE(16));
  const idxLen = Number(buf.readBigUInt64LE(24));
  if (idxOffset < PAK_HEADER_BYTES || idxOffset + idxLen !== buf.length) {
    throw new Error(`Invalid index bounds in ${dtrPath}`);
  }
  const idxBytes = buf.subarray(idxOffset, idxOffset + idxLen);
  if (!sha256Bytes(idxBytes).equals(buf.subarray(32, 64))) {
    throw new Error(`DTR index SHA-256 mismatch in ${dtrPath}`);
  }
  const entries = JSON.parse(idxBytes.toString("utf8"));
  return entries.map(e => ({
    path: e.path,
    bytes: Buffer.from(buf.subarray(e.offset, e.offset + e.length))
  }));
}

function computeMoveAxesFromStep(preVel, postVel, yawDeg, onGround) {
  const DT = 1 / 64;
  const SV_FRICTION = 5.2;
  const SV_STOPSPEED = 80.0;
  const spd0 = Math.hypot(preVel[0], preVel[1]);
  const spd1 = Math.hypot(postVel[0], postVel[1]);

  let vFricX = preVel[0];
  let vFricY = preVel[1];
  if (onGround) {
    if (spd0 > 0.1) {
      const drop = Math.max(spd0, SV_STOPSPEED) * SV_FRICTION * DT;
      const newSpd = Math.max(0, spd0 - drop);
      const scale = newSpd / spd0;
      vFricX = preVel[0] * scale;
      vFricY = preVel[1] * scale;
    } else {
      vFricX = 0;
      vFricY = 0;
    }
  }

  const dvX = postVel[0] - vFricX;
  const dvY = postVel[1] - vFricY;
  const dvMag = Math.hypot(dvX, dvY);

  if ((spd1 < 1.5 && dvMag < 1.5) || (onGround && dvMag < 1.5 && spd1 < spd0 - 0.8)) {
    return { forwardMove: 0, leftMove: 0 };
  }

  let dirX;
  let dirY;
  if (dvMag >= 1.5) {
    dirX = dvX / dvMag;
    dirY = dvY / dvMag;
  } else if (spd1 >= 1.5) {
    dirX = postVel[0] / spd1;
    dirY = postVel[1] / spd1;
  } else {
    return { forwardMove: 0, leftMove: 0 };
  }

  const rad = (yawDeg * Math.PI) / 180;
  const fwdX = Math.cos(rad);
  const fwdY = Math.sin(rad);
  const leftX = -Math.sin(rad);
  const leftY = Math.cos(rad);
  const forwardMove = Math.max(-1, Math.min(1, dirX * fwdX + dirY * fwdY));
  const leftMove = Math.max(-1, Math.min(1, dirX * leftX + dirY * leftY));
  return { forwardMove, leftMove };
}

function buildSectionHeader(sectionId, sectionVersion, elementCount, payloadLen) {
  const h = Buffer.alloc(36);
  h.writeUInt32LE(sectionId >>> 0, 0);
  h.writeUInt32LE(sectionVersion >>> 0, 4);
  h.writeUInt8(0, 8); // codec = none
  h.writeUInt32LE(0, 12); // flags = 0
  h.writeUInt32LE(elementCount >>> 0, 16);
  h.writeBigUInt64LE(BigInt(payloadLen), 20);
  h.writeBigUInt64LE(BigInt(payloadLen), 28);
  return h;
}

function encodeRecString(text) {
  const utf8 = Buffer.from(String(text || ""), "utf8");
  const len = Buffer.allocUnsafe(2);
  len.writeUInt16LE(utf8.length, 0);
  return Buffer.concat([len, utf8]);
}

function encodePlayerRec(track) {
  const { snapshots, frames, subticks, weaponDefIndices, metaJsonBytes, map, playerName, round, side, steamId } = track;
  const tickCount = frames.length;
  if (tickCount < 1 || snapshots.length !== tickCount + 1) {
    throw new Error(`Player ${playerName} has invalid track counts (${tickCount} ticks, ${snapshots.length} snapshots)`);
  }

  // Section 1: MovementSnapshotV3 v2 (23 delta columns)
  const snapBody = Buffer.concat([
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.origin[0]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.origin[1]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.origin[2]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.velocity[0]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.velocity[1]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.velocity[2]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.pitch))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.yaw))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.roll))),
    encodeDeltaU32Column(snapshots.map(s => s.entityFlags >>> 0)),
    encodeDeltaU8Column(snapshots.map(s => s.moveType & 0xff)),
    encodeDeltaU64Column(snapshots.map(s => s.buttons)),
    encodeDeltaU64Column(snapshots.map(s => s.buttons1)),
    encodeDeltaU64Column(snapshots.map(s => s.buttons2)),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.duckAmount))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.duckSpeed))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.ladderNormal[0]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.ladderNormal[1]))),
    encodeDeltaU32Column(snapshots.map(s => f32Bits(s.ladderNormal[2]))),
    encodeDeltaU8Column(snapshots.map(s => s.ducked ? 1 : 0)),
    encodeDeltaU8Column(snapshots.map(s => s.ducking ? 1 : 0)),
    encodeDeltaU8Column(snapshots.map(s => s.desiresDuck ? 1 : 0)),
    encodeDeltaU8Column(snapshots.map(() => 255)) // actual_move_type
  ]);

  // Section 2: Tick metadata (tickCount * 8 bytes)
  const metaBody = Buffer.allocUnsafe(tickCount * 8);
  for (let i = 0; i < tickCount; i++) {
    metaBody.writeInt32LE(weaponDefIndices[i] | 0, i * 8);
    metaBody.writeUInt32LE(frames[i].numSubtick >>> 0, i * 8 + 4);
  }

  // Section 5: SubtickMoveV3 (subtickCount * 28 bytes)
  const subtickBody = Buffer.allocUnsafe(subticks.length * 28);
  for (let i = 0; i < subticks.length; i++) {
    const st = subticks[i];
    const off = i * 28;
    subtickBody.writeFloatLE(st.when, off);
    subtickBody.writeUInt32LE(st.button >>> 0, off + 4);
    subtickBody.writeFloatLE(st.pressed, off + 8);
    subtickBody.writeFloatLE(0, off + 12);
    subtickBody.writeFloatLE(0, off + 16);
    subtickBody.writeFloatLE(0, off + 20);
    subtickBody.writeFloatLE(0, off + 24);
  }

  // Section 6: CommandFrameV1 v2 (14 delta columns)
  const cmdBody = Buffer.concat([
    encodeDeltaU32Column(frames.map(f => f32Bits(f.forwardMove))),
    encodeDeltaU32Column(frames.map(f => f32Bits(f.leftMove))),
    encodeDeltaU32Column(frames.map(() => f32Bits(0))), // up_move
    encodeDeltaU32Column(frames.map(f => f32Bits(f.pitch))),
    encodeDeltaU32Column(frames.map(f => f32Bits(f.yaw))),
    encodeDeltaU32Column(frames.map(() => f32Bits(0))), // roll
    encodeDeltaU64Column(frames.map(f => f.buttons)),
    encodeDeltaU64Column(frames.map(f => f.buttons1)),
    encodeDeltaU64Column(frames.map(f => f.buttons2)),
    encodeDeltaU32Column(frames.map(() => 0)), // mouse_dx
    encodeDeltaU32Column(frames.map(() => 0)), // mouse_dy
    encodeDeltaU32Column(frames.map(() => 0xffffffff)), // weapon_select = -1
    encodeDeltaU32Column(frames.map(f => f.fields >>> 0)),
    encodeDeltaU8Column(frames.map(() => 0)) // left_hand_desired
  ]);

  // Section 8: Legacy input history placeholder (tickCount * 16 bytes)
  const histBody = Buffer.allocUnsafe(tickCount * 16);
  for (let i = 0; i < tickCount; i++) {
    const off = i * 16;
    histBody.writeInt32LE(-2147483648, off);
    histBody.writeInt32LE(-1, off + 4);
    histBody.writeInt32LE(-1, off + 8);
    histBody.writeUInt32LE(0, off + 12);
  }

  // Section 9: Compact source state v2 (empty)
  const sections = [
    { id: SECTION_SNAPSHOTS, ver: 2, count: tickCount + 1, body: snapBody },
    { id: SECTION_TICK_METADATA, ver: 1, count: tickCount, body: metaBody },
    { id: SECTION_SUBTICKS, ver: 1, count: subticks.length, body: subtickBody }
  ];
  if (metaJsonBytes.length > 0) {
    sections.push({ id: SECTION_HIGH_FIDELITY_JSON, ver: 1, count: 1, body: metaJsonBytes });
  }
  sections.push(
    { id: SECTION_COMMAND_FRAMES, ver: 2, count: tickCount, body: cmdBody },
    { id: SECTION_INPUT_HISTORY, ver: 1, count: tickCount, body: histBody },
    { id: SECTION_SOURCE_STATE, ver: 2, count: 0, body: Buffer.alloc(0) }
  );

  const headerFixed = Buffer.allocUnsafe(37);
  headerFixed.writeUInt32LE(REC_VERSION, 0);
  headerFixed.writeFloatLE(64.0, 4);
  headerFixed.writeUInt32LE(round >>> 0, 8);
  headerFixed.writeUInt8(side & 0xff, 12);
  headerFixed.writeUInt32LE(0, 13); // flags
  headerFixed.writeBigUInt64LE(steamId, 17);
  headerFixed.writeUInt32LE(tickCount >>> 0, 25);
  headerFixed.writeUInt32LE(subticks.length >>> 0, 29);
  headerFixed.writeUInt32LE(0, 33); // projectile_count

  const headerTail = Buffer.allocUnsafe(8);
  headerTail.writeUInt32LE(0, 0); // play_start_tick_index
  headerTail.writeUInt32LE(metaJsonBytes.length >>> 0, 4);

  const secCountBuf = Buffer.allocUnsafe(4);
  secCountBuf.writeUInt32LE(sections.length >>> 0, 0);

  const parts = [
    REC_MAGIC,
    headerFixed,
    headerTail,
    encodeRecString(map),
    encodeRecString(playerName),
    secCountBuf
  ];
  for (const s of sections) {
    parts.push(buildSectionHeader(s.id, s.ver, s.count, s.body.length), s.body);
  }
  return Buffer.concat(parts);
}

function writeDtrContainer(outPath, resources) {
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  let offset = BigInt(PAK_HEADER_BYTES);
  const indexEntries = [];
  const payloads = [];
  for (const res of resources) {
    indexEntries.push({
      path: res.path,
      offset,
      length: BigInt(res.bytes.length),
      sha256: sha256Hex(res.bytes)
    });
    payloads.push(res.bytes);
    offset += BigInt(res.bytes.length);
  }
  const indexJson = stringifyJsonWithBigInt(indexEntries, 0);
  const indexBytes = Buffer.from(indexJson, "utf8");
  const indexHash = sha256Bytes(indexBytes);

  const pakHeader = Buffer.alloc(PAK_HEADER_BYTES);
  PAK_MAGIC.copy(pakHeader, 0);
  pakHeader.writeUInt32LE(PAK_VERSION, 8);
  pakHeader.writeUInt32LE(PAK_HEADER_BYTES, 12);
  pakHeader.writeBigUInt64LE(offset, 16);
  pakHeader.writeBigUInt64LE(BigInt(indexBytes.length), 24);
  indexHash.copy(pakHeader, 32);

  fs.writeFileSync(outPath, Buffer.concat([pakHeader, ...payloads, indexBytes]));
}

// --- Strict Independent Verifier (mirrors DtrArchive.cs + DtrReplayReader*.cs) ---
function readUleb128U32Strict(buf, state, name) {
  let val = 0;
  for (let i = 0; i < 5; i++) {
    if (state.pos >= buf.length) throw new Error(`EOF in u32 varint ${name}`);
    const b = buf[state.pos++];
    if (i === 4 && (b & 0xf0) !== 0) throw new Error(`${name} varint overflows uint32`);
    val |= (b & 0x7f) << (i * 7);
    if ((b & 0x80) === 0) {
      if (i > 0 && b === 0) throw new Error(`${name} varint not canonical`);
      return val >>> 0;
    }
  }
  throw new Error(`${name} varint too long`);
}

function readUleb128U64Strict(buf, state, name) {
  let val = 0n;
  for (let i = 0; i < 10; i++) {
    if (state.pos >= buf.length) throw new Error(`EOF in u64 varint ${name}`);
    const b = buf[state.pos++];
    if (i === 9 && (b & 0xfe) !== 0) throw new Error(`${name} varint overflows uint64`);
    val |= BigInt(b & 0x7f) << BigInt(i * 7);
    if ((b & 0x80) === 0) {
      if (i > 0 && b === 0) throw new Error(`${name} varint not canonical`);
      return val;
    }
  }
  throw new Error(`${name} varint too long`);
}

function readDeltaU32ColumnStrict(buf, state, count, name, onVal) {
  if (count === 0) return;
  if (state.pos + 4 > buf.length) throw new Error(`EOF head ${name}`);
  let prev = buf.readUInt32LE(state.pos);
  state.pos += 4;
  onVal(0, prev);
  for (let i = 1; i < count; i++) {
    const zz = readUleb128U32Strict(buf, state, name);
    const delta = ((zz >>> 1) ^ -(zz & 1)) | 0;
    prev = (prev + delta) >>> 0;
    onVal(i, prev);
  }
}

function readDeltaU64ColumnStrict(buf, state, count, name) {
  if (count === 0) return;
  if (state.pos + 8 > buf.length) throw new Error(`EOF head ${name}`);
  let prev = buf.readBigUInt64LE(state.pos);
  state.pos += 8;
  for (let i = 1; i < count; i++) {
    const zz = readUleb128U64Strict(buf, state, name);
    const delta = (zz >> 1n) ^ -(zz & 1n);
    prev = BigInt.asUintN(64, prev + delta);
  }
}

function readDeltaU8ColumnStrict(buf, state, count, name, onVal) {
  if (count === 0) return;
  if (state.pos + 1 > buf.length) throw new Error(`EOF head ${name}`);
  let prev = buf[state.pos++];
  if (onVal) onVal(0, prev);
  for (let i = 1; i < count; i++) {
    const enc = readUleb128U32Strict(buf, state, name);
    if (enc > 255) throw new Error(`${name} u8 delta > 255`);
    const delta = ((enc >> 1) ^ -(enc & 1)) & 0xff;
    prev = (prev + delta) & 0xff;
    if (onVal) onVal(i, prev);
  }
}

function verifyPlayerRecStrict(recBytes, resourcePath) {
  if (!recBytes.subarray(0, 8).equals(REC_MAGIC)) throw new Error(`${resourcePath}: bad rec magic`);
  const ver = recBytes.readUInt32LE(8);
  if (ver !== REC_VERSION) throw new Error(`${resourcePath}: version ${ver} != ${REC_VERSION}`);
  const tickRate = recBytes.readFloatLE(12);
  if (!Number.isFinite(tickRate) || tickRate <= 0) throw new Error(`${resourcePath}: invalid tick_rate`);
  const side = recBytes.readUInt8(20);
  if (![0, 2, 3].includes(side)) throw new Error(`${resourcePath}: invalid side ${side}`);
  const tickCount = recBytes.readUInt32LE(33);
  const subtickCount = recBytes.readUInt32LE(37);
  const projectileCount = recBytes.readUInt32LE(41);
  const playStart = recBytes.readUInt32LE(45);
  const metaJsonLen = recBytes.readUInt32LE(49);
  if (tickCount > 0 && playStart >= tickCount) throw new Error(`${resourcePath}: playStart >= tickCount`);

  let pos = 53;
  const mapLen = recBytes.readUInt16LE(pos); pos += 2 + mapLen;
  const nameLen = recBytes.readUInt16LE(pos); pos += 2 + nameLen;
  const sectionCount = recBytes.readUInt32LE(pos); pos += 4;
  const seen = new Set();
  let sumSubticks = 0;

  for (let i = 0; i < sectionCount; i++) {
    const id = recBytes.readUInt32LE(pos);
    const sver = recBytes.readUInt32LE(pos + 4);
    const codec = recBytes.readUInt8(pos + 8);
    if (recBytes[pos + 9] !== 0 || recBytes.readUInt16LE(pos + 10) !== 0 || recBytes.readUInt32LE(pos + 12) !== 0) {
      throw new Error(`${resourcePath}: non-zero section header padding/flags`);
    }
    const count = recBytes.readUInt32LE(pos + 16);
    const ulen = Number(recBytes.readBigUInt64LE(pos + 20));
    const clen = Number(recBytes.readBigUInt64LE(pos + 28));
    pos += 36;
    if (codec !== 0 || ulen !== clen) throw new Error(`${resourcePath}: codec=${codec} ulen=${ulen} clen=${clen}`);
    if (seen.has(id)) throw new Error(`${resourcePath}: duplicate section ${id}`);
    seen.add(id);
    const body = recBytes.subarray(pos, pos + clen);
    if (body.length !== clen) throw new Error(`${resourcePath}: truncated section ${id}`);
    pos += clen;

    if (id === SECTION_SNAPSHOTS) {
      if (sver !== 2 || count !== tickCount + 1) throw new Error(`${resourcePath}: bad snapshot header`);
      const st = { pos: 0 };
      const checkF32 = (_, bits) => { if (!Number.isFinite(bitsToF32(bits))) throw new Error(`${resourcePath}: non-finite snapshot float`); };
      for (let k = 0; k < 9; k++) readDeltaU32ColumnStrict(body, st, count, `snap_f${k}`, checkF32);
      readDeltaU32ColumnStrict(body, st, count, "entity_flags", () => {});
      readDeltaU8ColumnStrict(body, st, count, "move_type");
      readDeltaU64ColumnStrict(body, st, count, "buttons");
      readDeltaU64ColumnStrict(body, st, count, "buttons1");
      readDeltaU64ColumnStrict(body, st, count, "buttons2");
      for (let k = 0; k < 5; k++) readDeltaU32ColumnStrict(body, st, count, `snap_f2_${k}`, checkF32);
      const checkBool = (_, v) => { if (v > 1) throw new Error(`${resourcePath}: duck byte ${v} > 1`); };
      readDeltaU8ColumnStrict(body, st, count, "ducked", checkBool);
      readDeltaU8ColumnStrict(body, st, count, "ducking", checkBool);
      readDeltaU8ColumnStrict(body, st, count, "desires_duck", checkBool);
      readDeltaU8ColumnStrict(body, st, count, "actual_move_type");
      if (st.pos !== body.length) throw new Error(`${resourcePath}: trailing bytes in snapshots`);
    } else if (id === SECTION_TICK_METADATA) {
      if (sver !== 1 || count !== tickCount || ulen !== tickCount * 8) throw new Error(`${resourcePath}: bad tick meta`);
      for (let t = 0; t < tickCount; t++) {
        const w = body.readInt32LE(t * 8);
        const ns = body.readUInt32LE(t * 8 + 4);
        if (w < -1 || ns > 36) throw new Error(`${resourcePath}: bad tick meta row ${t}`);
        sumSubticks += ns;
      }
    } else if (id === SECTION_SUBTICKS) {
      if (sver !== 1 || count !== subtickCount || ulen !== subtickCount * 28) throw new Error(`${resourcePath}: bad subticks`);
      for (let s = 0; s < subtickCount; s++) {
        const w = body.readFloatLE(s * 28);
        if (!Number.isFinite(w) || w >= 1.0) throw new Error(`${resourcePath}: invalid subtick when=${w}`);
      }
    } else if (id === SECTION_HIGH_FIDELITY_JSON) {
      if (sver !== 1 || count !== 1 || ulen !== metaJsonLen) throw new Error(`${resourcePath}: bad hifi section`);
      const hf = JSON.parse(body.toString("utf8"));
      if (hf.schema_version !== 5) throw new Error(`${resourcePath}: hifi schema != 5`);
      for (const inv of hf.inventory_snapshots || []) {
        if (!inv.steam_id || !Number.isInteger(inv.tick_index) || inv.tick_index < 0 || inv.tick_index >= tickCount || inv.armor_value < 0 || inv.armor_value > 100 || (inv.gear_acquired & ~7) !== 0) {
          throw new Error(`${resourcePath}: invalid inventory snapshot`);
        }
        for (const it of inv.weapon_def_counts || []) {
          if (it.weapon_def_index <= 0 || it.weapon_def_index > 65535 || it.count <= 0 || it.count > 64) {
            throw new Error(`${resourcePath}: invalid inventory item ${JSON.stringify(it)}`);
          }
        }
      }
    } else if (id === SECTION_COMMAND_FRAMES) {
      if (sver !== 2 || count !== tickCount) throw new Error(`${resourcePath}: bad cmd section`);
      const st = { pos: 0 };
      const checkF32 = (_, bits) => { if (!Number.isFinite(bitsToF32(bits))) throw new Error(`${resourcePath}: non-finite cmd float`); };
      for (let k = 0; k < 6; k++) readDeltaU32ColumnStrict(body, st, count, `cmd_f${k}`, checkF32);
      readDeltaU64ColumnStrict(body, st, count, "cmd_b0");
      readDeltaU64ColumnStrict(body, st, count, "cmd_b1");
      readDeltaU64ColumnStrict(body, st, count, "cmd_b2");
      readDeltaU32ColumnStrict(body, st, count, "mdx", () => {});
      readDeltaU32ColumnStrict(body, st, count, "mdy", () => {});
      readDeltaU32ColumnStrict(body, st, count, "wsel", () => {});
      readDeltaU32ColumnStrict(body, st, count, "fields", (_, v) => {
        if ((v & ~0xbf) !== 0) throw new Error(`${resourcePath}: invalid cmd fields 0x${v.toString(16)}`);
      });
      readDeltaU8ColumnStrict(body, st, count, "lhd", (_, v) => {
        if (v > 1) throw new Error(`${resourcePath}: invalid left_hand_desired ${v}`);
      });
      if (st.pos !== body.length) throw new Error(`${resourcePath}: trailing bytes in command frames`);
    } else if (id === SECTION_INPUT_HISTORY) {
      if (sver !== 1 || count !== tickCount || ulen !== tickCount * 16) throw new Error(`${resourcePath}: bad input history`);
    } else if (id === SECTION_SOURCE_STATE) {
      if (sver !== 2 || count !== 0 || ulen !== 0) throw new Error(`${resourcePath}: bad source state`);
    }
  }
  if (pos !== recBytes.length) throw new Error(`${resourcePath}: trailing bytes after sections`);
  if (sumSubticks !== subtickCount) throw new Error(`${resourcePath}: subtick sum ${sumSubticks} != ${subtickCount}`);
  for (const reqId of [SECTION_SNAPSHOTS, SECTION_TICK_METADATA, SECTION_SUBTICKS, SECTION_INPUT_HISTORY, SECTION_SOURCE_STATE]) {
    if (!seen.has(reqId)) throw new Error(`${resourcePath}: missing required section ${reqId}`);
  }
  return { tickCount, subtickCount };
}

function verifyDtrContainerStrict(dtrPath) {
  const buf = fs.readFileSync(dtrPath);
  if (buf.length < PAK_HEADER_BYTES || !buf.subarray(0, 8).equals(PAK_MAGIC)) {
    throw new Error("Bad CSDTRPAK magic");
  }
  const ver = buf.readUInt32LE(8);
  const hdrSize = buf.readUInt32LE(12);
  if (ver !== PAK_VERSION || hdrSize !== PAK_HEADER_BYTES) {
    throw new Error(`Unsupported DTR header version=${ver} hdrSize=${hdrSize}`);
  }
  const idxOffset = Number(buf.readBigUInt64LE(16));
  const idxLen = Number(buf.readBigUInt64LE(24));
  if (idxOffset < PAK_HEADER_BYTES || idxOffset + idxLen !== buf.length) {
    throw new Error(`Invalid index bounds offset=${idxOffset} len=${idxLen} total=${buf.length}`);
  }
  const idxBytes = buf.subarray(idxOffset, idxOffset + idxLen);
  if (!sha256Bytes(idxBytes).equals(buf.subarray(32, 64))) {
    throw new Error("DTR index SHA-256 mismatch");
  }
  const entries = JSON.parse(idxBytes.toString("utf8"));
  const allowedKeys = new Set(["path", "offset", "length", "sha256"]);
  const byPath = new Map();
  for (const e of entries) {
    for (const k of Object.keys(e)) {
      if (!allowedKeys.has(k)) throw new Error(`Unmapped index key: ${k}`);
    }
    const data = buf.subarray(e.offset, e.offset + e.length);
    if (sha256Hex(data) !== e.sha256) throw new Error(`Checksum mismatch: ${e.path}`);
    byPath.set(e.path, data);
  }
  if (!byPath.has("manifest.json") || !byPath.has("library.json")) {
    throw new Error("Missing manifest.json or library.json");
  }
  const manifestText = byPath.get("manifest.json").toString("utf8");
  if (/"(?:steam_id|original_owner_steam_id|item_id)":\s*"/.test(manifestText)) {
    throw new Error("steam_id/item_id must be JSON integer, not string");
  }
  const manifest = JSON.parse(manifestText);
  if (manifest.format_version !== PAK_VERSION || manifest.abi !== MANIFEST_ABI) {
    throw new Error(`Manifest version/abi mismatch: ${manifest.format_version}/${manifest.abi}`);
  }
  let cosmeticFileCount = 0;
  let totalTicks = 0;
  let totalSubticks = 0;
  for (const f of manifest.files) {
    const recBytes = byPath.get(f.path);
    if (!recBytes) throw new Error(`Manifest references missing resource ${f.path}`);
    if (!["t", "ct"].includes(f.side)) throw new Error(`Invalid side ${f.side}`);
    if (f.cosmetics) {
      cosmeticFileCount++;
      const wSeen = new Set();
      for (const w of f.cosmetics.weapons || []) {
        if (wSeen.has(w.weapon_def_index)) throw new Error(`Duplicate cosmetic weapon_def_index ${w.weapon_def_index} on ${f.player_name}`);
        wSeen.add(w.weapon_def_index);
        if (w.paint_kit === 0 && (w.seed !== 0 || w.wear !== 0)) {
          throw new Error(`Unpainted weapon ${w.weapon_def_index} on ${f.player_name} must have seed=0, wear=0`);
        }
      }
      if (f.cosmetics.knife && f.cosmetics.knife.paint_kit === 0 &&
          (f.cosmetics.knife.seed !== 0 || f.cosmetics.knife.wear !== 0)) {
        throw new Error(`Vanilla knife on ${f.player_name} must have seed=0, wear=0`);
      }
    }
    const stats = verifyPlayerRecStrict(recBytes, f.path);
    totalTicks += stats.tickCount;
    totalSubticks += stats.subtickCount;
  }
  let avatarCount = 0;
  for (const av of manifest.avatar_overrides || []) {
    if (!av.steam_id || av.format !== "png" || !av.path) {
      throw new Error(`Invalid avatar_override entry: ${JSON.stringify(av)}`);
    }
    const png = byPath.get(av.path);
    if (!png) throw new Error(`Missing avatar resource: ${av.path}`);
    if (png.length <= 8 || png.length > MAX_AVATAR_PNG_BYTES || !png.subarray(0, 8).equals(PNG_MAGIC)) {
      throw new Error(`Invalid PNG or exceeds 16 KiB: ${av.path} (${png.length} bytes)`);
    }
    if (av.bytes !== png.length || sha256Hex(png) !== String(av.sha256 || "").toLowerCase()) {
      throw new Error(`Avatar byte count or sha256 mismatch: ${av.path}`);
    }
    avatarCount++;
  }
  return {
    fileCount: manifest.files.length,
    roundCount: manifest.rounds.length,
    cosmeticFileCount,
    avatarCount,
    totalTicks,
    totalSubticks,
    map: manifest.map
  };
}

function parseCliArgs(argv) {
  const args = {
    demo: "",
    round: 0,
    out: "",
    director: "",
    targetMap: "",
    dtrMap: "",
    patchDtrMap: "",
    avatarsDir: path.resolve(__dirname, "..", "tools", "cs2-replay-cache", "avatars"),
    noAvatars: false,
    fetchSteamAvatars: false,
    cosmeticOverride: "",
    econIndex: "",
    offsetX: 0,
    offsetY: 0,
    offsetZ: 0,
    groundZLift: CROSS_ENGINE_GROUND_Z_LIFT,
    crouchZLift: CROSS_ENGINE_CROUCH_Z_LIFT,
    groundCache: "",
    noGroundCache: false,
    cs2Root: "",
    cs2MapsDir: "",
    groundQueriesOut: "",
    rebakeDtr: "",
    groundQueries: "",
    mergeProbeResults: "",
    smokeMode: "smart",
    smokeModeExplicit: false,
    matchCsgoSmokeDuration: true,
    tailSeconds: 2.0,
    clipStartTick: 0,
    clipEndTick: 0,
    roundFreezeEndTick: 0,
    roundEndTick: 0,
    srcTickRate: 0,
    sourceMap: "",
    scoreCt: 0,
    scoreT: 0,
    cleanCs2Demo: "",
    verify: false,
    verifyOnly: ""
  };
  for (let i = 2; i < argv.length; i++) {
    const k = argv[i];
    if (k === "--verify") args.verify = true;
    else if (k === "--verify-only") args.verifyOnly = argv[++i] || "";
    else if (k === "--clean-cs2-demo") args.cleanCs2Demo = argv[++i] || "";
    else if (k === "--demo") args.demo = argv[++i] || "";
    else if (k === "--round") args.round = parseInt(argv[++i], 10) || 0;
    else if (k === "--out") args.out = argv[++i] || "";
    else if (k === "--director") args.director = argv[++i] || "";
    else if (k === "--target-map") args.targetMap = (argv[++i] || "").trim();
    else if (k === "--dtr-map") args.dtrMap = (argv[++i] || "").trim();
    else if (k === "--patch-dtr-map") args.patchDtrMap = (argv[++i] || "").trim();
    else if (k === "--avatars-dir") args.avatarsDir = argv[++i] || args.avatarsDir;
    else if (k === "--no-avatars") args.noAvatars = true;
    else if (k === "--fetch-steam-avatars") args.fetchSteamAvatars = true;
    else if (k === "--cosmetic-override") args.cosmeticOverride = argv[++i] || "";
    else if (k === "--econ-index") args.econIndex = argv[++i] || "";
    else if (k === "--offset-x") args.offsetX = Number(argv[++i]) || 0;
    else if (k === "--offset-y") args.offsetY = Number(argv[++i]) || 0;
    else if (k === "--offset-z") args.offsetZ = Number(argv[++i]) || 0;
    else if (k === "--ground-z-lift") args.groundZLift = clampFinite(Number(argv[++i]), CROSS_ENGINE_GROUND_Z_LIFT);
    else if (k === "--crouch-z-lift") args.crouchZLift = clampFinite(Number(argv[++i]), CROSS_ENGINE_CROUCH_Z_LIFT);
    else if (k === "--ground-cache") args.groundCache = argv[++i] || "";
    else if (k === "--no-ground-cache") args.noGroundCache = true;
    else if (k === "--cs2-root") args.cs2Root = argv[++i] || "";
    else if (k === "--cs2-maps-dir") args.cs2MapsDir = argv[++i] || "";
    else if (k === "--ground-queries-out") args.groundQueriesOut = argv[++i] || "";
    else if (k === "--rebake-dtr") args.rebakeDtr = argv[++i] || "";
    else if (k === "--ground-queries") args.groundQueries = argv[++i] || "";
    else if (k === "--merge-probe-results") args.mergeProbeResults = argv[++i] || "";
    else if (k === "--smoke-mode") {
      const m = String(argv[++i] || "").trim().toLowerCase();
      if (!["smart", "csgo18", "cs2native"].includes(m)) {
        throw new Error(`Invalid --smoke-mode value: ${m} (expected smart|csgo18|cs2native)`);
      }
      args.smokeMode = m;
      args.smokeModeExplicit = true;
    }
    else if (k === "--no-match-smoke-duration") {
      args.matchCsgoSmokeDuration = false;
      if (!args.smokeModeExplicit) args.smokeMode = "cs2native";
    }
    else if (k === "--tail-seconds") args.tailSeconds = clampFinite(Number(argv[++i]), 2.0);
    else if (k === "--clip-start-tick") args.clipStartTick = Math.max(0, parseInt(argv[++i], 10) || 0);
    else if (k === "--clip-end-tick") args.clipEndTick = Math.max(0, parseInt(argv[++i], 10) || 0);
    else if (k === "--round-freeze-end-tick") args.roundFreezeEndTick = Math.max(0, parseInt(argv[++i], 10) || 0);
    else if (k === "--round-end-tick") args.roundEndTick = Math.max(0, parseInt(argv[++i], 10) || 0);
    else if (k === "--src-tick-rate") args.srcTickRate = Math.max(0, Number(argv[++i]) || 0);
    else if (k === "--source-map") args.sourceMap = (argv[++i] || "").trim();
    else if (k === "--score-ct") args.scoreCt = Math.max(0, parseInt(argv[++i], 10) || 0);
    else if (k === "--score-t") args.scoreT = Math.max(0, parseInt(argv[++i], 10) || 0);
    else throw new Error(`Unknown argument: ${k}`);
  }
  args.matchCsgoSmokeDuration = args.smokeMode !== "cs2native";
  args.cs2Root = args.cs2Root || DEFAULT_CS2_ROOT;
  args.cs2MapsDir = args.cs2MapsDir || path.join(args.cs2Root, "game", "csgo", "maps");
  return args;
}

function selectPrimaryMatchSpan(matchAnnouncements, roundEnds) {
  const sortedAnn = [...(matchAnnouncements || [])].sort((a, b) => a.tick - b.tick);
  const valid = sortedAnn.filter(announcement => {
    const nextScoringRoundEnd = roundEnds.find(round => round.tick >= announcement.tick);
    if (nextScoringRoundEnd) {
      return nextScoringRoundEnd.roundsPlayed <= 1 && (nextScoringRoundEnd.ct + nextScoringRoundEnd.t) <= 1;
    }
    return roundEnds.length === 0 && announcement.roundsPlayed <= 1 && (announcement.ct + announcement.t) <= 1;
  });
  if (valid.length === 0) {
    return { startTick: null, nextClusterTick: Number.POSITIVE_INFINITY };
  }

  const clusters = [];
  for (const ann of valid) {
    const prev = clusters[clusters.length - 1];
    const hasRoundEndBetween = prev && roundEnds.some(r => r.tick >= prev.latestTick && r.tick < ann.tick);
    if (!prev || hasRoundEndBetween) {
      clusters.push({ firstTick: ann.tick, latestTick: ann.tick });
    } else {
      prev.latestTick = ann.tick;
    }
  }

  let bestIdx = 0;
  let bestRoundCount = -1;
  for (let i = 0; i < clusters.length; i += 1) {
    const spanStart = clusters[i].latestTick;
    const spanEnd = i + 1 < clusters.length ? clusters[i + 1].firstTick : Number.POSITIVE_INFINITY;
    const count = roundEnds.filter(r => r.tick >= spanStart && r.tick < spanEnd).length;
    if (count >= bestRoundCount) {
      bestRoundCount = count;
      bestIdx = i;
    }
  }

  return {
    startTick: clusters[bestIdx].latestTick,
    nextClusterTick: bestIdx + 1 < clusters.length ? clusters[bestIdx + 1].firstTick : Number.POSITIVE_INFINITY
  };
}

function locateRoundWindow(roundsData, targetRound) {
  const { startTick: selectedStartTick, nextClusterTick } = selectPrimaryMatchSpan(
    roundsData.matchAnnouncements,
    roundsData.roundEnds
  );
  let effectiveMatchStartTick = selectedStartTick;
  if (effectiveMatchStartTick === null) {
    const firstRoundStart = roundsData.roundStarts.length > 0 ? roundsData.roundStarts[0] : null;
    const firstRoundEnd = roundsData.roundEnds.length > 0 ? roundsData.roundEnds[0] : null;
    const demoStartedMidRoundOne =
      (firstRoundEnd && (!firstRoundStart || firstRoundEnd.tick < firstRoundStart.tick) && firstRoundEnd.roundsPlayed <= 1) ||
      (firstRoundStart && firstRoundStart.roundsPlayed >= 1);
    if (demoStartedMidRoundOne) {
      effectiveMatchStartTick = 0;
    } else if (firstRoundStart) {
      effectiveMatchStartTick = firstRoundStart.tick;
    } else if (roundsData.roundFreezeEnds.length > 0) {
      effectiveMatchStartTick = roundsData.roundFreezeEnds[0].tick;
    }
  }
  const matchRoundEnds = effectiveMatchStartTick === null
    ? roundsData.roundEnds
    : roundsData.roundEnds.filter(r => r.tick >= effectiveMatchStartTick && r.tick < nextClusterTick);
  const effectiveMatchEndTick = matchRoundEnds.length > 0
    ? matchRoundEnds[matchRoundEnds.length - 1].tick
    : (nextClusterTick < Number.POSITIVE_INFINITY ? nextClusterTick - 1 : null);
  let matchKills = (roundsData.allKills || []).filter(k =>
    (effectiveMatchStartTick === null || k.tick >= effectiveMatchStartTick) &&
    (effectiveMatchEndTick === null || k.tick <= effectiveMatchEndTick)
  );
  let boundary = effectiveMatchStartTick;
  if (effectiveMatchStartTick !== null) {
    const prev = [...roundsData.roundStarts].reverse().find(r => r.tick <= effectiveMatchStartTick);
    if (prev) boundary = prev.tick;
  }
  const candidates = roundsData.roundStarts.filter(r =>
    (boundary === null || r.tick >= boundary) &&
    r.tick < nextClusterTick &&
    (effectiveMatchEndTick === null || r.tick <= effectiveMatchEndTick)
  );

  let highestRp = -1;
  const abortedIntervals = [];
  const starts = [];
  for (let i = 0; i < candidates.length; i++) {
    const rs = candidates[i];
    const nextRs = candidates[i + 1];
    const ivEnd = nextRs ? nextRs.tick : Number.POSITIVE_INFINITY;
    const hasEnd = matchRoundEnds.some(r => r.tick > rs.tick && r.tick < ivEnd);
    const hasKill = matchKills.some(k => k.tick >= rs.tick && k.tick < ivEnd);
    const isAborted = !hasEnd && (rs.roundsPlayed < highestRp || (nextRs && nextRs.roundsPlayed <= rs.roundsPlayed) || (nextRs && !hasKill));
    if (isAborted) {
      if (nextRs) abortedIntervals.push({ start: rs.tick, end: nextRs.tick });
      continue;
    }
    starts.push(rs);
    highestRp = Math.max(highestRp, rs.roundsPlayed);
  }
  if (abortedIntervals.length > 0) {
    const isAbortedTick = tick => abortedIntervals.some(iv => tick >= iv.start && tick < iv.end);
    matchKills = matchKills.filter(k => !isAbortedTick(k.tick));
  }
  const firstRecordedRoundStartTick = starts.length > 0 ? starts[0].tick : Number.POSITIVE_INFINITY;
  const firstOfficialTimelineTick = Math.min(
    matchKills.length > 0 ? matchKills[0].tick : Number.POSITIVE_INFINITY,
    matchRoundEnds.length > 0 ? matchRoundEnds[0].tick : Number.POSITIVE_INFINITY
  );
  if (effectiveMatchStartTick !== null && firstOfficialTimelineTick < firstRecordedRoundStartTick) {
    starts.unshift({ tick: effectiveMatchStartTick, ct: 0, t: 0, roundsPlayed: 0, recovered: true });
  }
  const freezeEnds = roundsData.roundFreezeEnds.filter(r =>
    (boundary === null || r.tick >= boundary) &&
    r.tick < nextClusterTick &&
    (effectiveMatchEndTick === null || r.tick <= effectiveMatchEndTick)
  );

  const idx = targetRound - 1;
  if (idx < 0 || idx >= starts.length) {
    throw new Error(`Requested round ${targetRound} out of range (found ${starts.length} rounds)`);
  }
  const startTick = starts[idx].tick;
  const nextStartTick = starts[idx + 1] ? starts[idx + 1].tick : Number.POSITIVE_INFINITY;
  const freeze = freezeEnds.find(r => r.tick >= startTick && r.tick < nextStartTick);
  const freezeEndTick = freeze ? freeze.tick : startTick;
  const endObj = matchRoundEnds.find(r => r.tick >= freezeEndTick && r.tick < nextStartTick);
  const endTick = endObj ? endObj.tick : Math.min(nextStartTick - 1, freezeEndTick + 128 * 115);
  return {
    roundNumber: targetRound,
    startTick,
    freezeEndTick,
    endTick,
    scoreCt: Number(starts[idx].ct || 0),
    scoreT: Number(starts[idx].t || 0)
  };
}

async function parseDemoPass(demoBytes, filterFn, utilityFilterFn = null, stopAfterTick = 0) {
  const { DemoFile } = require("demofile");
  const uFilter = utilityFilterFn || filterFn;
  const demo = new DemoFile();
  const matchAnnouncements = [];
  const roundStarts = [];
  const roundFreezeEnds = [];
  const roundEnds = [];
  const allKills = [];
  const tickSamples = new Map(); // tick -> Map<steam64Str, sample>
  const eventsByTick = {
    fires: new Map(), // `${tick}|${steam64}` -> weapon
    jumps: new Set(), // `${tick}|${steam64}`
    zooms: new Set(),
    reloads: new Set(),
    deaths: [],
    hurts: [],
    blinds: [],
    bombs: [],
    smokes: [],
    smokeExpiries: [],
    flashes: [],
    hes: [],
    infernos: [],
    decoys: []
  };
  const cosmeticEvidence = new Map(); // steam64 -> { sawStockKnife, knife, glove, weaponsByDef, stockWeapons }
  const projectileTracks = new Map(); // `${e.index}:${e.serialNum}` -> tracked projectile
  const lastAmmoByPlayerWeapon = new Map(); // `${steam64}|${weaponDef}` -> `${clip1}|${reserve}`
  const ammoChangesRaw = [];
  const observedMaxAmmo = new Map(); // weaponDef -> { maxClip, maxReserve }
  const seenWorldWeapons = new Set();
  const droppedWeaponsRaw = [];
  const worldWeaponActiveTracks = new Map();
  const worldWeaponFlights = [];
  const entityWeaponDrops = [];
  const entityWeaponPickups = [];
  const worldWeaponRests = [];
  const entityCosmeticBest = new Map(); // entKey -> { score, data }
  const weaponInstanceRuns = new Map(); // `${steam64}|${normDef}` -> Array<{ firstTick, lastTick, entKey }>
  let teamNameCt = "";
  let teamNameT = "";

  const flushWorldWeaponRest = (entKey, wt) => {
    if (!wt || wt.owned || !wt.designer || !Array.isArray(wt.lastPos)) return;
    const rest = wt.lastPos;
    const lastT = wt.lastTick ?? wt.firstTick;
    const rate = demo.tickRate || 128;
    const minRestTicks = Math.round(rate * 0.125);
    let landTick = null;
    const pts = Array.isArray(wt.pts) ? wt.pts : [];
    for (let pi = pts.length - 1; pi >= 0; pi--) {
      const p = pts[pi];
      if (Math.hypot(p[1] - rest[0], p[2] - rest[1]) <= 36 && Math.abs(p[3] - rest[2]) <= 12) {
        landTick = p[0];
      } else {
        break;
      }
    }
    const isSettled = wt.firstSettleTick != null || (landTick != null && (lastT - landTick) >= minRestTicks);
    if (!isSettled) return;
    const minSpawnDelay = Math.round(rate * 0.25);
    const rawSettle = landTick ?? wt.firstSettleTick ?? lastT;
    const settleTick = Math.min(lastT, Math.max(wt.firstTick + minSpawnDelay, rawSettle));
    worldWeaponRests.push({
      firstTick: wt.firstTick,
      settleTick,
      lastTick: lastT,
      def: wt.def | 0,
      designer: wt.designer,
      entKey,
      firstPos: wt.pos0 || rest,
      restPos: rest
    });
  };

  if (filterFn) {
    // Isolate _ST_m_Attributes_32 element tables into distinct DT_ScriptCreatedAttribute#NNN
    // names without modifying node_modules so baselines & dropped skins preserve all slots.
    const origGatherProps = demo.entities._gatherProps.bind(demo.entities);
    demo.entities._gatherProps = function patchedGatherProps(table, excludes) {
      if (!table || typeof table.netTableName !== "string" || !/m_Attributes/i.test(table.netTableName)) {
        return origGatherProps(table, excludes);
      }
      const flattened = [];
      for (let index = 0; index < table.props.length; ++index) {
        const prop = table.props[index];
        if (prop.type === 5) return origGatherProps(table, excludes);
        const single = origGatherProps({ ...table, props: [prop] }, excludes);
        if (prop.type === 6 && /^\d+$/.test(prop.varName)) {
          const slotTableName = `DT_ScriptCreatedAttribute#${prop.varName}`;
          for (const fp of single) {
            if (fp.table && fp.table.netTableName === "DT_ScriptCreatedAttribute") {
              fp.table = { ...fp.table, netTableName: slotTableName };
            }
          }
        }
        flattened.push(...single);
      }
      return flattened.sort(({ collapsible: a }, { collapsible: b }) => (a ? 1 : 0) - (b ? 1 : 0));
    };
  }

  function getCosmeticBucket(s64) {
    let b = cosmeticEvidence.get(s64);
    if (!b) {
      b = {
        sawStockKnife: false,
        knife: null,
        knifeScore: -1,
        glove: null,
        gloveScore: -1,
        weaponsByDef: new Map(),
        stockWeapons: new Set()
      };
      cosmeticEvidence.set(s64, b);
    }
    return b;
  }

  function recordCosmeticEntity(s64, ent, isWearable) {
    const dec = decodeEconEntityCosmetic(ent);
    if (!dec) return;
    const ownerBonus = dec.originalOwnerSteamId && dec.originalOwnerSteamId.toString() === s64 ? 1000 : 0;
    const richness =
      ownerBonus +
      (dec.paintKit > 0 ? 100 : 0) +
      dec.stickers.length * 10 +
      (dec.customName ? 5 : 0) +
      (dec.stattrakCounter !== null ? 3 : 0);
    const b = getCosmeticBucket(s64);

    if (isWearable) {
      if (dec.paintKit > 0 && dec.itemDef >= 4725 && dec.itemDef <= 5035 && richness > b.gloveScore) {
        b.glove = dec;
        b.gloveScore = richness;
      }
      return;
    }

    if (isGrenadeDefIndex(dec.itemDef) || dec.itemDef === 49 || dec.itemDef === 31) return;

    if (isKnifeDefIndex(dec.itemDef)) {
      if (!isExactNonStockKnifeDefIndex(dec.itemDef)) {
        b.sawStockKnife = true;
      } else if (richness > b.knifeScore) {
        b.knife = dec;
        b.knifeScore = richness;
      }
      return;
    }

    const normDef = normalizeWeaponDefIndex(dec.itemDef);
    if (normDef <= 0) return;
    if (dec.paintKit === 0 && dec.stickers.length === 0 && !dec.customName && dec.stattrakCounter === null) {
      b.stockWeapons.add(normDef);
      return;
    }
    const prev = b.weaponsByDef.get(normDef);
    if (!prev || richness > prev.score) {
      b.weaponsByDef.set(normDef, { score: richness, data: dec });
    }
  }

  function recordEntityCosmeticBest(entKey, ent) {
    if (!entKey || !ent) return;
    const dec = decodeEconEntityCosmetic(ent);
    if (!dec) return;
    const score =
      (dec.paintKit > 0 ? 100 : 0) +
      dec.stickers.length * 10 +
      (dec.customName ? 5 : 0) +
      (dec.stattrakCounter !== null ? 3 : 0) +
      (dec.originalOwnerSteamId ? 2 : 0) +
      (dec.itemId ? 1 : 0);
    const prev = entityCosmeticBest.get(entKey);
    if (!prev || score > prev.score) {
      entityCosmeticBest.set(entKey, { score, data: dec });
    }
  }

  function rulesState() {
    try {
      return {
        ct: demo.teams && demo.teams[3] ? Number(demo.teams[3].score || 0) : 0,
        t: demo.teams && demo.teams[2] ? Number(demo.teams[2].score || 0) : 0,
        roundsPlayed: demo.gameRules ? Number(demo.gameRules.roundsPlayed || 0) : 0
      };
    } catch {
      return { ct: 0, t: 0, roundsPlayed: 0 };
    }
  }
  function isWarmup() {
    try { return !!(demo.gameRules && demo.gameRules.isWarmup); } catch { return false; }
  }
  function getSteam64Str(p) {
    if (!p || p.isHltv) return null;
    const s = String(p.steam64Id || "");
    return !s || s === "0" ? null : s;
  }

  demo.gameEvents.on("round_announce_match_start", () => matchAnnouncements.push({ tick: demo.currentTick, ...rulesState() }));
  demo.gameEvents.on("begin_new_match", () => matchAnnouncements.push({ tick: demo.currentTick, ...rulesState() }));
  demo.gameEvents.on("round_start", () => { if (!isWarmup()) roundStarts.push({ tick: demo.currentTick, ...rulesState() }); });
  demo.gameEvents.on("round_freeze_end", () => { if (!isWarmup()) roundFreezeEnds.push({ tick: demo.currentTick }); });
  demo.gameEvents.on("round_end", e => {
    const w = Number(e.winner || 0) || null;
    if (!isWarmup() && (w === 2 || w === 3) && Number(e.reason || 0) !== 10) {
      roundEnds.push({ tick: demo.currentTick, winnerTeam: w, ...rulesState() });
    }
  });
  demo.gameEvents.on("player_death", e => {
    if (isWarmup()) return;
    const k = e.attackerEntity;
    const v = e.player;
    const a = e.assisterEntity;
    allKills.push({ tick: demo.currentTick });
    if (filterFn && !filterFn(demo.currentTick)) return;
    eventsByTick.deaths.push({
      tick: demo.currentTick,
      killerSteam64: getSteam64Str(k),
      killerName: k ? k.name : null,
      victimSteam64: getSteam64Str(v),
      victimName: v ? v.name : null,
      assisterSteam64: getSteam64Str(a),
      weapon: e.weapon || "",
      headshot: !!e.headshot,
      noscope: !!e.noscope,
      thrusmoke: !!e.thrusmoke,
      penetrated: Number(e.penetrated || 0),
      attackerblind: !!e.attackerblind,
      attackerinair: !!e.attackerinair,
      assistedflash: !!e.assistedflash,
      hasNoscopeField: Object.prototype.hasOwnProperty.call(e, "noscope") && e.noscope !== undefined,
      hasThrusmokeField: Object.prototype.hasOwnProperty.call(e, "thrusmoke") && e.thrusmoke !== undefined,
      hasAttackerblindField: Object.prototype.hasOwnProperty.call(e, "attackerblind") && e.attackerblind !== undefined,
      hasAttackerinairField: Object.prototype.hasOwnProperty.call(e, "attackerinair") && e.attackerinair !== undefined,
      hasAssistedflashField: Object.prototype.hasOwnProperty.call(e, "assistedflash") && e.assistedflash !== undefined
    });
  });
  if (filterFn) {
    demo.gameEvents.on("player_blind", e => {
      if (isWarmup() || !filterFn(demo.currentTick)) return;
      const v = e.player;
      const vs64 = getSteam64Str(v);
      if (!vs64 || (v.teamNumber !== 2 && v.teamNumber !== 3)) return;
      const a = e.attackerEntity;
      const rawDur = e.blind_duration !== undefined && e.blind_duration !== null
        ? e.blind_duration
        : safeProp(v, "DT_CSPlayer", "m_flFlashDuration", 0);
      const maxAlpha = Number(safeProp(v, "DT_CSPlayer", "m_flFlashMaxAlpha", 255) || 255);
      eventsByTick.blinds.push({
        tick: demo.currentTick,
        victimSteam64: vs64,
        attackerSteam64: getSteam64Str(a),
        duration: Math.max(0, Number(rawDur || 0)),
        maxAlpha
      });
    });
  }

  if (filterFn) {
    demo.gameEvents.on("weapon_fire", e => {
      if (!filterFn(demo.currentTick)) return;
      const s = getSteam64Str(e.player);
      if (s) eventsByTick.fires.set(`${demo.currentTick}|${s}`, e.weapon || "");
    });
    demo.gameEvents.on("player_jump", e => {
      if (!filterFn(demo.currentTick)) return;
      const s = getSteam64Str(e.player);
      if (s) eventsByTick.jumps.add(`${demo.currentTick}|${s}`);
    });
    demo.gameEvents.on("weapon_zoom", e => {
      if (!filterFn(demo.currentTick)) return;
      const s = getSteam64Str(e.player);
      if (s) eventsByTick.zooms.add(`${demo.currentTick}|${s}`);
    });
    demo.gameEvents.on("weapon_reload", e => {
      if (!filterFn(demo.currentTick)) return;
      const s = getSteam64Str(e.player);
      if (s) eventsByTick.reloads.add(`${demo.currentTick}|${s}`);
    });
    demo.gameEvents.on("player_hurt", e => {
      if (!filterFn(demo.currentTick)) return;
      eventsByTick.hurts.push({
        tick: demo.currentTick,
        attackerSteam64: getSteam64Str(e.attackerEntity),
        victimSteam64: getSteam64Str(e.player),
        health: Number(e.health || 0),
        armor: Number(e.armor || 0),
        dmgHealth: Number(e.dmg_health || 0),
        dmgArmor: Number(e.dmg_armor || 0),
        weapon: e.weapon || "",
        hitgroup: Number(e.hitgroup || 0)
      });
    });
    for (const bombEvName of [
      "bomb_beginplant", "bomb_abortplant", "bomb_planted",
      "bomb_begindefuse", "bomb_abortdefuse", "bomb_defused",
      "bomb_exploded", "bomb_dropped", "bomb_pickup"
    ]) {
      demo.gameEvents.on(bombEvName, e => {
        const allow = bombEvName === "bomb_planted" ? uFilter(demo.currentTick) : filterFn(demo.currentTick);
        if (!allow) return;
        eventsByTick.bombs.push({
          kind: bombEvName,
          tick: demo.currentTick,
          playerSteam64: getSteam64Str(e.player),
          playerName: e.player ? (e.player.name || null) : null,
          site: Number(e.site || 0),
          hasKit: !!e.haskit
        });
      });
    }
    demo.gameEvents.on("smokegrenade_detonate", e => {
      if (uFilter(demo.currentTick)) {
        eventsByTick.smokes.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: getSteam64Str(e.player),
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.gameEvents.on("smokegrenade_expired", e => {
      if (uFilter(demo.currentTick)) {
        eventsByTick.smokeExpiries.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: getSteam64Str(e.player),
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.gameEvents.on("flashbang_detonate", e => {
      if (filterFn(demo.currentTick)) {
        eventsByTick.flashes.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: getSteam64Str(e.player),
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.gameEvents.on("hegrenade_detonate", e => {
      if (filterFn(demo.currentTick)) {
        eventsByTick.hes.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: getSteam64Str(e.player),
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.gameEvents.on("inferno_startburn", e => {
      if (filterFn(demo.currentTick)) {
        eventsByTick.infernos.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: null,
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.gameEvents.on("decoy_started", e => {
      if (filterFn(demo.currentTick)) {
        eventsByTick.decoys.push({
          tick: demo.currentTick,
          entityId: Number(e.entityid || 0) || null,
          throwerSteam64: getSteam64Str(e.player),
          x: e.x,
          y: e.y,
          z: e.z
        });
      }
    });
    demo.on("tickend", () => {
      const t = demo.currentTick;
      if (!filterFn(t)) return;
      if (demo.teams) {
        const ctTeam = demo.teams[3];
        const tTeam = demo.teams[2];
        if (!teamNameCt && ctTeam && ctTeam.clanName) teamNameCt = String(ctTeam.clanName).trim();
        if (!teamNameT && tTeam && tTeam.clanName) teamNameT = String(tTeam.clanName).trim();
      }
      const perPlayer = new Map();
      for (const p of demo.players || []) {
        const s64 = getSteam64Str(p);
        if (!s64 || (p.teamNumber !== 2 && p.teamNumber !== 3)) continue;
        const pos = p.position || { x: 0, y: 0, z: 0 };
        const ang = p.eyeAngles || { pitch: 0, yaw: 0 };
        const ladder = safeProp(p, "DT_BasePlayer", "m_vecLadderNormal", null);
        const entityFlags = (Number(safeProp(p, "DT_BasePlayer", "m_fFlags", 1)) >>> 0) || 1;
        const ducked = !!safeProp(p, "DT_Local", "m_bDucked", false);
        const ducking = !!safeProp(p, "DT_Local", "m_bDucking", false);
        const rawDuckAmount = safeProp(p, "DT_BasePlayer", "m_flDuckAmount", null);
        let duckAmount = 0;
        if (typeof rawDuckAmount === "number" && Number.isFinite(rawDuckAmount)) {
          duckAmount = Math.max(0, Math.min(1, rawDuckAmount));
        } else if (p.isAlive) {
          const viewOffsetZ = safeProp(
            p,
            "DT_LocalPlayerExclusive",
            "m_vecViewOffset[2]",
            safeProp(p, "DT_BasePlayer", "m_vecViewOffset[2]", null)
          );
          if (typeof viewOffsetZ === "number" && Number.isFinite(viewOffsetZ) && viewOffsetZ >= 30 && viewOffsetZ <= 72) {
            duckAmount = Math.max(0, Math.min(1, (64.062561 - viewOffsetZ) / 18.017595));
          } else {
            duckAmount = (ducked || (entityFlags & 2) !== 0) ? 1 : (ducking ? 0.5 : 0);
          }
        }
        const activeWeapon = p.weapon;
        const inv = [];
        const flashAmmo = Number(p.props && p.props.m_iAmmo && p.props.m_iAmmo["015"]);
        const activeDef = activeWeapon ? normalizeWeaponDefIndex(Number(activeWeapon.itemIndex)) : -1;
        let flashExpanded = false;
        const seenPlayerEnts = new Set();
        for (const w of p.weapons || []) {
          if (w) seenPlayerEnts.add(w);
          const norm = normalizeWeaponDefIndex(Number(w.itemIndex));
          if (norm <= 0) continue;
          if (norm === 43 && !flashExpanded && Number.isInteger(flashAmmo) && flashAmmo >= 2) {
            const count = Math.min(2, flashAmmo);
            for (let fi = 0; fi < count; fi++) inv.push(43);
            flashExpanded = true;
          } else {
            inv.push(norm);
          }
        }
        if (activeWeapon) seenPlayerEnts.add(activeWeapon);
        const perTickFirearmByDef = new Map();
        for (const wEnt of seenPlayerEnts) {
          recordCosmeticEntity(s64, wEnt, false);
          const wKey = `${wEnt.index}:${wEnt.serialNum}`;
          const itemDef = Number(wEnt.itemIndex || 0);
          if (itemDef > 0 && !isKnifeDefIndex(itemDef) && !isGrenadeDefIndex(itemDef) && itemDef !== 49 && itemDef !== 31) {
            const normWepDef = normalizeWeaponDefIndex(itemDef);
            if (normWepDef > 0) {
              recordEntityCosmeticBest(wKey, wEnt);
              if (p.isAlive) {
                const isAct = wEnt === activeWeapon;
                const existingChoice = perTickFirearmByDef.get(normWepDef);
                const prevRuns = weaponInstanceRuns.get(`${s64}|${normWepDef}`);
                const prevRun = prevRuns && prevRuns.length > 0 ? prevRuns[prevRuns.length - 1] : null;
                if (!existingChoice || isAct || (!existingChoice.isActive && prevRun && existingChoice.entKey === prevRun.entKey && wKey !== prevRun.entKey)) {
                  perTickFirearmByDef.set(normWepDef, { entKey: wKey, isActive: isAct });
                }
              }
            }
          }
          if (!p.isAlive) continue;
          if (itemDef <= 0 || isKnifeDefIndex(itemDef) || isGrenadeDefIndex(itemDef) || itemDef === 49 || itemDef === 31) continue;
          const normDef = normalizeWeaponDefIndex(itemDef);
          if (normDef <= 0) continue;
          const rawClip = safeProp(wEnt, "DT_BaseCombatWeapon", "m_iClip1", null);
          if (typeof rawClip !== "number" || rawClip <= 0) continue;
          const clip1 = Math.max(0, rawClip - 1);
          const reserve = Math.max(0, Number(safeProp(wEnt, "DT_BaseCombatWeapon", "m_iPrimaryReserveAmmoCount", 0) || 0));
          const prevObs = observedMaxAmmo.get(normDef) || { maxClip: 0, maxReserve: 0 };
          if (clip1 > prevObs.maxClip) prevObs.maxClip = clip1;
          if (reserve > prevObs.maxReserve) prevObs.maxReserve = reserve;
          observedMaxAmmo.set(normDef, prevObs);
          const ammoKey = `${s64}|${normDef}`;
          const ammoSig = `${clip1}|${reserve}`;
          if (lastAmmoByPlayerWeapon.get(ammoKey) !== ammoSig) {
            lastAmmoByPlayerWeapon.set(ammoKey, ammoSig);
            ammoChangesRaw.push({
              tick: t,
              steam64: s64,
              weaponDefIndex: normDef,
              clip1,
              reserve
            });
          }
        }
        if (p.isAlive) {
          for (const [normWepDef, chosen] of perTickFirearmByDef.entries()) {
            const runKey = `${s64}|${normWepDef}`;
            let runs = weaponInstanceRuns.get(runKey);
            if (!runs) {
              runs = [];
              weaponInstanceRuns.set(runKey, runs);
            }
            const lastRun = runs.length > 0 ? runs[runs.length - 1] : null;
            if (lastRun && lastRun.entKey === chosen.entKey) {
              lastRun.lastTick = t;
            } else {
              runs.push({ firstTick: t, lastTick: t, entKey: chosen.entKey });
            }
          }
        }
        const wearableTbl = p.props && p.props.m_hMyWearables;
        if (wearableTbl && typeof wearableTbl === "object") {
          for (const h of Object.values(wearableTbl)) {
            if (h && typeof h === "object" && h.isValid) {
              const wEnt = demo.entities.getByHandle(h);
              if (wEnt) recordCosmeticEntity(s64, wEnt, true);
            }
          }
        }
        if (activeDef > 0 && !inv.includes(activeDef)) {
          inv.push(activeDef);
        }
        const zoomLevel = activeWeapon ? (Number(safeProp(activeWeapon, "DT_WeaponCSBaseGun", "m_zoomLevel", 0)) | 0) : 0;
        const isInspecting = !!(
          safeProp(p, "DT_CSPlayer", "m_bIsLookingAtWeapon", false) ||
          safeProp(p, "DT_CSPlayer", "m_bIsHoldingLookAtWeapon", false)
        );
        perPlayer.set(s64, {
          tick: t,
          steam64: s64,
          name: p.name || s64,
          teamNumber: p.teamNumber,
          isAlive: !!p.isAlive,
          health: Number(p.health || 0),
          armor: Math.max(0, Math.min(100, Number(p.armor || 0))),
          hasHelmet: !!p.hasHelmet,
          hasDefuser: !!p.hasDefuser,
          account: Math.max(0, Number(p.account || 0)),
          origin: [clampFinite(pos.x), clampFinite(pos.y), clampFinite(pos.z)],
          velocity: sanitizeVelocity(p.velocity),
          pitch: normalizePitch(ang.pitch),
          yaw: normalizeAngleYaw(ang.yaw),
          simTime: (() => {
            const st = safeProp(p, "DT_BaseEntity", "m_flSimulationTime", null);
            return typeof st === "number" && Number.isFinite(st) ? st : null;
          })(),
          entityFlags,
          moveType: Number(safeProp(p, "DT_BaseEntity", "movetype", 2)) & 0xff,
          duckAmount,
          duckSpeed: clampFinite(safeProp(p, "DT_BasePlayer", "m_flDuckSpeed", 8), 8),
          ladderNormal: ladder ? [clampFinite(ladder.x), clampFinite(ladder.y), clampFinite(ladder.z)] : [0, 0, 0],
          ducked,
          ducking,
          desiresDuck: ducked || ducking || duckAmount > 0.05,
          isScoped: !!safeProp(p, "DT_CSPlayer", "m_bIsScoped", false),
          zoomLevel,
          isInspecting,
          isWalking: !!safeProp(p, "DT_CSPlayer", "m_bIsWalking", false),
          activeWeaponDef: activeDef,
          inventoryDefs: inv
        });
      }

      if (t % 2 === 0) {
        const curWorldWeapons = demo.entities.findAllWithTable("DT_WeaponCSBase");
        const aliveKeys = new Set();
        for (const we of curWorldWeapons) {
          const key = `${we.index}:${we.serialNum}`;
          aliveKeys.add(key);
          const ownHandle = safeProp(we, "DT_BaseEntity", "m_hOwnerEntity", null);
          const hasOwner = !!(ownHandle && ownHandle.isValid);
          const rawDef = Number(we.itemIndex || safeProp(we, "DT_ScriptCreatedItem", "m_iItemDefinitionIndex", 0) || 0);
          const normDef = normalizeWeaponDefIndex(rawDef);
          const designer = WEAPON_DEF_TO_CS2_DESIGNER[normDef];
          if (normDef > 0 && designer) recordEntityCosmeticBest(key, we);
          const wPos = we.position || { x: 0, y: 0, z: 0 };
          const validPos = Math.abs(wPos.x) >= 1 || Math.abs(wPos.y) >= 1 || Math.abs(wPos.z) >= 1;

          if (hasOwner) {
            const ownEnt = demo.entities.getByHandle(ownHandle);
            const ownerSteam64 = ownEnt ? getSteam64Str(ownEnt) : null;
            const prevWt = worldWeaponActiveTracks.get(key);
            if (prevWt && !prevWt.owned) {
              flushWorldWeaponRest(key, prevWt);
              if (ownerSteam64 && designer) {
                entityWeaponPickups.push({
                  tick: t,
                  def: normDef,
                  designer,
                  steam64: ownerSteam64,
                  entKey: key,
                  pos: prevWt.lastPos || prevWt.pos0 || null
                });
              }
            }
            worldWeaponActiveTracks.set(key, {
              def: normDef,
              designer,
              owned: true,
              ownerSteam64,
              recorded: false,
              dropRef: null
            });
          } else if (designer && validPos) {
            if (!seenWorldWeapons.has(key) && droppedWeaponsRaw.length < 48) {
              seenWorldWeapons.add(key);
              droppedWeaponsRaw.push({
                tick: t,
                weaponName: designer,
                pos: [clampFinite(wPos.x), clampFinite(wPos.y), clampFinite(wPos.z)]
              });
            }
            const xyz = [clampFinite(wPos.x), clampFinite(wPos.y), clampFinite(wPos.z)];
            let wt = worldWeaponActiveTracks.get(key);
            if (!wt || wt.owned) {
              let dropRef = null;
              if (wt && wt.owned && wt.ownerSteam64) {
                dropRef = {
                  tick: t,
                  def: normDef,
                  designer,
                  steam64: wt.ownerSteam64,
                  entKey: key,
                  firstPos: xyz,
                  initVel: null
                };
                entityWeaponDrops.push(dropRef);
              }
              wt = {
                def: normDef,
                designer,
                owned: false,
                ownerSteam64: null,
                recorded: false,
                firstTick: t,
                lastTick: t,
                lastMoveTick: t,
                firstSettleTick: null,
                pos0: xyz,
                lastPos: xyz,
                pts: [[t, xyz[0], xyz[1], xyz[2]]],
                t0: t,
                dropRef
              };
              worldWeaponActiveTracks.set(key, wt);
            } else {
              const stepDist = Math.hypot(xyz[0] - wt.lastPos[0], xyz[1] - wt.lastPos[1], xyz[2] - wt.lastPos[2]);
              if (stepDist > 0.5) {
                wt.lastMoveTick = t;
                wt.firstSettleTick = null;
              } else if (wt.firstSettleTick == null && (t - wt.lastMoveTick) >= 4) {
                wt.firstSettleTick = t;
              }
              if (Array.isArray(wt.pts) && wt.pts.length < 256 && (t - wt.pts[wt.pts.length - 1][0]) >= 4) {
                wt.pts.push([t, xyz[0], xyz[1], xyz[2]]);
              }
              wt.lastTick = t;
              wt.lastPos = xyz;
              if (!wt.recorded && t > wt.t0 && (t - wt.t0) <= 6) {
                const dtSec = (t - wt.t0) / (demo.tickRate || 128);
                wt.recorded = true;
                if (dtSec > 0) {
                  const initVel = [
                    (xyz[0] - wt.pos0[0]) / dtSec,
                    (xyz[1] - wt.pos0[1]) / dtSec,
                    (xyz[2] - wt.pos0[2]) / dtSec + 0.5 * 800 * dtSec
                  ];
                  worldWeaponFlights.push({
                    def: wt.def,
                    designer: wt.designer,
                    firstTick: wt.firstTick,
                    firstPos: wt.pos0,
                    initVel
                  });
                  if (
                    wt.dropRef &&
                    Math.hypot(initVel[0], initVel[1], initVel[2]) <= 1500
                  ) {
                    wt.dropRef.initVel = [
                      round3(initVel[0]),
                      round3(initVel[1]),
                      round3(initVel[2])
                    ];
                  }
                }
              }
            }
          }
        }
        for (const [k, wt] of worldWeaponActiveTracks.entries()) {
          if (!aliveKeys.has(k)) {
            if (!wt.owned) flushWorldWeaponRest(k, wt);
            worldWeaponActiveTracks.delete(k);
          }
        }
      }

      for (const e of demo.entities.findAllWithTable("DT_BaseCSGrenadeProjectile")) {
        const key = `${e.index}:${e.serialNum}`;
        const pPos = e.position || { x: 0, y: 0, z: 0 };
        const xyz = [clampFinite(pPos.x), clampFinite(pPos.y), clampFinite(pPos.z)];
        let track = projectileTracks.get(key);
        if (!track) {
          const cls = e.serverClass ? e.serverClass.name : "";
          let kind = "flash_or_he";
          if (cls === "CSmokeGrenadeProjectile") kind = "smoke";
          else if (cls === "CMolotovProjectile") {
            kind = safeProp(e, "DT_MolotovProjectile", "m_bIsIncGrenade", false) ? "incgrenade" : "molotov";
          } else if (cls === "CDecoyProjectile") kind = "decoy";

          const thHandle = safeProp(e, "DT_BaseGrenade", "m_hThrower", null);
          const ownHandle = safeProp(e, "DT_BaseEntity", "m_hOwnerEntity", null);
          let throwerEnt = thHandle && thHandle.isValid ? demo.entities.getByHandle(thHandle) : null;
          if (!throwerEnt && ownHandle && ownHandle.isValid) throwerEnt = demo.entities.getByHandle(ownHandle);
          const throwerSteam64 = getSteam64Str(throwerEnt);
          const rawVel = safeProp(e, "DT_BaseCSGrenadeProjectile", "m_vInitialVelocity", null);
          const initVel = rawVel
            ? [clampFinite(rawVel.x), clampFinite(rawVel.y), clampFinite(rawVel.z)]
            : [0, 0, 0];

          track = {
            entityIndex: e.index,
            serialNum: e.serialNum,
            serverClassName: cls,
            kind,
            throwerSteam64,
            spawnTick: t,
            lastTick: t,
            didSmokeTick: null,
            bounces: 0,
            initPos: xyz,
            lastPos: xyz,
            initVel,
            samples: new Map()
          };
          projectileTracks.set(key, track);
        }
        track.lastTick = t;
        track.lastPos = xyz;
        track.samples.set(t, xyz);
        const bCount = Number(safeProp(e, "DT_BaseCSGrenadeProjectile", "m_nBounces", 0) || 0);
        if (bCount > track.bounces) track.bounces = bCount;
        if (track.kind === "smoke" && track.didSmokeTick === null) {
          if (safeProp(e, "DT_SmokeGrenadeProjectile", "m_bDidSmokeEffect", false)) {
            track.didSmokeTick = t;
          }
        }
      }

      tickSamples.set(t, perPlayer);
    });
  }

  let earlyCancelledAtTick = 0;
  await new Promise((resolve, reject) => {
    let settled = false;
    const finish = err => {
      if (settled) return;
      settled = true;
      if (err) reject(err);
      else resolve();
    };
    if (stopAfterTick > 0) {
      demo.on("tickend", () => {
        if (!settled && demo.currentTick > stopAfterTick) {
          earlyCancelledAtTick = demo.currentTick;
          demo.cancel();
          finish(null);
        }
      });
    }
    demo.once("end", e => finish(e && e.error ? e.error : null));
    demo.once("error", finish);
    demo.parse(demoBytes);
  });

  for (const [k, wt] of worldWeaponActiveTracks.entries()) {
    if (!wt.owned) flushWorldWeaponRest(k, wt);
  }

  return {
    header: demo.header,
    tickRate: demo.tickRate || 128,
    earlyCancelledAtTick,
    matchAnnouncements,
    roundStarts,
    roundFreezeEnds,
    roundEnds,
    allKills,
    tickSamples,
    eventsByTick,
    cosmeticEvidence,
    projectileTracks: [...projectileTracks.values()],
    ammoChangesRaw,
    observedMaxAmmo,
    droppedWeaponsRaw,
    worldWeaponFlights,
    entityWeaponDrops,
    entityWeaponPickups,
    worldWeaponRests,
    entityCosmeticBest,
    weaponInstanceRuns,
    teamNameCt,
    teamNameT
  };
}

function sanitizeWeaponCosmetic(dec, defIdx, econIndex) {
  if (!dec) {
    return {
      weapon_def_index: defIdx,
      paint_kit: 0,
      seed: 0,
      wear: 0,
      quality: null,
      stattrak_counter: null,
      original_owner_steam_id: null,
      item_account_id: null,
      item_id: null,
      custom_name: null,
      stickers: [],
      isStock: true
    };
  }
  let paintKit = dec.paintKit;
  let seed = dec.seed;
  let wear = dec.wear;

  if (paintKit > 0 && econIndex && !econIndex.weaponPaintSet.has(`${defIdx}:${paintKit}`)) {
    paintKit = 0;
    seed = 0;
    wear = 0;
  }
  if (paintKit === 0) {
    seed = 0;
    wear = 0;
  }

  const stickers = [];
  const stickerSlots = new Set();
  for (const s of (dec.stickers || [])) {
    if (s.slot < 0 || s.slot > 4 || stickerSlots.has(s.slot) || s.sticker_id <= 0) continue;
    if (!Number.isFinite(s.wear) || s.wear < 0 || s.wear > 1) continue;
    if (econIndex && !econIndex.stickerIdSet.has(s.sticker_id)) continue;
    stickerSlots.add(s.slot);
    const st = {
      slot: s.slot,
      sticker_id: s.sticker_id,
      wear: s.wear,
      offset_x: 0.0,
      offset_y: 0.0
    };
    if (s.scale !== undefined && Number.isFinite(s.scale)) st.scale = s.scale;
    if (s.rotation !== undefined && Number.isFinite(s.rotation)) st.rotation = s.rotation;
    stickers.push(st);
  }

  const isStock = paintKit === 0 && stickers.length === 0 && !dec.customName && dec.stattrakCounter === null;
  return {
    weapon_def_index: defIdx,
    paint_kit: paintKit,
    seed,
    wear,
    quality: dec.quality,
    stattrak_counter: dec.stattrakCounter,
    original_owner_steam_id: dec.originalOwnerSteamId,
    item_account_id: dec.itemAccountId,
    item_id: dec.itemId,
    custom_name: dec.customName,
    stickers,
    isStock
  };
}

function weaponCosmeticSignature(c) {
  if (!c || c.isStock) return "stock";
  const stPart = [...(c.stickers || [])]
    .sort((a, b) => a.slot - b.slot)
    .map(s => `${s.slot}:${s.sticker_id}:${Math.round(s.wear * 1e4)}`)
    .join(",");
  return [
    c.paint_kit,
    c.seed,
    Math.round(c.wear * 1e5),
    c.stattrak_counter ?? "",
    c.custom_name ?? "",
    c.original_owner_steam_id ? c.original_owner_steam_id.toString() : "",
    stPart
  ].join("|");
}

function buildPlayerCosmetics(evidence, econIndex) {
  if (!evidence) return null;
  const weapons = [];
  const usedWeaponDefs = new Set();

  for (const [defIdx, entry] of [...evidence.weaponsByDef.entries()].sort((a, b) => a[0] - b[0])) {
    const san = sanitizeWeaponCosmetic(entry.data, defIdx, econIndex);
    if (san.isStock) {
      evidence.stockWeapons.add(defIdx);
      continue;
    }

    usedWeaponDefs.add(defIdx);
    weapons.push({
      weapon_def_index: defIdx,
      paint_kit: san.paint_kit,
      seed: san.seed,
      wear: san.wear,
      quality: san.quality,
      stattrak_counter: san.stattrak_counter,
      original_owner_steam_id: san.original_owner_steam_id,
      item_account_id: san.item_account_id,
      item_id: san.item_id,
      custom_name: san.custom_name,
      stickers: san.stickers,
      charms: []
    });
  }

  let knife = null;
  if (evidence.knife) {
    const k = evidence.knife;
    const defOk = !econIndex || econIndex.knifeDefSet.has(k.itemDef);
    const kitOk = k.paintKit === 0 || !econIndex || econIndex.paintKitSet.has(k.paintKit);
    if (defOk && kitOk) {
      const kPaint = k.paintKit;
      knife = {
        item_def_index: k.itemDef,
        paint_kit: kPaint,
        seed: kPaint === 0 ? 0 : k.seed,
        seed_known: true,
        wear: kPaint === 0 ? 0.0 : k.wear,
        original_owner_steam_id: k.originalOwnerSteamId,
        item_account_id: k.itemAccountId,
        item_id: k.itemId,
        custom_name: k.customName
      };
    }
  }

  let glove = null;
  if (evidence.glove) {
    const g = evidence.glove;
    const defOk = !econIndex || econIndex.gloveDefSet.has(g.itemDef);
    const kitOk = g.paintKit > 0 && (!econIndex || econIndex.paintKitSet.has(g.paintKit));
    if (defOk && kitOk) {
      glove = {
        item_def_index: g.itemDef,
        paint_kit: g.paintKit,
        seed: g.seed,
        seed_known: true,
        wear: g.wear,
        original_owner_steam_id: g.originalOwnerSteamId,
        item_account_id: g.itemAccountId,
        item_id: g.itemId,
        custom_name: g.customName
      };
    }
  }

  const stockWeapons = [...evidence.stockWeapons]
    .filter(def => !usedWeaponDefs.has(def))
    .sort((a, b) => a - b);

  return {
    stock_knife: knife === null && evidence.sawStockKnife,
    stock_gloves: glove === null,
    stock_weapons: stockWeapons,
    weapons,
    knife,
    glove,
    agent: null
  };
}

function applyCosmeticOverrides(baseCosmetics, steam64Str, overrideMap, econIndex) {
  if (!overrideMap || typeof overrideMap !== "object") return baseCosmetics;
  const ov = overrideMap[steam64Str] || overrideMap["*"];
  if (!ov || typeof ov !== "object") return baseCosmetics;

  const out = baseCosmetics
    ? {
        ...baseCosmetics,
        stock_weapons: [...(baseCosmetics.stock_weapons || [])],
        weapons: (baseCosmetics.weapons || []).map(w => ({
          ...w,
          stickers: (w.stickers || []).map(s => ({ ...s })),
          charms: [...(w.charms || [])]
        })),
        knife: baseCosmetics.knife ? { ...baseCosmetics.knife } : null,
        glove: baseCosmetics.glove ? { ...baseCosmetics.glove } : null
      }
    : {
        stock_knife: true,
        stock_gloves: true,
        stock_weapons: [],
        weapons: [],
        knife: null,
        glove: null,
        agent: null
      };

  if (ov.knife && Number(ov.knife.item_def_index) > 0) {
    const defIdx = Number(ov.knife.item_def_index) | 0;
    let kit = Math.max(0, Number(ov.knife.paint_kit || 0) | 0);
    if (kit > 0 && econIndex && (!econIndex.knifeDefSet.has(defIdx) || !econIndex.paintKitSet.has(kit))) {
      kit = 0;
    }
    const seed = kit === 0 ? 0 : Math.max(0, Number(ov.knife.seed || 0) >>> 0);
    const wear = kit === 0 ? 0.0 : Math.max(0, Math.min(1, clampFinite(Number(ov.knife.wear), 0.02)));
    const defOk = !econIndex || econIndex.knifeDefSet.has(defIdx);
    if (defOk) {
      out.knife = {
        item_def_index: defIdx,
        paint_kit: kit,
        seed,
        seed_known: true,
        wear,
        original_owner_steam_id: null,
        item_account_id: null,
        item_id: null,
        custom_name: ov.knife.custom_name ? String(ov.knife.custom_name).slice(0, 64) : null
      };
      out.stock_knife = false;
    }
  }

  if (ov.glove && Number(ov.glove.item_def_index) > 0) {
    const defIdx = Number(ov.glove.item_def_index) | 0;
    const kit = Math.max(0, Number(ov.glove.paint_kit || 0) | 0);
    const defOk = !econIndex || econIndex.gloveDefSet.has(defIdx);
    const kitOk = kit > 0 && (!econIndex || econIndex.paintKitSet.has(kit));
    if (defOk && kitOk) {
      out.glove = {
        item_def_index: defIdx,
        paint_kit: kit,
        seed: Math.max(0, Number(ov.glove.seed || 0) >>> 0),
        seed_known: true,
        wear: Math.max(0, Math.min(1, clampFinite(Number(ov.glove.wear), 0.06))),
        original_owner_steam_id: null,
        item_account_id: null,
        item_id: null,
        custom_name: ov.glove.custom_name ? String(ov.glove.custom_name).slice(0, 64) : null
      };
      out.stock_gloves = false;
    }
  }

  if (Array.isArray(ov.weapons)) {
    for (const wOv of ov.weapons) {
      if (!wOv) continue;
      const defIdx = normalizeWeaponDefIndex(Number(wOv.weapon_def_index || 0));
      if (defIdx <= 0 || isKnifeDefIndex(defIdx)) continue;
      let kit = Math.max(0, Number(wOv.paint_kit || 0) | 0);
      if (kit > 0 && econIndex && !econIndex.weaponPaintSet.has(`${defIdx}:${kit}`)) {
        kit = 0;
      }
      const seed = kit === 0 ? 0 : Math.max(0, Number(wOv.seed || 0) >>> 0);
      const wear = kit === 0 ? 0.0 : Math.max(0, Math.min(1, clampFinite(Number(wOv.wear), 0.02)));
      const cname = wOv.custom_name !== undefined
        ? (wOv.custom_name ? String(wOv.custom_name).slice(0, 64) : null)
        : undefined;
      const existingIdx = out.weapons.findIndex(w => w.weapon_def_index === defIdx);
      const prev = existingIdx >= 0 ? out.weapons[existingIdx] : null;
      const stickers = Array.isArray(wOv.stickers)
        ? wOv.stickers
        : (prev ? prev.stickers : []);
      const customName = cname !== undefined ? cname : (prev ? prev.custom_name : null);

      if (kit === 0 && stickers.length === 0 && !customName) {
        if (existingIdx >= 0) out.weapons.splice(existingIdx, 1);
        if (!out.stock_weapons.includes(defIdx)) out.stock_weapons.push(defIdx);
        continue;
      }

      const nextEntry = {
        weapon_def_index: defIdx,
        paint_kit: kit,
        seed,
        wear,
        quality: prev ? prev.quality : null,
        stattrak_counter: prev ? prev.stattrak_counter : null,
        original_owner_steam_id: prev ? prev.original_owner_steam_id : null,
        item_account_id: prev ? prev.item_account_id : null,
        item_id: prev ? prev.item_id : null,
        custom_name: customName,
        stickers,
        charms: prev ? prev.charms : []
      };
      if (existingIdx >= 0) out.weapons[existingIdx] = nextEntry;
      else out.weapons.push(nextEntry);
      out.stock_weapons = out.stock_weapons.filter(d => d !== defIdx);
    }
    out.weapons.sort((a, b) => a.weapon_def_index - b.weapon_def_index);
    out.stock_weapons.sort((a, b) => a - b);
  }

  return out;
}

function pointToSegmentDistance3D(p, a, b) {
  const abx = b[0] - a[0];
  const aby = b[1] - a[1];
  const abz = b[2] - a[2];
  const lenSq = abx * abx + aby * aby + abz * abz;
  const apx = p[0] - a[0];
  const apy = p[1] - a[1];
  const apz = p[2] - a[2];
  const t = lenSq > 1e-6 ? Math.max(0, Math.min(1, (apx * abx + apy * aby + apz * abz) / lenSq)) : 0;
  const cx = a[0] + t * abx;
  const cy = a[1] + t * aby;
  const cz = a[2] + t * abz;
  return Math.hypot(p[0] - cx, p[1] - cy, p[2] - cz);
}

function deChokeTickSamples(tickSamples, windowStart, windowEnd, srcTickRate) {
  if (!tickSamples || tickSamples.size === 0 || (srcTickRate && srcTickRate < 90)) {
    return { resampledTicks: 0, playersAffected: 0 };
  }

  const playerIds = new Set();
  for (let t = windowStart; t <= windowEnd; t++) {
    const m = tickSamples.get(t);
    if (!m) continue;
    for (const s64 of m.keys()) playerIds.add(s64);
  }

  let resampledTicks = 0;
  let playersAffected = 0;

  // Stage A: Bridge multi-tick GOTV packet drops (2..24 source ticks) when both endpoints
  // are alive and within normal displacement, so de-choking & track building don't freeze then jump.
  for (const s64 of playerIds) {
    let prevT = -1;
    let prevSmp = null;
    let playerBridged = false;
    for (let t = windowStart; t <= windowEnd; t++) {
      const smp = tickSamples.get(t)?.get(s64);
      if (!smp || !smp.isAlive) {
        prevT = -1;
        prevSmp = null;
        continue;
      }
      if (prevT !== -1 && prevSmp && t > prevT + 1) {
        const gap = t - prevT;
        const dist = Math.hypot(
          smp.origin[0] - prevSmp.origin[0],
          smp.origin[1] - prevSmp.origin[1],
          smp.origin[2] - prevSmp.origin[2]
        );
        if (gap <= 24 && dist <= 200) {
          let ds = null;
          if (
            prevSmp.simTime !== null && prevSmp.simTime !== undefined &&
            smp.simTime !== null && smp.simTime !== undefined
          ) {
            ds = smp.simTime - prevSmp.simTime;
            if (ds < -50) ds += 100;
            else if (ds > 50) ds -= 100;
            if (ds < -1 || ds > 32) ds = null;
          }
          const dyaw = ((smp.yaw - prevSmp.yaw + 540) % 360) - 180;
          for (let tk = prevT + 1; tk < t; tk++) {
            let m = tickSamples.get(tk);
            if (!m) {
              m = new Map();
              tickSamples.set(tk, m);
            }
            if (m.has(s64)) continue;
            const alpha = (tk - prevT) / gap;
            let interpSim = null;
            if (ds !== null) {
              interpSim = (prevSmp.simTime + ds * alpha) % 100;
              if (interpSim < 0) interpSim += 100;
            }
            m.set(s64, {
              ...prevSmp,
              tick: tk,
              origin: [
                prevSmp.origin[0] + (smp.origin[0] - prevSmp.origin[0]) * alpha,
                prevSmp.origin[1] + (smp.origin[1] - prevSmp.origin[1]) * alpha,
                prevSmp.origin[2] + (smp.origin[2] - prevSmp.origin[2]) * alpha
              ],
              velocity: sanitizeVelocity({
                x: prevSmp.velocity[0] + (smp.velocity[0] - prevSmp.velocity[0]) * alpha,
                y: prevSmp.velocity[1] + (smp.velocity[1] - prevSmp.velocity[1]) * alpha,
                z: prevSmp.velocity[2] + (smp.velocity[2] - prevSmp.velocity[2]) * alpha
              }),
              yaw: normalizeAngleYaw(prevSmp.yaw + dyaw * alpha),
              pitch: normalizePitch(prevSmp.pitch + (smp.pitch - prevSmp.pitch) * alpha),
              duckAmount: clampFinite(prevSmp.duckAmount + (smp.duckAmount - prevSmp.duckAmount) * alpha, 0),
              simTime: interpSim
            });
            resampledTicks++;
            playerBridged = true;
          }
        }
      }
      prevT = t;
      prevSmp = smp;
    }
    if (playerBridged) playersAffected++;
  }

  for (const s64 of playerIds) {
    // Collect contiguous alive runs (breaking on death, missing tick, missing simTime, or large teleport)
    const runs = [];
    let curRun = [];
    let prevT = -1;
    let prevOrigin = null;
    for (let t = windowStart; t <= windowEnd; t++) {
      const smp = tickSamples.get(t)?.get(s64);
      if (!smp || !smp.isAlive || smp.simTime === null || smp.simTime === undefined) {
        if (curRun.length >= 8) runs.push(curRun);
        curRun = [];
        prevT = -1;
        prevOrigin = null;
        continue;
      }
      if (prevT !== -1 && prevOrigin) {
        const dist = Math.hypot(
          smp.origin[0] - prevOrigin[0],
          smp.origin[1] - prevOrigin[1],
          smp.origin[2] - prevOrigin[2]
        );
        if (t !== prevT + 1 || dist > 120) {
          if (curRun.length >= 8) runs.push(curRun);
          curRun = [];
        }
      }
      curRun.push({ t, sample: smp });
      prevT = t;
      prevOrigin = smp.origin;
    }
    if (curRun.length >= 8) runs.push(curRun);

    let playerChanged = false;
    for (const run of runs) {
      const len = run.length;
      const unwrap = new Array(len);
      unwrap[0] = run[0].sample.simTime;
      const steps = [];
      for (let i = 1; i < len; i++) {
        let d = run[i].sample.simTime - run[i - 1].sample.simTime;
        if (d < -50) d += 100;
        else if (d > 50) d -= 100;
        unwrap[i] = unwrap[i - 1] + d;
        steps.push(d);
      }
      steps.sort((a, b) => a - b);
      const medStep = steps[Math.floor(steps.length / 2)] || 0;
      if (medStep < 0.5 || medStep > 1.5) continue;

      const offsets = new Array(len);
      for (let i = 0; i < len; i++) offsets[i] = unwrap[i] - run[i].t;

      const localBase = new Array(len);
      for (let i = 0; i < len; i++) {
        const a = Math.max(0, i - 64);
        const b = Math.min(len - 1, i + 64);
        const slice = offsets.slice(a, b + 1).sort((x, y) => x - y);
        const lo = slice.length >= 4 ? Math.floor(slice.length * 0.25) : 0;
        const hi = slice.length >= 4 ? Math.ceil(slice.length * 0.75) : slice.length;
        let sum = 0;
        let cnt = 0;
        for (let j = lo; j < hi; j++) {
          sum += slice[j];
          cnt++;
        }
        localBase[i] = cnt > 0 ? sum / cnt : offsets[i];
      }

      const targetSimArr = new Array(len);
      targetSimArr[0] = run[0].t + localBase[0];
      for (let i = 1; i < len; i++) {
        const rawTarget = run[i].t + localBase[i];
        const stepDelta = Math.max(0.85, Math.min(1.15, rawTarget - targetSimArr[i - 1]));
        targetSimArr[i] = targetSimArr[i - 1] + stepDelta;
      }

      const kfSim = [];
      const kfIdx = [];
      for (let i = 0; i < len; i++) {
        if (kfSim.length === 0 || unwrap[i] > kfSim[kfSim.length - 1]) {
          kfSim.push(unwrap[i]);
          kfIdx.push(i);
        }
      }
      if (kfSim.length < 2) continue;

      const patched = [];
      let kfPtr = 0;
      for (let i = 0; i < len; i++) {
        const targetSim = targetSimArr[i];
        const lag = targetSim - unwrap[i];
        if (Math.abs(lag) < 0.08 || Math.abs(lag) > 24.0) continue;

        while (kfPtr + 1 < kfSim.length && kfSim[kfPtr + 1] < targetSim) kfPtr++;
        while (kfPtr > 0 && kfSim[kfPtr] > targetSim) kfPtr--;
        if (kfPtr + 1 >= kfSim.length) continue;

        const s0 = kfSim[kfPtr];
        const s1 = kfSim[kfPtr + 1];
        if (targetSim < s0 || targetSim > s1 || s1 <= s0 || (s1 - s0) > 28) continue;

        const r0 = run[kfIdx[kfPtr]].sample;
        const r1 = run[kfIdx[kfPtr + 1]].sample;
        const dist = Math.hypot(
          r1.origin[0] - r0.origin[0],
          r1.origin[1] - r0.origin[1],
          r1.origin[2] - r0.origin[2]
        );
        const maxDist = Math.max(120, (s1 - s0) * 14);
        if (dist > maxDist) continue;

        const alpha = (targetSim - s0) / (s1 - s0);
        const dyaw = ((r1.yaw - r0.yaw + 540) % 360) - 180;
        patched.push({
          t: run[i].t,
          origin: [
            r0.origin[0] + (r1.origin[0] - r0.origin[0]) * alpha,
            r0.origin[1] + (r1.origin[1] - r0.origin[1]) * alpha,
            r0.origin[2] + (r1.origin[2] - r0.origin[2]) * alpha
          ],
          velocity: sanitizeVelocity({
            x: r0.velocity[0] + (r1.velocity[0] - r0.velocity[0]) * alpha,
            y: r0.velocity[1] + (r1.velocity[1] - r0.velocity[1]) * alpha,
            z: r0.velocity[2] + (r1.velocity[2] - r0.velocity[2]) * alpha
          }),
          yaw: normalizeAngleYaw(r0.yaw + dyaw * alpha),
          pitch: normalizePitch(r0.pitch + (r1.pitch - r0.pitch) * alpha),
          duckAmount: clampFinite(r0.duckAmount + (r1.duckAmount - r0.duckAmount) * alpha, 0)
        });
      }

      for (const p of patched) {
        const orig = tickSamples.get(p.t)?.get(s64);
        if (!orig) continue;
        orig.origin = p.origin;
        orig.velocity = p.velocity;
        orig.yaw = p.yaw;
        orig.pitch = p.pitch;
        orig.duckAmount = p.duckAmount;
        resampledTicks++;
        playerChanged = true;
      }
    }
    if (playerChanged) playersAffected++;
  }

  return { resampledTicks, playersAffected };
}

function forwardDirFromAngles(pitchDeg, yawDeg) {
  const yr = (yawDeg * Math.PI) / 180;
  const pr = (pitchDeg * Math.PI) / 180;
  const cosP = Math.cos(pr);
  return [cosP * Math.cos(yr), cosP * Math.sin(yr), -Math.sin(pr)];
}

function isNonCombatFireWeapon(weaponName) {
  const w = String(weaponName || "").toLowerCase();
  if (!w) return true;
  return /knife|bayonet|flashbang|smokegrenade|hegrenade|molotov|incgrenade|decoy|c4|taser/.test(w);
}

function isKnifeWeaponName(weaponName) {
  return /knife|bayonet/i.test(String(weaponName || ""));
}

function isNonFireActionWeapon(weaponName) {
  const w = String(weaponName || "").toLowerCase();
  if (!w) return true;
  return /flashbang|smokegrenade|hegrenade|molotov|incgrenade|decoy|c4|taser/.test(w);
}

function collectSyntheticKnifeAttacks(eventsByTick, windowStart, windowEnd) {
  const result = new Map();
  if (!eventsByTick) return result;
  const fires = eventsByTick.fires || new Map();

  const hasNearbyKnifeFire = (tick, steam64) => {
    for (let dt = -2; dt <= 2; dt++) {
      const fw = fires.get(`${tick + dt}|${steam64}`);
      if (fw !== undefined && isKnifeWeaponName(fw)) return true;
    }
    return false;
  };

  for (const h of (eventsByTick.hurts || [])) {
    if (!h || !Number.isFinite(h.tick) || h.tick < windowStart || h.tick > windowEnd) continue;
    const steam64 = h.attackerSteam64;
    if (!steam64 || !isKnifeWeaponName(h.weapon)) continue;
    if (hasNearbyKnifeFire(h.tick, steam64)) continue;
    const isLightSlash = h.dmgHealth > 0 && h.dmgHealth <= 42 && h.health > 0;
    const key = `${h.tick}|${steam64}`;
    const prev = result.get(key);
    const button = (prev && prev.button === IN_ATTACK2) || !isLightSlash ? IN_ATTACK2 : IN_ATTACK;
    result.set(key, {
      tick: h.tick,
      steam64,
      button,
      kind: button === IN_ATTACK2 ? "secondary" : "fire",
      weapon: h.weapon || "weapon_knife"
    });
  }

  for (const d of (eventsByTick.deaths || [])) {
    if (!d || !Number.isFinite(d.tick) || d.tick < windowStart || d.tick > windowEnd) continue;
    const steam64 = d.killerSteam64;
    if (!steam64 || !isKnifeWeaponName(d.weapon)) continue;
    if (hasNearbyKnifeFire(d.tick, steam64)) continue;
    const key = `${d.tick}|${steam64}`;
    const prev = result.get(key);
    if (!prev) {
      result.set(key, {
        tick: d.tick,
        steam64,
        button: IN_ATTACK2,
        kind: "secondary",
        weapon: d.weapon || "weapon_knife"
      });
    } else if (!prev.weapon || prev.weapon === "knife") {
      prev.weapon = d.weapon || prev.weapon;
    }
  }

  return result;
}

function detectSmokeConflicts(eventsByTick, projectiles, tickSamples, windowStart, windowEnd, step, offset) {
  const smokes = (projectiles || []).filter(p => p.kind === "smoke" && Array.isArray(p.detonatePos) && p.detonatePos.length >= 3);
  if (smokes.length === 0) return [];
  const toTickIndex = tick => Math.max(0, Math.round((tick - windowStart) / step));
  const dist3 = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
  const eyeOffset = smp => (smp.ducked || smp.duckAmount > 0.5) ? 46 : 64;
  const getEye = smp => [
    smp.origin[0] + offset[0],
    smp.origin[1] + offset[1],
    smp.origin[2] + offset[2] + eyeOffset(smp)
  ];

  const smokeInfos = smokes.map(s => {
    const csgoExp = Number.isInteger(s.expireTickIndex) ? s.expireTickIndex : (s.detonateTickIndex + 1155);
    const cs2Exp = s.detonateTickIndex + CS2_NATIVE_SMOKE_TICKS;
    const cs2VisualClear = s.detonateTickIndex + CS2_VISUAL_CLEAR_SMOKE_TICKS;
    return {
      smoke: s,
      csgoExp,
      cs2Exp,
      cs2VisualClear,
      center: [s.detonatePos[0], s.detonatePos[1], s.detonatePos[2] + 48]
    };
  });

  const killConflicts = [];
  const earliestBySmokeAndType = new Map();
  const recordConflict = entry => {
    if (entry.type === "kill") {
      killConflicts.push(entry);
      return;
    }
    const key = `${entry.smokeId}|${entry.type}`;
    const prev = earliestBySmokeAndType.get(key);
    if (!prev || entry.conflictTickIndex < prev.conflictTickIndex ||
        (entry.conflictTickIndex === prev.conflictTickIndex && entry.minLineDistance < prev.minLineDistance)) {
      earliestBySmokeAndType.set(key, entry);
    }
  };

  // 1. Kills in 18s-22s window
  for (const d of (eventsByTick?.deaths || [])) {
    if (!d.killerSteam64 || !d.victimSteam64) continue;
    const tSnap = tickSamples.get(d.tick);
    const killerSample = tSnap?.get(d.killerSteam64);
    const victimSample = tSnap?.get(d.victimSteam64);
    if (!killerSample || !victimSample) continue;
    const killerEye = getEye(killerSample);
    const victimEye = [
      victimSample.origin[0] + offset[0],
      victimSample.origin[1] + offset[1],
      victimSample.origin[2] + offset[2] + 48
    ];
    const killIdx = toTickIndex(d.tick);

    for (const info of smokeInfos) {
      if (killIdx < info.csgoExp - 16 || killIdx > info.cs2VisualClear) continue;
      const dist = pointToSegmentDistance3D(info.center, killerEye, victimEye);
      if (dist <= 176.0) {
        recordConflict({
          type: "kill",
          conflictTickIndex: killIdx,
          killTickIndex: killIdx,
          killerName: d.killerName || d.killerSteam64,
          victimName: d.victimName || d.victimSteam64,
          smokeId: info.smoke.id,
          smokeDetonateTickIndex: info.smoke.detonateTickIndex,
          csgoExpireTickIndex: info.csgoExp,
          cs2ExpireTickIndex: info.cs2Exp,
          cs2VisualClearTickIndex: info.cs2VisualClear,
          remainingCs2Seconds: Number(Math.max(0, (info.cs2VisualClear - killIdx) / 64).toFixed(2)),
          minLineDistance: Number(dist.toFixed(1))
        });
      }
    }
  }

  // 2. Bullet/damage hits in 18s-22s window
  for (const h of (eventsByTick?.hurts || [])) {
    if (!h.attackerSteam64 || !h.victimSteam64 || h.dmgHealth <= 0) continue;
    if (/hegrenade|inferno|molotov|incgrenade|world|fall/i.test(h.weapon || "")) continue;
    const tSnap = tickSamples.get(h.tick);
    const attSample = tSnap?.get(h.attackerSteam64);
    const vicSample = tSnap?.get(h.victimSteam64);
    if (!attSample || !vicSample) continue;
    const attEye = getEye(attSample);
    const vicEye = [
      vicSample.origin[0] + offset[0],
      vicSample.origin[1] + offset[1],
      vicSample.origin[2] + offset[2] + 48
    ];
    const hurtIdx = toTickIndex(h.tick);

    for (const info of smokeInfos) {
      if (hurtIdx < info.csgoExp - 16 || hurtIdx > info.cs2VisualClear) continue;
      const dist = pointToSegmentDistance3D(info.center, attEye, vicEye);
      if (dist <= 176.0) {
        recordConflict({
          type: "hurt",
          conflictTickIndex: hurtIdx,
          killTickIndex: hurtIdx,
          killerName: attSample.name || h.attackerSteam64,
          victimName: vicSample.name || h.victimSteam64,
          smokeId: info.smoke.id,
          smokeDetonateTickIndex: info.smoke.detonateTickIndex,
          csgoExpireTickIndex: info.csgoExp,
          cs2ExpireTickIndex: info.cs2Exp,
          cs2VisualClearTickIndex: info.cs2VisualClear,
          remainingCs2Seconds: Number(Math.max(0, (info.cs2VisualClear - hurtIdx) / 64).toFixed(2)),
          minLineDistance: Number(dist.toFixed(1))
        });
      }
    }
  }

  // 3. Shots aimed through the cleared CS:GO smoke
  if (eventsByTick?.fires) {
    for (const [key, weaponName] of eventsByTick.fires.entries()) {
      if (isNonCombatFireWeapon(weaponName)) continue;
      const sep = key.indexOf("|");
      if (sep <= 0) continue;
      const fireTick = Number(key.slice(0, sep));
      const shooterSid = key.slice(sep + 1);
      const fireIdx = toTickIndex(fireTick);
      const activeSmokes = smokeInfos.filter(info => fireIdx >= info.csgoExp && fireIdx <= info.cs2VisualClear);
      if (activeSmokes.length === 0) continue;
      const shooterSample = tickSamples.get(fireTick)?.get(shooterSid);
      if (!shooterSample || !shooterSample.isAlive) continue;
      const eye = getEye(shooterSample);
      const fwd = forwardDirFromAngles(shooterSample.pitch, shooterSample.yaw);
      const rayEnd = [eye[0] + fwd[0] * 2400, eye[1] + fwd[1] * 2400, eye[2] + fwd[2] * 2400];

      for (const info of activeSmokes) {
        if (dist3(eye, info.center) <= 80.0) continue;
        const dist = pointToSegmentDistance3D(info.center, eye, rayEnd);
        if (dist <= 160.0) {
          recordConflict({
            type: "fire",
            conflictTickIndex: fireIdx,
            killTickIndex: fireIdx,
            killerName: shooterSample.name || shooterSid,
            victimName: weaponName.replace(/^weapon_/, ""),
            smokeId: info.smoke.id,
            smokeDetonateTickIndex: info.smoke.detonateTickIndex,
            csgoExpireTickIndex: info.csgoExp,
            cs2ExpireTickIndex: info.cs2Exp,
            cs2VisualClearTickIndex: info.cs2VisualClear,
            remainingCs2Seconds: Number(Math.max(0, (info.cs2VisualClear - fireIdx) / 64).toFixed(2)),
            minLineDistance: Number(dist.toFixed(1))
          });
        }
      }
    }
  }

  // 4. Active cross-smoke player sightlines sampled every 8 replay ticks (0.125s)
  const sightStride = Math.max(1, 8 * step);
  for (let t = windowStart; t <= windowEnd; t += sightStride) {
    const idx = toTickIndex(t);
    const activeSmokes = smokeInfos.filter(info => idx >= info.csgoExp && idx <= info.cs2VisualClear);
    if (activeSmokes.length === 0) continue;
    const tSnap = tickSamples.get(t);
    if (!tSnap) continue;
    const alive = [];
    for (const smp of tSnap.values()) {
      if (smp && smp.isAlive && (smp.teamNumber === 2 || smp.teamNumber === 3)) {
        alive.push({
          smp,
          eye: getEye(smp),
          fwd: forwardDirFromAngles(smp.pitch, smp.yaw)
        });
      }
    }
    for (let i = 0; i < alive.length; i++) {
      const a = alive[i];
      for (let j = 0; j < alive.length; j++) {
        if (i === j) continue;
        const b = alive[j];
        if (a.smp.teamNumber === b.smp.teamNumber) continue;
        const dx = b.eye[0] - a.eye[0];
        const dy = b.eye[1] - a.eye[1];
        const dz = b.eye[2] - a.eye[2];
        const abLen = Math.hypot(dx, dy, dz);
        if (abLen < 64) continue;
        const cosAng = (a.fwd[0] * dx + a.fwd[1] * dy + a.fwd[2] * dz) / abLen;
        if (cosAng < 0.927) continue; // > ~22 deg off target

        for (const info of activeSmokes) {
          if (dist3(a.eye, info.center) <= 80.0 || dist3(b.eye, info.center) <= 64.0) continue;
          const dist = pointToSegmentDistance3D(info.center, a.eye, b.eye);
          if (dist <= 150.0) {
            recordConflict({
              type: "sightline",
              conflictTickIndex: idx,
              killTickIndex: idx,
              killerName: a.smp.name || a.smp.steam64,
              victimName: b.smp.name || b.smp.steam64,
              smokeId: info.smoke.id,
              smokeDetonateTickIndex: info.smoke.detonateTickIndex,
              csgoExpireTickIndex: info.csgoExp,
              cs2ExpireTickIndex: info.cs2Exp,
              cs2VisualClearTickIndex: info.cs2VisualClear,
              remainingCs2Seconds: Number(Math.max(0, (info.cs2VisualClear - idx) / 64).toFixed(2)),
              minLineDistance: Number(dist.toFixed(1))
            });
          }
        }
      }
    }
  }

  return [...killConflicts, ...earliestBySmokeAndType.values()].sort(
    (a, b) => a.conflictTickIndex - b.conflictTickIndex || a.smokeId - b.smokeId
  );
}

function buildDirectorProjectiles(rawTracks, eventsByTick, tickSamples, windowStart, step, offset) {
  const toTickIndex = tick => Math.max(0, Math.round((tick - windowStart) / step));
  const dist3 = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
  const usedSmoke = new Set();
  const usedSmokeExpiry = new Set();
  const usedFlash = new Set();
  const usedHe = new Set();
  const usedInferno = new Set();
  const usedDecoy = new Set();

  function matchDetonateEvent(track, list, usedSet, maxTickDelta, maxDist) {
    if (!list || list.length === 0) return null;
    if (track.entityIndex > 0) {
      for (let i = 0; i < list.length; i++) {
        if (usedSet.has(i)) continue;
        const ev = list[i];
        if (ev.entityId === track.entityIndex && ev.tick >= track.spawnTick && ev.tick <= track.lastTick + maxTickDelta) {
          usedSet.add(i);
          return ev;
        }
      }
    }
    let bestIdx = -1;
    let bestScore = Infinity;
    for (let i = 0; i < list.length; i++) {
      if (usedSet.has(i)) continue;
      const ev = list[i];
      if (ev.tick < track.spawnTick) continue;
      const td = Math.abs(ev.tick - track.lastTick);
      if (td > maxTickDelta) continue;
      const d = dist3([ev.x, ev.y, ev.z], track.lastPos);
      if (d > maxDist) continue;
      const sidBonus = track.throwerSteam64 && ev.throwerSteam64 === track.throwerSteam64 ? -500 : 0;
      const score = sidBonus + d + td * 4;
      if (score < bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }
    if (bestIdx >= 0) {
      usedSet.add(bestIdx);
      return list[bestIdx];
    }
    return null;
  }

  const sortedTracks = [...rawTracks].sort((a, b) => a.spawnTick - b.spawnTick);
  const out = [];
  for (const tr of sortedTracks) {
    let kind = tr.kind;
    let detEv = null;
    if (kind === "flash_or_he") {
      detEv = matchDetonateEvent(tr, eventsByTick.flashes, usedFlash, 40, 128);
      if (detEv) {
        kind = "flash";
      } else {
        detEv = matchDetonateEvent(tr, eventsByTick.hes, usedHe, 40, 128);
        if (detEv) {
          kind = "he";
        } else {
          // Fallback to thrower active weapon/fire near spawnTick
          let detected = "flash";
          if (tr.throwerSteam64) {
            for (let dt = -6; dt <= 4; dt++) {
              const fw = eventsByTick.fires.get(`${tr.spawnTick + dt}|${tr.throwerSteam64}`);
              if (fw && fw.includes("hegrenade")) { detected = "he"; break; }
              if (fw && fw.includes("flashbang")) { detected = "flash"; break; }
              const smp = tickSamples.get(tr.spawnTick + dt)?.get(tr.throwerSteam64);
              if (smp && smp.activeWeaponDef === 44) { detected = "he"; break; }
              if (smp && smp.activeWeaponDef === 43) { detected = "flash"; break; }
            }
          }
          kind = detected;
        }
      }
    } else if (kind === "smoke") {
      detEv = matchDetonateEvent(tr, eventsByTick.smokes, usedSmoke, 48, 128);
    } else if (kind === "molotov" || kind === "incgrenade") {
      detEv = matchDetonateEvent(tr, eventsByTick.infernos, usedInferno, 36, 160);
    } else if (kind === "decoy") {
      detEv = matchDetonateEvent(tr, eventsByTick.decoys, usedDecoy, 48, 128);
    }

    const detonateTick = detEv
      ? detEv.tick
      : (kind === "smoke" && tr.didSmokeTick !== null ? tr.didSmokeTick : tr.lastTick);
    const rawDetPos = detEv
      ? [detEv.x, detEv.y, detEv.z]
      : (tr.samples.get(detonateTick) || tr.lastPos);
    const detonatePos = [
      Number((rawDetPos[0] + offset[0]).toFixed(2)),
      Number((rawDetPos[1] + offset[1]).toFixed(2)),
      Number((rawDetPos[2] + offset[2]).toFixed(2))
    ];

    const spawnTickIndex = toTickIndex(tr.spawnTick);
    const detonateTickIndex = Math.max(spawnTickIndex + 1, toTickIndex(detonateTick));
    let expireTickIndex = null;
    if (kind === "smoke") {
      let expIdx = -1;
      const list = eventsByTick.smokeExpiries || [];
      if (tr.entityIndex > 0) {
        expIdx = list.findIndex((ev, i) => !usedSmokeExpiry.has(i) && ev.entityId === tr.entityIndex && ev.tick > detonateTick);
      }
      if (expIdx < 0) {
        let bestD = Infinity;
        for (let i = 0; i < list.length; i++) {
          if (usedSmokeExpiry.has(i)) continue;
          const ev = list[i];
          if (ev.tick <= detonateTick) continue;
          const d = dist3([ev.x, ev.y, ev.z], rawDetPos);
          if (d <= 96 && d < bestD) {
            bestD = d;
            expIdx = i;
          }
        }
      }
      if (expIdx >= 0) {
        usedSmokeExpiry.add(expIdx);
        expireTickIndex = toTickIndex(list[expIdx].tick);
      } else {
        expireTickIndex = detonateTickIndex + 1152;
      }
    }
    const sampleKeys = [...tr.samples.keys()].sort((a, b) => a - b);

    function sampleAtSrcTick(srcT) {
      const exact = tr.samples.get(srcT);
      if (exact) return exact;
      if (sampleKeys.length === 0) return tr.initPos;
      if (srcT <= sampleKeys[0]) return tr.samples.get(sampleKeys[0]);
      const lastKey = sampleKeys[sampleKeys.length - 1];
      if (srcT >= lastKey) return tr.samples.get(lastKey);
      let lo = sampleKeys[0];
      let hi = lastKey;
      for (let i = 0; i < sampleKeys.length - 1; i++) {
        if (sampleKeys[i] <= srcT && sampleKeys[i + 1] >= srcT) {
          lo = sampleKeys[i];
          hi = sampleKeys[i + 1];
          break;
        }
      }
      const p0 = tr.samples.get(lo);
      const p1 = tr.samples.get(hi);
      if (!p1 || hi === lo) return p0;
      const frac = (srcT - lo) / (hi - lo);
      return [
        p0[0] + (p1[0] - p0[0]) * frac,
        p0[1] + (p1[1] - p0[1]) * frac,
        p0[2] + (p1[2] - p0[2]) * frac
      ];
    }

    const points = [];
    for (let k = spawnTickIndex; k <= detonateTickIndex; k++) {
      const srcT = windowStart + k * step;
      const p = k === detonateTickIndex ? rawDetPos : sampleAtSrcTick(srcT);
      points.push([
        Number((p[0] + offset[0]).toFixed(2)),
        Number((p[1] + offset[1]).toFixed(2)),
        Number((p[2] + offset[2]).toFixed(2))
      ]);
    }

    out.push({
      id: out.length,
      kind,
      throwerSteam64: tr.throwerSteam64,
      spawnTick: tr.spawnTick,
      spawnTickIndex,
      detonateTick,
      detonateTickIndex,
      expireTickIndex,
      bounces: tr.bounces,
      initPos: [
        Number((tr.initPos[0] + offset[0]).toFixed(2)),
        Number((tr.initPos[1] + offset[1]).toFixed(2)),
        Number((tr.initPos[2] + offset[2]).toFixed(2))
      ],
      initVel: [
        Number(tr.initVel[0].toFixed(2)),
        Number(tr.initVel[1].toFixed(2)),
        Number(tr.initVel[2].toFixed(2))
      ],
      detonatePos,
      points
    });
  }
  return out;
}

let cachedProxyEndpoint = undefined;

function parseProxyHostPort(rawSpec, preferProto = "https") {
  if (!rawSpec || typeof rawSpec !== "string") return null;
  let chosen = rawSpec.trim();
  if (!chosen) return null;
  if (chosen.includes("=")) {
    const parts = chosen.split(";").map(s => s.trim()).filter(Boolean);
    const kv = new Map();
    for (const p of parts) {
      const eq = p.indexOf("=");
      if (eq > 0) kv.set(p.slice(0, eq).trim().toLowerCase(), p.slice(eq + 1).trim());
    }
    chosen = kv.get(preferProto) || kv.get("https") || kv.get("http") || parts[0];
  }
  if (!chosen) return null;
  if (!/^https?:\/\//i.test(chosen)) chosen = `http://${chosen}`;
  try {
    const u = new URL(chosen);
    const port = Number(u.port || 80);
    if (!u.hostname || !Number.isFinite(port) || port <= 0) return null;
    return { host: u.hostname, port };
  } catch {
    return null;
  }
}

function getSystemProxyEndpoint() {
  if (cachedProxyEndpoint !== undefined) return cachedProxyEndpoint;
  const envSpec = process.env.HTTPS_PROXY || process.env.https_proxy ||
    process.env.HTTP_PROXY || process.env.http_proxy ||
    process.env.ALL_PROXY || process.env.all_proxy || "";
  let parsed = parseProxyHostPort(envSpec, "https");
  if (!parsed && process.platform === "win32") {
    try {
      const regOut = execFileSync("reg", [
        "query",
        "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings"
      ], { encoding: "utf8", timeout: 3000, stdio: ["ignore", "pipe", "ignore"] });
      const enableMatch = regOut.match(/ProxyEnable\s+REG_DWORD\s+0x([0-9a-f]+)/i);
      const serverMatch = regOut.match(/ProxyServer\s+REG_SZ\s+([^\r\n]+)/i);
      if (enableMatch && parseInt(enableMatch[1], 16) !== 0 && serverMatch) {
        parsed = parseProxyHostPort(serverMatch[1], "https");
      }
    } catch {
      // ignore registry read error
    }
  }
  cachedProxyEndpoint = parsed || null;
  return cachedProxyEndpoint;
}

function openHttpsViaProxy(targetUrl, proxy, callback) {
  const port = Number(targetUrl.port || 443);
  const authority = `${targetUrl.hostname}:${port}`;
  const connectReq = http.request({
    host: proxy.host,
    port: proxy.port,
    method: "CONNECT",
    path: authority,
    timeout: 10000
  });
  connectReq.once("connect", (res, socket) => {
    if (res.statusCode !== 200) {
      socket.destroy();
      callback(new Error(`Proxy CONNECT ${authority} failed with HTTP ${res.statusCode}`));
      return;
    }
    const tlsSock = tls.connect({
      socket,
      servername: targetUrl.hostname
    });
    tlsSock.once("error", err => callback(err));
    tlsSock.once("secureConnect", () => callback(null, tlsSock));
  });
  connectReq.once("timeout", () => connectReq.destroy(new Error(`Proxy CONNECT timeout (${authority})`)));
  connectReq.once("error", err => callback(err));
  connectReq.end();
}

let cachedProxyHttpsAgent = undefined;

function getProxyHttpsAgent(proxy) {
  if (!proxy) return undefined;
  if (cachedProxyHttpsAgent) return cachedProxyHttpsAgent;
  const agent = new https.Agent({ keepAlive: false });
  agent.createConnection = (opts, cb) => {
    const targetUrl = new URL(`https://${opts.host || opts.hostname}:${opts.port || 443}`);
    openHttpsViaProxy(targetUrl, proxy, cb);
  };
  cachedProxyHttpsAgent = agent;
  return agent;
}

function fetchBufferWithRedirects(url, maxRedirects = 5) {
  return new Promise((resolve, reject) => {
    const u = new URL(url);
    const isHttps = u.protocol === "https:";
    const proxy = getSystemProxyEndpoint();

    function handleResponse(res) {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location && maxRedirects > 0) {
        const nextUrl = new URL(res.headers.location, url).toString();
        res.resume();
        resolve(fetchBufferWithRedirects(nextUrl, maxRedirects - 1));
        return;
      }
      if (res.statusCode !== 200) {
        res.resume();
        reject(new Error(`HTTP ${res.statusCode} fetching ${url}`));
        return;
      }
      const chunks = [];
      res.on("data", c => chunks.push(c));
      res.on("end", () => resolve(Buffer.concat(chunks)));
    }

    let req;
    if (proxy && isHttps) {
      req = https.get(url, {
        agent: getProxyHttpsAgent(proxy),
        headers: { "User-Agent": "DemoRecorder/1.0 (CS2-Replay-Pipeline)" },
        timeout: 12000
      }, handleResponse);
    } else if (proxy && !isHttps) {
      req = http.request({
        host: proxy.host,
        port: proxy.port,
        path: url,
        method: "GET",
        headers: { Host: u.host, "User-Agent": "DemoRecorder/1.0 (CS2-Replay-Pipeline)" },
        timeout: 12000
      }, handleResponse);
      req.end();
    } else {
      const mod = isHttps ? https : http;
      req = mod.get(url, {
        headers: { "User-Agent": "DemoRecorder/1.0 (CS2-Replay-Pipeline)" },
        timeout: 12000
      }, handleResponse);
    }
    req.on("timeout", () => req.destroy(new Error(`Timeout fetching ${url}`)));
    req.on("error", reject);
  });
}

function isValidAvatarPng(buf) {
  return Buffer.isBuffer(buf) && buf.length > 8 && buf.length <= MAX_AVATAR_PNG_BYTES && buf.subarray(0, 8).equals(PNG_MAGIC);
}

function convertImageBufferToAvatarPng(imgBytes, steam64Str) {
  if (isValidAvatarPng(imgBytes)) return imgBytes;
  const tmpDir = os.tmpdir();
  const stamp = `${steam64Str}_${Date.now()}_${Math.random().toString(16).slice(2, 8)}`;
  const tmpIn = path.join(tmpDir, `av_in_${stamp}.img`);
  const tmpOut = path.join(tmpDir, `av_out_${stamp}.png`);
  try {
    fs.writeFileSync(tmpIn, imgBytes);
    const tries = [
      "scale=64:64:flags=lanczos",
      "scale=64:64:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=128[p];[s1][p]paletteuse",
      "scale=48:48:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=96[p];[s1][p]paletteuse"
    ];
    for (const vf of tries) {
      execFileSync("ffmpeg", [
        "-y", "-loglevel", "error",
        "-i", tmpIn,
        "-vf", vf,
        "-frames:v", "1",
        "-compression_level", "9",
        tmpOut
      ], { stdio: "pipe", timeout: 15000 });
      const outBuf = fs.readFileSync(tmpOut);
      if (isValidAvatarPng(outBuf)) return outBuf;
    }
    throw new Error(`Converted PNG exceeded ${MAX_AVATAR_PNG_BYTES} bytes for ${steam64Str}`);
  } finally {
    try { if (fs.existsSync(tmpIn)) fs.unlinkSync(tmpIn); } catch {}
    try { if (fs.existsSync(tmpOut)) fs.unlinkSync(tmpOut); } catch {}
  }
}

async function resolvePlayerAvatars(tracks, avatarsDir, enabled, fetchSteamAvatars) {
  if (!enabled) return { resources: [], manifestEntries: [] };
  if (!fetchSteamAvatars && !fs.existsSync(avatarsDir)) {
    return { resources: [], manifestEntries: [] };
  }
  fs.mkdirSync(avatarsDir, { recursive: true });
  const seen = new Set();
  const resources = [];
  const manifestEntries = [];

  for (const tr of tracks) {
    const sid = tr.steam64Str;
    if (!sid || seen.has(sid)) continue;
    seen.add(sid);
    const cachePath = path.join(avatarsDir, `${sid}.png`);
    let pngBytes = null;
    try {
      if (fs.existsSync(cachePath)) {
        const cached = fs.readFileSync(cachePath);
        if (isValidAvatarPng(cached)) pngBytes = cached;
      }
      if (!pngBytes && fetchSteamAvatars) {
        const xmlBuf = await fetchBufferWithRedirects(`https://steamcommunity.com/profiles/${sid}?xml=1`);
        const xml = xmlBuf.toString("utf8");
        const m =
          xml.match(/<avatarMedium>(?:<!\[CDATA\[)?\s*(https?:\/\/[^\]\s<]+)\s*(?:\]\]>)?<\/avatarMedium>/i) ||
          xml.match(/<avatarFull>(?:<!\[CDATA\[)?\s*(https?:\/\/[^\]\s<]+)\s*(?:\]\]>)?<\/avatarFull>/i) ||
          xml.match(/<avatarIcon>(?:<!\[CDATA\[)?\s*(https?:\/\/[^\]\s<]+)\s*(?:\]\]>)?<\/avatarIcon>/i);
        if (!m || !m[1]) throw new Error(`No avatar URL found in Steam profile XML for ${sid}`);
        const imgBuf = await fetchBufferWithRedirects(m[1]);
        pngBytes = convertImageBufferToAvatarPng(imgBuf, sid);
        fs.writeFileSync(cachePath, pngBytes);
      }
      if (!pngBytes) continue;
      const relPath = `avatars/${sid}.png`;
      resources.push({ path: relPath, bytes: pngBytes });
      manifestEntries.push({
        steam_id: tr.steamId,
        format: "png",
        sha256: sha256Hex(pngBytes),
        path: relPath,
        source: fetchSteamAvatars ? "steam_profile" : "custom_override",
        bytes: pngBytes.length
      });
    } catch (err) {
      console.error(`[WARN] avatar skipped for ${tr.playerName} (${sid}): ${err && err.message ? err.message : err}`);
    }
  }
  return { resources, manifestEntries };
}

function buildPlayerTrack(steam64Str, windowStart, windowEnd, step, samplesMap, events, map, round, offset, projectiles, liftOpts = {}) {
  const groundZLift = Number.isFinite(liftOpts.groundZLift) ? liftOpts.groundZLift : CROSS_ENGINE_GROUND_Z_LIFT;
  const crouchZLift = Number.isFinite(liftOpts.crouchZLift) ? liftOpts.crouchZLift : CROSS_ENGINE_CROUCH_Z_LIFT;
  const startPlayer = samplesMap.get(windowStart)?.get(steam64Str);
  if (!startPlayer || !startPlayer.isAlive) return null;

  const deathTick = events.deaths.find(d => d.victimSteam64 === steam64Str && d.tick >= windowStart)?.tick;
  const maxSampleTick = deathTick !== undefined ? Math.min(windowEnd, deathTick + step) : windowEnd;
  const syntheticKnifeAttacks = collectSyntheticKnifeAttacks(events, windowStart, windowEnd);

  const pickedTicks = [];
  for (let t = windowStart; t <= maxSampleTick; t += step) {
    const evenRaw = samplesMap.get(t)?.get(steam64Str);
    let raw = evenRaw;
    if (step === 2 && t + 1 <= maxSampleTick) {
      const oddKey = `${t + 1}|${steam64Str}`;
      const hasShotOnOdd = events.fires.has(oddKey) || syntheticKnifeAttacks.has(oddKey) || events.deaths.some(d => d.tick === t + 1 && d.killerSteam64 === steam64Str);
      if (hasShotOnOdd && !events.fires.has(`${t}|${steam64Str}`) && !syntheticKnifeAttacks.has(`${t}|${steam64Str}`)) {
        const oddRaw = samplesMap.get(t + 1)?.get(steam64Str);
        if (oddRaw && evenRaw) {
          // Keep movement origin/velocity strictly on the even tick to prevent 1.5x/0.5x spray stutter,
          // while aligning aim angles and weapon state to the odd shot tick.
          raw = {
            ...evenRaw,
            pitch: oddRaw.pitch,
            yaw: oddRaw.yaw,
            activeWeaponDef: oddRaw.activeWeaponDef
          };
        } else if (oddRaw) {
          raw = oddRaw;
        }
      }
    }
    if (!raw && step === 2 && t + 1 <= maxSampleTick) {
      raw = samplesMap.get(t + 1)?.get(steam64Str);
    }
    if (!raw && pickedTicks.length > 0) {
      raw = pickedTicks[pickedTicks.length - 1].raw;
    }
    if (!raw) continue;
    // Allow at most 1 post-death snapshot for final motion delta; stop once dead after that
    pickedTicks.push({ slotTick: t, sampleTick: t, raw });
    if (!raw.isAlive) break;
  }

  if (pickedTicks.length < 2) return null;

  const plantIntervals = [];
  const defuseIntervals = [];
  let plantedTickInWindow = null;
  let openPlantStart = null;
  let openDefuseStart = null;
  for (const bev of [...(events.bombs || [])].sort((a, b) => a.tick - b.tick)) {
    if (bev.playerSteam64 !== steam64Str) continue;
    if (bev.kind === "bomb_beginplant") {
      openPlantStart = bev.tick;
    } else if (bev.kind === "bomb_planted") {
      if (plantedTickInWindow === null) plantedTickInWindow = bev.tick;
      if (openPlantStart !== null) {
        plantIntervals.push([openPlantStart, Math.min(windowEnd, bev.tick + step * 2)]);
        openPlantStart = null;
      }
    } else if (bev.kind === "bomb_abortplant") {
      if (openPlantStart !== null) {
        plantIntervals.push([openPlantStart, bev.tick]);
        openPlantStart = null;
      }
    } else if (bev.kind === "bomb_begindefuse") {
      openDefuseStart = bev.tick;
    } else if (bev.kind === "bomb_defused") {
      if (openDefuseStart !== null) {
        defuseIntervals.push([openDefuseStart, Math.min(windowEnd, bev.tick + step * 4)]);
        openDefuseStart = null;
      }
    } else if (bev.kind === "bomb_abortdefuse") {
      if (openDefuseStart !== null) {
        defuseIntervals.push([openDefuseStart, bev.tick]);
        openDefuseStart = null;
      }
    }
  }
  if (openPlantStart !== null) plantIntervals.push([openPlantStart, Math.min(windowEnd, openPlantStart + Math.round(step * 64 * 4))]);
  if (openDefuseStart !== null) defuseIntervals.push([openDefuseStart, windowEnd]);

  const rawRows = pickedTicks.map((pt, idx) => {
    const r = pt.raw;
    const prevSample = idx > 0 ? pickedTicks[idx - 1].raw : r;
    const nextSample = idx + 1 < pickedTicks.length ? pickedTicks[idx + 1].raw : r;
    const t0 = pt.slotTick;
    let held = 0n;
    let pulse = 0n;
    const oddSubticks = [];

    const stepPre = idx > 0 ? pickedTicks[idx - 1].raw : r;
    const stepPost = idx > 0 ? r : (pickedTicks.length > 1 ? pickedTicks[1].raw : r);
    const { forwardMove, leftMove } = computeMoveAxesFromStep(
      stepPre.velocity,
      stepPost.velocity,
      stepPost.yaw,
      (stepPre.entityFlags & 1) !== 0
    );
    if (forwardMove > 0.25) held |= IN_FORWARD;
    else if (forwardMove < -0.25) held |= IN_BACK;
    if (leftMove > 0.25) held |= IN_MOVELEFT;
    else if (leftMove < -0.25) held |= IN_MOVERIGHT;
    const isUncrouching = !r.ducked && r.duckAmount > 0.05 && (
      nextSample.duckAmount < r.duckAmount - 0.005 ||
      (prevSample.duckAmount > r.duckAmount + 0.005 && nextSample.duckAmount <= r.duckAmount + 0.005)
    );
    if (r.desiresDuck && !isUncrouching) held |= IN_DUCK;
    if (r.isWalking) held |= IN_SPEED;
    if (r.activeWeaponDef === 49 && plantIntervals.some(([a, b]) => t0 >= a && t0 <= b)) {
      held |= IN_ATTACK;
    }
    if (defuseIntervals.some(([a, b]) => t0 >= a && t0 <= b)) {
      held |= IN_USE;
    }

    for (let dt = 0; dt < step; dt++) {
      const subT = t0 + dt;
      const key = `${subT}|${steam64Str}`;
      if (events.fires.has(key)) {
        pulse |= IN_ATTACK;
        if (step === 2 && dt === 1) {
          oddSubticks.push({ when: 0.5, button: Number(IN_ATTACK), pressed: 1.0 });
          oddSubticks.push({ when: 0.75, button: Number(IN_ATTACK), pressed: 0.0 });
        }
      } else if (syntheticKnifeAttacks.has(key)) {
        const sk = syntheticKnifeAttacks.get(key);
        pulse |= sk.button;
        if (step === 2 && dt === 1) {
          oddSubticks.push({ when: 0.5, button: Number(sk.button), pressed: 1.0 });
          oddSubticks.push({ when: 0.75, button: Number(sk.button), pressed: 0.0 });
        }
      }
      if (events.jumps.has(key) || ((prevSample.entityFlags & 1) !== 0 && (r.entityFlags & 1) === 0 && dt === 0)) {
        pulse |= IN_JUMP;
        if (step === 2 && dt === 1) {
          oddSubticks.push({ when: 0.5, button: Number(IN_JUMP), pressed: 1.0 });
          oddSubticks.push({ when: 0.75, button: Number(IN_JUMP), pressed: 0.0 });
        }
      }
      if (events.zooms.has(key)) pulse |= IN_ATTACK2;
      if (events.reloads.has(key)) pulse |= IN_RELOAD;
    }
    if (idx > 0 && r.zoomLevel !== prevSample.zoomLevel && (pulse & IN_ATTACK2) === 0n) {
      pulse |= IN_ATTACK2;
    }
    if ((pulse & IN_ATTACK) !== 0n && (pulse & IN_ATTACK2) !== 0n &&
        !oddSubticks.some(s => s.button === Number(IN_ATTACK))) {
      oddSubticks.push({ when: 0.25, button: Number(IN_ATTACK), pressed: 1.0 });
      oddSubticks.push({ when: 0.5, button: Number(IN_ATTACK), pressed: 0.0 });
    }
    if (idx > 0 && r.isInspecting && !prevSample.isInspecting) {
      pulse |= IN_LOOKATWEAPON;
    }

    return {
      slotTick: t0,
      raw: r,
      forwardMove,
      leftMove,
      held: held | pulse,
      pulse,
      oddSubticks
    };
  });

  // Synthesize pin-pull hold + release edge for thrown grenades so CS2 bots physically throw them
  // with left-click, middle-click (both), or right-click underhand matching CS:GO throw velocity.
  for (let idx = 0; idx < rawRows.length; idx++) {
    const def = rawRows[idx].raw.activeWeaponDef;
    let fired = false;
    let firedName = "";
    for (let dt = 0; dt < step; dt++) {
      const fw = events.fires.get(`${rawRows[idx].slotTick + dt}|${steam64Str}`);
      if (fw !== undefined) {
        fired = true;
        firedName = fw;
        break;
      }
    }
    const isGrenadeFire = isGrenadeDefIndex(def) ||
      /flashbang|hegrenade|smokegrenade|molotov|incgrenade|decoy/i.test(firedName);
    if (!fired || !isGrenadeFire) continue;

    let throwMask = IN_ATTACK;
    if (Array.isArray(projectiles)) {
      const matchedProj = projectiles.find(
        p => p.throwerSteam64 === steam64Str &&
             p.spawnTick >= rawRows[idx].slotTick - 4 &&
             p.spawnTick <= rawRows[idx].slotTick + 16
      );
      if (matchedProj) {
        const tv = rawRows[idx].raw.velocity || [0, 0, 0];
        const relSpeed = Math.hypot(
          matchedProj.initVel[0] - tv[0],
          matchedProj.initVel[1] - tv[1],
          matchedProj.initVel[2] - tv[2]
        );
        if (relSpeed < 360) throwMask = IN_ATTACK2;
        else if (relSpeed < 560) throwMask = IN_ATTACK | IN_ATTACK2;
      }
    }

    const matchDef = isGrenadeDefIndex(def) ? def : (idx > 0 ? rawRows[idx - 1].raw.activeWeaponDef : -1);
    const releaseIdx = (idx + 1 < rawRows.length && matchDef > 0 && rawRows[idx + 1].raw.activeWeaponDef === matchDef)
      ? idx + 1
      : idx;
    const minHoldIdx = releaseIdx <= 4 ? 0 : Math.max(0, releaseIdx - 16);
    for (let j = releaseIdx - 1; j >= minHoldIdx; j--) {
      if (matchDef > 0 && rawRows[j].raw.activeWeaponDef !== matchDef) break;
      if (!isGrenadeDefIndex(rawRows[j].raw.activeWeaponDef)) break;
      rawRows[j].held |= throwMask;
    }
    const throwBtns = IN_ATTACK | IN_ATTACK2;
    if (releaseIdx !== idx) {
      rawRows[idx].pulse &= ~throwBtns;
      if (rawRows[idx].oddSubticks.length > 0) {
        rawRows[idx].oddSubticks = rawRows[idx].oddSubticks.filter(
          st => st.button !== Number(IN_ATTACK) && st.button !== Number(IN_ATTACK2)
        );
      }
    }
    rawRows[releaseIdx].held &= ~throwBtns;
    rawRows[releaseIdx].pulse &= ~throwBtns;
    if (rawRows[releaseIdx].oddSubticks.length > 0) {
      rawRows[releaseIdx].oddSubticks = rawRows[releaseIdx].oddSubticks.filter(
        st => st.button !== Number(IN_ATTACK) && st.button !== Number(IN_ATTACK2)
      );
    }
  }

  // Build N+1 snapshots (i=0..N) and N command frames (pair pre=i, post=i+1)
  let prevButtons = 0n;
  const snapshots = rawRows.map((row, idx) => {
    const r = row.raw;
    const b1 = row.held;
    const b2 = idx === 0 ? (b1 & row.pulse) : ((b1 ^ prevButtons) & U64_MASK);
    const b3 = (row.pulse & prevButtons) & U64_MASK;
    prevButtons = b1;
    const isGrounded = (r.entityFlags & 1) !== 0;
    const isCrouched = !!(r.ducked || r.duckAmount > 0.5);
    const zLift = !isGrounded ? 0 : (isCrouched ? crouchZLift : groundZLift);
    return {
      origin: [r.origin[0] + offset[0], r.origin[1] + offset[1], r.origin[2] + offset[2] + zLift],
      velocity: r.velocity,
      pitch: r.pitch,
      yaw: r.yaw,
      roll: 0,
      entityFlags: r.entityFlags,
      moveType: r.moveType,
      buttons: b1,
      buttons1: b2,
      buttons2: b3,
      duckAmount: r.duckAmount,
      duckSpeed: r.duckSpeed,
      ladderNormal: r.ladderNormal,
      ducked: r.ducked,
      ducking: r.ducking,
      desiresDuck: r.desiresDuck
    };
  });

  const frames = [];
  const subticks = [];
  const weaponDefIndices = [];
  for (let i = 0; i < rawRows.length - 1; i++) {
    const preRow = rawRows[i];
    const postRow = rawRows[i + 1];
    const postSnap = snapshots[i + 1];
    const f = {
      forwardMove: postRow.forwardMove,
      leftMove: postRow.leftMove,
      pitch: postSnap.pitch,
      yaw: postSnap.yaw,
      buttons: postSnap.buttons,
      buttons1: postSnap.buttons1,
      buttons2: postSnap.buttons2,
      fields: 0x1f, // forward | left | up | view_angles | buttons (bit 6 clear)
      numSubtick: postRow.oddSubticks.length
    };
    frames.push(f);
    for (const st of postRow.oddSubticks) subticks.push(st);
    weaponDefIndices.push(preRow.raw.activeWeaponDef);
  }

  function buildWeaponCountMap(defs) {
    const map = new Map();
    for (const rawDef of defs || []) {
      const def = rawDef | 0;
      if (def <= 0 || def > 65535) continue;
      map.set(def, Math.min(64, (map.get(def) || 0) + 1));
    }
    return new Map([...map.entries()].sort((a, b) => a[0] - b[0]));
  }
  function weaponCountMapsEqual(a, b) {
    if (a.size !== b.size) return false;
    for (const [k, v] of a) {
      if (b.get(k) !== v) return false;
    }
    return true;
  }

  const steamId = BigInt(steam64Str);
  const inventorySnapshots = [];
  let prevCounts = null;
  let prevArmor = 0;
  let prevHelmet = false;
  let prevDefuser = false;
  for (let i = 0; i < frames.length; i++) {
    const r = rawRows[i].raw;
    const curCounts = buildWeaponCountMap(r.inventoryDefs);
    const changed =
      i === 0 ||
      !weaponCountMapsEqual(prevCounts, curCounts) ||
      r.armor !== prevArmor ||
      r.hasHelmet !== prevHelmet ||
      r.hasDefuser !== prevDefuser;
    if (!changed) continue;
    const weaponDefCounts = [...curCounts.entries()].map(([weapon_def_index, count]) => ({
      weapon_def_index,
      count,
      acquired: i === 0 ? true : count > (prevCounts.get(weapon_def_index) || 0)
    }));
    const gearAcquired = i === 0
      ? ((r.armor > 0 ? 1 : 0) | (r.hasHelmet ? 2 : 0) | (r.hasDefuser ? 4 : 0))
      : ((r.armor > prevArmor ? 1 : 0) | (r.hasHelmet && !prevHelmet ? 2 : 0) | (r.hasDefuser && !prevDefuser ? 4 : 0));
    inventorySnapshots.push({
      tick_index: i,
      tick: i,
      steam_id: steamId,
      weapon_def_counts: weaponDefCounts,
      armor_value: r.armor,
      has_helmet: r.hasHelmet,
      has_defuser: r.hasDefuser,
      gear_acquired: gearAcquired
    });
    prevCounts = curCounts;
    prevArmor = r.armor;
    prevHelmet = r.hasHelmet;
    prevDefuser = r.hasDefuser;
  }

  const hifiEvents = [];
  if (plantedTickInWindow !== null && frames.length > 0) {
    const plantIdx = Math.max(0, Math.min(frames.length - 1, Math.round((plantedTickInWindow - windowStart) / step)));
    hifiEvents.push({
      tick_index: plantIdx,
      tick: plantIdx,
      kind: "bomb_planted",
      actor_steam_id: steamId
    });
  }

  const hifiMeta = {
    schema_version: 5,
    round_start_balance: startPlayer.account,
    ping_tick_indices: [],
    events: hifiEvents,
    inventory_snapshots: inventorySnapshots
  };
  const metaJsonBytes = Buffer.from(stringifyJsonWithBigInt(hifiMeta, 0), "utf8");
  const preloadSet = new Set();
  for (const w of weaponDefIndices) if (w > 0) preloadSet.add(w);
  for (const snap of inventorySnapshots) {
    for (const item of snap.weapon_def_counts) {
      if (item.weapon_def_index > 0) preloadSet.add(item.weapon_def_index);
    }
  }

  const sideStr = startPlayer.teamNumber === 2 ? "t" : "ct";
  const roundPadded = String(round).padStart(2, "0");
  const relPath = `round${roundPadded}/${sideStr}/${steam64Str}_${slugifyName(startPlayer.name, "player")}.dtr`;

  const groundPlan = extractTrackGroundPlan(rawRows, offset);

  return {
    relPath,
    steamId,
    steam64Str,
    playerName: startPlayer.name,
    side: startPlayer.teamNumber,
    sideStr,
    round,
    map,
    snapshots,
    ktrackAlive: pickedTicks.map(pt => Boolean(pt.raw.isAlive)),
    frames,
    subticks,
    weaponDefIndices,
    preloadWeaponDefIndices: [...preloadSet],
    firstWeaponDefIndex: startPlayer.activeWeaponDef > 0 ? startPlayer.activeWeaponDef : null,
    loadout: {
      weapon_def_indices: [...new Set(startPlayer.inventoryDefs)],
      armor_value: startPlayer.armor,
      has_helmet: startPlayer.hasHelmet,
      has_defuser: startPlayer.hasDefuser
    },
    metaJsonBytes,
    groundPlan
  };
}

function patchDtrResourcesMap(resources, liveMapName) {
  const cleanMap = String(liveMapName || "").trim();
  if (!cleanMap) return resources;
  const rx = /("map"\s*:\s*)"(?:[^"\\]|\\.)*"/;
  return resources.map(res => {
    if (res.path !== "manifest.json" && res.path !== "library.json") return res;
    const text = res.bytes.toString("utf8");
    if (!rx.test(text)) {
      throw new Error(`Cannot locate "map" field inside ${res.path}`);
    }
    const patched = text.replace(rx, (_, pfx) => `${pfx}${JSON.stringify(cleanMap)}`);
    return { path: res.path, bytes: Buffer.from(patched, "utf8") };
  });
}

function rebakeDtrFromQueriesAndCache(args) {
  if (!args.groundQueries || !fs.existsSync(args.groundQueries)) {
    throw new Error(`Missing --ground-queries file: ${args.groundQueries}`);
  }
  const queriesDoc = JSON.parse(fs.readFileSync(args.groundQueries, "utf8").replace(/^\uFEFF/, ""));
  const mapName = String(queriesDoc.map || args.targetMap || "");
  const vpkSig = computeMapVpkSig(args.cs2MapsDir, mapName);
  const cachePath = args.groundCache || defaultGroundCachePath(mapName);
  const cacheObj = loadGroundCache(cachePath, mapName, vpkSig);

  let mergedCount = 0;
  if (args.mergeProbeResults) {
    if (!fs.existsSync(args.mergeProbeResults)) {
      throw new Error(`Missing --merge-probe-results file: ${args.mergeProbeResults}`);
    }
    const probeDoc = JSON.parse(fs.readFileSync(args.mergeProbeResults, "utf8").replace(/^\uFEFF/, ""));
    const resMap = (probeDoc && probeDoc.results && typeof probeDoc.results === "object") ? probeDoc.results : {};
    for (const [k, v] of Object.entries(resMap)) {
      if (!v || typeof v !== "object") continue;
      cacheObj.entries[k] = {
        hit: Boolean(v.hit),
        z: Number(v.z || 0),
        xyDrift: Number(v.xyDrift || 0),
        pass: Number(v.pass || 0)
      };
      mergedCount++;
    }
    if (vpkSig) cacheObj.vpkSig = vpkSig;
    saveGroundCache(cachePath, cacheObj);
  }

  const resources = readDtrContainerResources(args.rebakeDtr);
  const trackMetaByPath = new Map();
  for (const tm of (queriesDoc.trackMeta || [])) {
    if (tm && tm.resourcePath) trackMetaByPath.set(tm.resourcePath, tm);
  }

  const fallbackGroundLift = Number.isFinite(queriesDoc.groundZLift) ? queriesDoc.groundZLift : args.groundZLift;
  const fallbackCrouchLift = Number.isFinite(queriesDoc.crouchZLift) ? queriesDoc.crouchZLift : args.crouchZLift;

  let tracksRebaked = 0;
  let totalGroundedSnaps = 0;
  let totalBakedGroundedSnaps = 0;
  let totalFallbackGroundedSnaps = 0;
  let totalSumAbsDelta = 0;
  let overallMaxAbsDelta = 0;
  const bakedZBySteam64 = new Map();

  const updatedResources = resources.map(res => {
    const tm = trackMetaByPath.get(res.path);
    if (!tm) return res;
    const baked = computeBakedZAndVz(tm, cacheObj.entries, fallbackGroundLift, fallbackCrouchLift);
    const patchedBytes = patchPlayerRecSnapshotZAndVz(res.bytes, res.path, baked.newZ, baked.newVz);
    if (tm.steam64) bakedZBySteam64.set(String(tm.steam64), baked.newZ);
    tracksRebaked++;
    totalGroundedSnaps += baked.stats.groundedSnaps;
    totalBakedGroundedSnaps += baked.stats.bakedGroundedSnaps;
    totalFallbackGroundedSnaps += baked.stats.fallbackGroundedSnaps;
    totalSumAbsDelta += baked.stats.sumAbsDelta;
    if (baked.stats.maxAbsDelta > overallMaxAbsDelta) overallMaxAbsDelta = baked.stats.maxAbsDelta;
    return { path: res.path, bytes: patchedBytes };
  });

  let finalResources = updatedResources;
  let effectiveDtrMap = mapName;
  if (args.dtrMap) {
    finalResources = patchDtrResourcesMap(updatedResources, args.dtrMap);
    effectiveDtrMap = args.dtrMap;
  }

  const tmpOut = `${args.rebakeDtr}.tmp.${process.pid}`;
  writeDtrContainer(tmpOut, finalResources);
  fs.renameSync(tmpOut, args.rebakeDtr);
  const ktrackPath = args.rebakeDtr.replace(/\.dtr$/i, "") + ".ktrack";
  const ktrackRebaked = rebakeKinematicTrackFile(ktrackPath, bakedZBySteam64);

  let verified = null;
  if (args.verify) {
    verified = verifyDtrContainerStrict(args.rebakeDtr);
  }

  const bakedGroundedPct = totalGroundedSnaps > 0
    ? Number(((totalBakedGroundedSnaps * 100) / totalGroundedSnaps).toFixed(2))
    : 100;
  const meanAbsDelta = totalGroundedSnaps > 0
    ? Number((totalSumAbsDelta / totalGroundedSnaps).toFixed(3))
    : 0;

  console.log(JSON.stringify({
    ok: true,
    rebaked: true,
    out: args.rebakeDtr,
    map: mapName,
    dtrMap: effectiveDtrMap,
    cachePath,
    mergedCount,
    tracksRebaked,
    totalGroundedSnaps,
    bakedGroundedSnaps: totalBakedGroundedSnaps,
    fallbackGroundedSnaps: totalFallbackGroundedSnaps,
    bakedGroundedPct,
    meanAbsDelta,
    maxAbsDelta: Number(overallMaxAbsDelta.toFixed(3)),
    verified
  }));
}

function pbdemsReadVarint(buf, pos) {
  let val = 0;
  let shift = 0;
  while (pos < buf.length) {
    const b = buf[pos++];
    val |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) return { val: val >>> 0, pos };
    shift += 7;
  }
  return { val: 0, pos };
}

function pbdemsWriteVarint(v) {
  let n = v >>> 0;
  const out = [];
  while (n >= 0x80) {
    out.push((n & 0x7f) | 0x80);
    n >>>= 7;
  }
  out.push(n);
  return Buffer.from(out);
}

function snappyUncompressBlock(src) {
  let { val: outLen, pos } = pbdemsReadVarint(src, 0);
  const out = Buffer.allocUnsafe(outLen);
  let op = 0;
  while (pos < src.length && op < outLen) {
    const tag = src[pos++];
    const type = tag & 3;
    if (type === 0) {
      let len = (tag >>> 2) + 1;
      if (len > 60) {
        const extra = len - 60;
        len = 0;
        for (let i = 0; i < extra; i++) len |= src[pos++] << (8 * i);
        len += 1;
      }
      src.copy(out, op, pos, pos + len);
      pos += len;
      op += len;
    } else {
      let len;
      let off;
      if (type === 1) {
        len = ((tag >>> 2) & 7) + 4;
        off = ((tag & 0xe0) << 3) | src[pos++];
      } else if (type === 2) {
        len = (tag >>> 2) + 1;
        off = src[pos] | (src[pos + 1] << 8);
        pos += 2;
      } else {
        len = (tag >>> 2) + 1;
        off = (src[pos] | (src[pos + 1] << 8) | (src[pos + 2] << 16) | (src[pos + 3] << 24)) >>> 0;
        pos += 4;
      }
      for (let i = 0; i < len; i++) {
        out[op] = out[op - off];
        op++;
      }
    }
  }
  return out.subarray(0, op);
}

function snappyCompressBlock(src, targetLen = 0) {
  const hdr = pbdemsWriteVarint(src.length);
  const tokens = [];
  const table = new Map();
  let ip = 0;
  let litStart = 0;
  while (ip + 4 <= src.length) {
    const key = src.readUInt32LE(ip);
    const prev = table.get(key);
    table.set(key, ip);
    if (prev !== undefined && ip - prev > 0 && ip - prev < 65535 && src.readUInt32LE(prev) === key) {
      let matchLen = 4;
      while (ip + matchLen < src.length && matchLen < 64 && src[prev + matchLen] === src[ip + matchLen]) {
        matchLen++;
      }
      if (ip > litStart) tokens.push({ t: "lit", s: litStart, l: ip - litStart });
      tokens.push({ t: "copy", off: ip - prev, l: matchLen });
      ip += matchLen;
      litStart = ip;
    } else {
      ip++;
    }
  }
  if (litStart < src.length) tokens.push({ t: "lit", s: litStart, l: src.length - litStart });

  const emitRaw = (padBudget) => {
    const out = [...hdr];
    let added = 0;
    for (const tk of tokens) {
      if (tk.t === "copy") {
        let l = tk.l;
        const off = tk.off;
        while (l > 0) {
          const c = Math.min(l, 64);
          if (c >= 4 && c <= 11 && off < 2048) {
            out.push(1 | ((c - 4) << 2) | ((off >>> 8) << 5), off & 0xff);
          } else {
            out.push(2 | ((c - 1) << 2), off & 0xff, (off >>> 8) & 0xff);
          }
          l -= c;
        }
      } else {
        let s = tk.s;
        let l = tk.l;
        while (padBudget > 0 && l > 1 && added < padBudget) {
          const beforeHdr = l <= 60 ? 1 : (l <= 256 ? 2 : 3);
          const afterHdr = (l - 1) <= 60 ? 1 : ((l - 1) <= 256 ? 2 : 3);
          const gain = 1 + afterHdr - beforeHdr;
          if (added + gain <= padBudget) {
            out.push(0x00, src[s]);
            s++;
            l--;
            added += gain;
          } else {
            break;
          }
        }
        while (l > 0) {
          const chunk = Math.min(l, 65536);
          const n = chunk - 1;
          if (n < 60) out.push(n << 2);
          else if (n < 256) out.push(60 << 2, n);
          else out.push(61 << 2, n & 0xff, (n >>> 8) & 0xff);
          for (let i = 0; i < chunk; i++) out.push(src[s + i]);
          s += chunk;
          l -= chunk;
        }
      }
    }
    return Buffer.from(out);
  };

  const base = emitRaw(0);
  if (targetLen > 0 && base.length < targetLen) {
    return emitRaw(targetLen - base.length);
  }
  return base;
}

function pbdemsParseProtoFields(buf) {
  const fields = [];
  let pos = 0;
  while (pos < buf.length) {
    const start = pos;
    const t = pbdemsReadVarint(buf, pos);
    pos = t.pos;
    const field = t.val >>> 3;
    const wire = t.val & 7;
    if (wire === 0) {
      const v = pbdemsReadVarint(buf, pos);
      pos = v.pos;
      fields.push({ field, wire, val: v.val, raw: buf.subarray(start, pos) });
    } else if (wire === 2) {
      const l = pbdemsReadVarint(buf, pos);
      pos = l.pos;
      const data = buf.subarray(pos, pos + l.val);
      pos += l.val;
      fields.push({ field, wire, data, raw: buf.subarray(start, pos) });
    } else if (wire === 5) {
      const data = buf.subarray(pos, pos + 4);
      pos += 4;
      fields.push({ field, wire, data, raw: buf.subarray(start, pos) });
    } else if (wire === 1) {
      const data = buf.subarray(pos, pos + 8);
      pos += 8;
      fields.push({ field, wire, data, raw: buf.subarray(start, pos) });
    } else {
      throw new Error(`Unsupported protobuf wire type ${wire}`);
    }
  }
  return fields;
}

function pbdemsFilterSetConVar(msgBuf, dropNames) {
  const outer = pbdemsParseProtoFields(msgBuf);
  const outParts = [];
  const dropped = [];
  for (const f of outer) {
    if (f.field === 1 && f.wire === 2) {
      const kept = [];
      for (const cf of pbdemsParseProtoFields(f.data)) {
        if (cf.field === 1 && cf.wire === 2) {
          let name = "";
          let value = "";
          for (const kv of pbdemsParseProtoFields(cf.data)) {
            if (kv.field === 1 && kv.wire === 2) name = kv.data.toString("utf8");
            if (kv.field === 2 && kv.wire === 2) value = kv.data.toString("utf8");
          }
          if (dropNames.has(name)) {
            dropped.push({ name, value });
            continue;
          }
        }
        kept.push(cf.raw);
      }
      const inner = Buffer.concat(kept);
      outParts.push(Buffer.concat([Buffer.from([0x0a]), pbdemsWriteVarint(inner.length), inner]));
    } else {
      outParts.push(f.raw);
    }
  }
  return { buf: Buffer.concat(outParts), dropped };
}

function cleanCs2DemoReplicatedConVars(demPath) {
  const t0 = Date.now();
  const buf = fs.readFileSync(demPath);
  if (buf.length < 16 || buf.subarray(0, 8).toString("ascii") !== "PBDEMS2\0") {
    throw new Error(`Not a valid CS2 PBDEMS2 demo: ${demPath}`);
  }
  const fileInfoOff = buf.readUInt32LE(8);
  const extraOff = buf.readUInt32LE(12);
  const dropNames = new Set(["host_timescale", "sv_cheats"]);
  const chunks = [Buffer.from(buf.subarray(0, 16))];
  let pos = 16;
  let totalDelta = 0;
  let newFileInfoOff = fileInfoOff;
  let newExtraOff = extraOff;
  const dropped = [];
  let frame = 0;

  while (pos < buf.length) {
    const frameStart = pos;
    const r1 = pbdemsReadVarint(buf, pos); pos = r1.pos;
    const isComp = (r1.val & 64) !== 0;
    const cmd = r1.val & ~64;
    const r2 = pbdemsReadVarint(buf, pos); const tick = r2.val; pos = r2.pos;
    const r3 = pbdemsReadVarint(buf, pos); const size = r3.val; pos = r3.pos;
    if (pos + size > buf.length) {
      chunks.push(buf.subarray(frameStart));
      break;
    }
    const payloadRaw = buf.subarray(pos, pos + size);
    pos += size;
    frame++;

    if (frameStart === fileInfoOff) newFileInfoOff = frameStart + totalDelta;
    if (extraOff > 0 && frameStart === extraOff) newExtraOff = frameStart + totalDelta;

    if (cmd === 8) {
      const payload = isComp ? snappyUncompressBlock(payloadRaw) : payloadRaw;
      const fields = pbdemsParseProtoFields(payload);
      let modified = false;
      const newFields = [];
      for (const f of fields) {
        if (f.field === 3 && f.wire === 2) {
          const data = f.data;
          let bitPos = 0;
          const totalBits = data.length * 8;
          const readBits = n => {
            let v = 0;
            for (let i = 0; i < n; i++) {
              v |= ((data[bitPos >>> 3] >>> (bitPos & 7)) & 1) << i;
              bitPos++;
            }
            return v >>> 0;
          };
          const readUBitVar = () => {
            const ret = readBits(6);
            switch (ret & 0x30) {
              case 0x10: return (ret & 0x0f) | (readBits(4) << 4);
              case 0x20: return (ret & 0x0f) | (readBits(8) << 4);
              case 0x30: return (ret & 0x0f) | (readBits(28) << 4);
              default: return ret;
            }
          };
          const readVarInt32 = () => {
            let res = 0;
            let sh = 0;
            while (sh < 35) {
              const b = readBits(8);
              res |= (b & 0x7f) << sh;
              if ((b & 0x80) === 0) break;
              sh += 7;
            }
            return res >>> 0;
          };
          const readBytes = n => {
            const out = Buffer.allocUnsafe(n);
            for (let i = 0; i < n; i++) out[i] = readBits(8);
            return out;
          };
          const outBytes = [];
          let cur = 0;
          let bits = 0;
          const writeBits = (val, n) => {
            for (let i = 0; i < n; i++) {
              cur |= ((val >>> i) & 1) << bits;
              bits++;
              if (bits === 8) { outBytes.push(cur); cur = 0; bits = 0; }
            }
          };
          const writeUBitVar = val => {
            const v = val >>> 0;
            if (v < 16) writeBits(v, 6);
            else if (v < 256) { writeBits((v & 0x0f) | 0x10, 6); writeBits(v >>> 4, 4); }
            else if (v < 4096) { writeBits((v & 0x0f) | 0x20, 6); writeBits(v >>> 4, 8); }
            else { writeBits((v & 0x0f) | 0x30, 6); writeBits(v >>> 4, 28); }
          };
          const writeVarInt32 = val => {
            let v = val >>> 0;
            while (v >= 0x80) { writeBits((v & 0x7f) | 0x80, 8); v >>>= 7; }
            writeBits(v, 8);
          };
          while (totalBits - bitPos >= 8) {
            const msgType = readUBitVar();
            const msgSize = readVarInt32();
            if (totalBits - bitPos < msgSize * 8) break;
            let msgBytes = readBytes(msgSize);
            if (msgType === 6) {
              const res = pbdemsFilterSetConVar(msgBytes, dropNames);
              if (res.dropped.length > 0) {
                modified = true;
                dropped.push(...res.dropped.map(d => ({ frame, ...d })));
                msgBytes = res.buf;
              }
            }
            writeUBitVar(msgType);
            writeVarInt32(msgBytes.length);
            for (let i = 0; i < msgBytes.length; i++) writeBits(msgBytes[i], 8);
          }
          if (bits > 0) outBytes.push(cur);
          const newData = Buffer.from(outBytes);
          newFields.push(Buffer.concat([Buffer.from([0x1a]), pbdemsWriteVarint(newData.length), newData]));
        } else {
          newFields.push(f.raw);
        }
      }
      if (modified) {
        const newPayload = Buffer.concat(newFields);
        let outCmd = cmd;
        let outPayload = newPayload;
        if (isComp) {
          const comp = snappyCompressBlock(newPayload, size);
          const verify = snappyUncompressBlock(comp);
          if (!verify.equals(newPayload)) {
            throw new Error("Snappy round-trip verification failed while cleaning CS2 demo");
          }
          outCmd = cmd | 64;
          outPayload = comp;
        }
        const rebuilt = Buffer.concat([
          pbdemsWriteVarint(outCmd),
          pbdemsWriteVarint(tick),
          pbdemsWriteVarint(outPayload.length),
          outPayload
        ]);
        totalDelta += (rebuilt.length - (pos - frameStart));
        chunks.push(rebuilt);
        continue;
      }
    }
    chunks.push(buf.subarray(frameStart, pos));
  }

  if (dropped.length > 0) {
    const outBuf = Buffer.concat(chunks);
    outBuf.writeUInt32LE(newFileInfoOff >>> 0, 8);
    if (extraOff > 0) outBuf.writeUInt32LE(newExtraOff >>> 0, 12);
    const tmpOut = `${demPath}.clean.${process.pid}.tmp`;
    fs.writeFileSync(tmpOut, outBuf);
    fs.renameSync(tmpOut, demPath);
  }
  return {
    ok: true,
    cleaned: dropped.length > 0,
    path: demPath,
    dropped,
    deltaBytes: totalDelta,
    elapsedMs: Date.now() - t0
  };
}

async function main() {
  const args = parseCliArgs(process.argv);
  if (args.verifyOnly) {
    const summary = verifyDtrContainerStrict(args.verifyOnly);
    console.log(JSON.stringify({ ok: true, verified: args.verifyOnly, ...summary }));
    return;
  }
  if (args.cleanCs2Demo) {
    const res = cleanCs2DemoReplicatedConVars(args.cleanCs2Demo);
    console.log(JSON.stringify(res));
    return;
  }
  if (args.patchDtrMap) {
    if (!args.dtrMap) {
      throw new Error("Usage: --patch-dtr-map <path.dtr> --dtr-map <liveMapName> [--verify]");
    }
    const resources = readDtrContainerResources(args.patchDtrMap);
    const patchedResources = patchDtrResourcesMap(resources, args.dtrMap);
    const tmpOut = `${args.patchDtrMap}.tmp.${process.pid}`;
    writeDtrContainer(tmpOut, patchedResources);
    fs.renameSync(tmpOut, args.patchDtrMap);
    const verified = args.verify ? verifyDtrContainerStrict(args.patchDtrMap) : null;
    console.log(JSON.stringify({ ok: true, patchedMap: args.dtrMap, out: args.patchDtrMap, verified }));
    return;
  }
  if (args.rebakeDtr) {
    rebakeDtrFromQueriesAndCache(args);
    return;
  }
  if (!args.demo || !args.round || !args.out) {
    throw new Error("Usage: node export-csgo-to-dtr.js --demo <path.dem> --round <N> --out <out.dtr> [--verify]");
  }

  const headerBuf = Buffer.alloc(8);
  const fd = fs.openSync(args.demo, "r");
  try { fs.readSync(fd, headerBuf, 0, 8, 0); } finally { fs.closeSync(fd); }
  if (!headerBuf.toString("ascii").startsWith("HL2DEMO")) {
    throw new Error("Input demo is not a Source 1 CS:GO HL2DEMO file");
  }

  const demoBytes = fs.readFileSync(args.demo);
  const demoSha256 = sha256Hex(demoBytes);
  const sourceNetworkProtocol = demoBytes.length >= 16 ? demoBytes.readInt32LE(12) : 0;

  // Pass 1: fast round boundary location (skipped when caller passes pre-parsed round bounds)
  const hasPreparsedBounds = args.roundFreezeEndTick > 0 && args.roundEndTick >= args.roundFreezeEndTick;
  let srcTickRate = 128;
  let win;
  let rawMapName = "de_dust2";
  if (hasPreparsedBounds) {
    const { parseHeader } = require("demofile");
    const hdr = parseHeader(demoBytes);
    const hdrRate = hdr && hdr.playbackTicks > 0 && hdr.playbackTime > 0
      ? Math.round(hdr.playbackTicks / hdr.playbackTime)
      : 128;
    srcTickRate = args.srcTickRate > 0 ? args.srcTickRate : (hdrRate > 0 ? hdrRate : 128);
    rawMapName = args.sourceMap || (hdr && hdr.mapName) || "de_dust2";
    win = {
      roundNumber: args.round,
      startTick: args.roundFreezeEndTick,
      freezeEndTick: args.roundFreezeEndTick,
      endTick: args.roundEndTick,
      scoreCt: args.scoreCt,
      scoreT: args.scoreT
    };
  } else {
    const boundaryInfo = await parseDemoPass(demoBytes, null);
    srcTickRate = boundaryInfo.tickRate || 128;
    win = locateRoundWindow(boundaryInfo, args.round);
    rawMapName = boundaryInfo.header.mapName || "de_dust2";
  }
  const step = Math.max(1, Math.round(srcTickRate / 64));
  const tailTicks = Math.max(step, Math.round(args.tailSeconds * srcTickRate));
  const roundLiveStart = win.freezeEndTick;
  const fullRoundEnd = win.endTick + tailTicks;
  let windowStart = roundLiveStart;
  let windowEnd = fullRoundEnd;
  if (args.clipStartTick > 0) {
    windowStart = Math.max(roundLiveStart, Math.min(win.endTick - step * 32, args.clipStartTick));
  }
  if (args.clipEndTick > 0) {
    windowEnd = Math.max(windowStart + step * 32, Math.min(fullRoundEnd, args.clipEndTick));
  }
  const isClipped = windowStart > roundLiveStart || windowEnd < win.endTick;
  const mapName = args.targetMap || rawMapName;

  // Pass 2: collect dense per-tick state & events inside [windowStart, windowEnd], stopping right after windowEnd
  const econIndex = loadEconIndex(args.econIndex, args.cs2Root);
  const pass2 = await parseDemoPass(
    demoBytes,
    t => t >= windowStart && t <= windowEnd,
    isClipped ? (t => t >= roundLiveStart && t <= windowEnd) : null,
    windowEnd + 2
  );
  const preBombPlanted = isClipped
    ? (pass2.eventsByTick.bombs || []).some(b => b.kind === "bomb_planted" && b.tick < windowStart)
    : false;
  if (isClipped) {
    pass2.eventsByTick.bombs = (pass2.eventsByTick.bombs || []).filter(b => b.tick >= windowStart && b.tick <= windowEnd);
    const expiries = pass2.eventsByTick.smokeExpiries || [];
    const keptSmokes = [];
    for (const s of (pass2.eventsByTick.smokes || [])) {
      if (s.tick >= windowStart && s.tick <= windowEnd) {
        keptSmokes.push(s);
        continue;
      }
      if (s.tick >= roundLiveStart && s.tick < windowStart) {
        let expEv = null;
        if (s.entityId) {
          expEv = expiries.find(ex => ex.entityId === s.entityId && ex.tick > s.tick);
        }
        if (!expEv) {
          expEv = expiries.find(ex => ex.tick > s.tick && Math.hypot(ex.x - s.x, ex.y - s.y, ex.z - s.z) <= 96);
        }
        const expTick = expEv ? expEv.tick : (s.tick + Math.round(18.5 * srcTickRate));
        if (expTick > windowStart + srcTickRate) {
          keptSmokes.push({
            ...s,
            origDetTick: s.tick,
            expTick,
            tick: windowStart,
            preElapsedSec: Number(((windowStart - s.tick) / srcTickRate).toFixed(2))
          });
        }
      }
    }
    pass2.eventsByTick.smokes = keptSmokes;
  }
  let playersAtStart = pass2.tickSamples.get(windowStart);
  if (!playersAtStart || playersAtStart.size === 0 || ![...playersAtStart.values()].some(p => p && p.isAlive)) {
    const sortedTicks = [...pass2.tickSamples.keys()].filter(t => t >= windowStart && t <= windowEnd).sort((a, b) => a - b);
    const firstValidTick = sortedTicks.find(t => {
      const m = pass2.tickSamples.get(t);
      return m && m.size > 0 && [...m.values()].some(p => p && p.isAlive);
    });
    if (firstValidTick !== undefined) {
      windowStart = firstValidTick;
      playersAtStart = pass2.tickSamples.get(windowStart);
    }
  }
  if (!playersAtStart || playersAtStart.size === 0) {
    throw new Error(`No alive/valid players found at round ${args.round} freezeEndTick=${windowStart}`);
  }

  const deChokeSummary = deChokeTickSamples(pass2.tickSamples, windowStart, windowEnd, srcTickRate);

  const offset = [args.offsetX, args.offsetY, args.offsetZ];
  const projectiles = buildDirectorProjectiles(
    pass2.projectileTracks,
    pass2.eventsByTick,
    pass2.tickSamples,
    windowStart,
    step,
    offset
  );

  const liftOpts = { groundZLift: args.groundZLift, crouchZLift: args.crouchZLift };
  const tracks = [];
  for (const s64 of playersAtStart.keys()) {
    const track = buildPlayerTrack(
      s64,
      windowStart,
      windowEnd,
      step,
      pass2.tickSamples,
      pass2.eventsByTick,
      mapName,
      args.round,
      offset,
      projectiles,
      liftOpts
    );
    if (track) tracks.push(track);
  }
  if (tracks.length === 0) {
    throw new Error("No replay tracks could be synthesized for this round");
  }

  let groundBakeSummary = {
    enabled: !args.noGroundCache,
    cachePath: "",
    vpkSig: "",
    totalUniqueQueries: 0,
    cachedQueries: 0,
    uncachedQueries: 0,
    bakedImmediately: false,
    queriesPath: ""
  };

  if (!args.noGroundCache) {
    const vpkSig = computeMapVpkSig(args.cs2MapsDir, mapName);
    const cachePath = args.groundCache || defaultGroundCachePath(mapName);
    const groundCache = loadGroundCache(cachePath, mapName, vpkSig);
    const queryByKey = new Map();
    const trackMeta = [];
    for (const tr of tracks) {
      const gp = tr.groundPlan;
      for (const kf of gp.keyframes) {
        if (!queryByKey.has(kf.key)) {
          queryByKey.set(kf.key, {
            key: kf.key,
            x: kf.x,
            y: kf.y,
            refZ: kf.csgoZ,
            crouched: Boolean(kf.crouched)
          });
        }
      }
      trackMeta.push({
        resourcePath: tr.relPath,
        steam64: tr.steam64Str,
        snapCount: gp.snapCount,
        baseZ: gp.baseZ,
        baseVz: gp.baseVz,
        isGrounded: gp.isGrounded,
        isCrouched: gp.isCrouched,
        cumXyDist: gp.cumXyDist,
        groundedRuns: gp.groundedRuns,
        keyframes: gp.keyframes
      });
    }

    const allQueries = [...queryByKey.values()];
    let cachedCount = 0;
    let uncachedCount = 0;
    for (const q of allQueries) {
      if (groundCache.entries && Object.prototype.hasOwnProperty.call(groundCache.entries, q.key)) {
        cachedCount++;
      } else {
        uncachedCount++;
      }
    }

    let bakedImmediately = false;
    if (allQueries.length > 0 && uncachedCount === 0) {
      bakedImmediately = true;
      for (let ti = 0; ti < tracks.length; ti++) {
        const tr = tracks[ti];
        const tm = trackMeta[ti];
        const baked = computeBakedZAndVz(tm, groundCache.entries, args.groundZLift, args.crouchZLift);
        for (let si = 0; si < tr.snapshots.length; si++) {
          tr.snapshots[si].origin[2] = baked.newZ[si];
          tr.snapshots[si].velocity[2] = baked.newVz[si];
        }
      }
    }

    const queriesOutPath = args.groundQueriesOut || args.out.replace(/\.dtr$/i, "") + ".ground-queries.json";
    fs.mkdirSync(path.dirname(queriesOutPath), { recursive: true });
    const queriesPayload = {
      version: 1,
      map: mapName,
      sourceNetworkProtocol,
      round: args.round,
      vpkSig,
      groundZLift: args.groundZLift,
      crouchZLift: args.crouchZLift,
      totalUniqueQueries: allQueries.length,
      uncachedCount,
      queries: allQueries,
      trackMeta
    };
    const tmpQueries = `${queriesOutPath}.tmp.${process.pid}`;
    fs.writeFileSync(tmpQueries, JSON.stringify(queriesPayload), "utf8");
    fs.renameSync(tmpQueries, queriesOutPath);

    groundBakeSummary = {
      enabled: true,
      cachePath,
      vpkSig,
      totalUniqueQueries: allQueries.length,
      cachedQueries: cachedCount,
      uncachedQueries: uncachedCount,
      bakedImmediately,
      queriesPath: queriesOutPath
    };
  }

  let overrideMap = null;
  if (args.cosmeticOverride) {
    overrideMap = JSON.parse(fs.readFileSync(args.cosmeticOverride, "utf8").replace(/^\uFEFF/, ""));
  }

  const avatarBundle = await resolvePlayerAvatars(tracks, args.avatarsDir, !args.noAvatars, args.fetchSteamAvatars);
  const resources = [];
  const manifestFiles = [];
  const toTickIndex = tick => Math.max(0, Math.round((tick - windowStart) / step));
  const weaponCosmeticTimeline = [];
  for (const tr of tracks) {
    const s64 = tr.steam64Str;
    const ev = pass2.cosmeticEvidence.get(s64);
    for (const [runKey, rawRuns] of pass2.weaponInstanceRuns.entries()) {
      const sep = runKey.indexOf("|");
      if (sep <= 0 || runKey.slice(0, sep) !== s64) continue;
      const normDef = Number(runKey.slice(sep + 1));
      if (!Number.isInteger(normDef) || normDef <= 0) continue;
      const runs = rawRuns
        .filter(r => r.lastTick >= windowStart && r.firstTick <= windowEnd)
        .sort((a, b) => a.firstTick - b.firstTick);
      if (runs.length === 0) continue;

      const phases = [];
      for (const r of runs) {
        const rawDec = pass2.entityCosmeticBest.get(r.entKey)?.data || null;
        const san = sanitizeWeaponCosmetic(rawDec, normDef, econIndex);
        const sig = weaponCosmeticSignature(san);
        const prevPhase = phases.length > 0 ? phases[phases.length - 1] : null;
        if (prevPhase && prevPhase.sig === sig) {
          prevPhase.lastTick = Math.max(prevPhase.lastTick, r.lastTick);
        } else {
          phases.push({
            firstTick: r.firstTick,
            lastTick: r.lastTick,
            entKey: r.entKey,
            rawDec,
            cosmetic: san,
            sig
          });
        }
      }
      if (phases.length === 0) continue;

      if (ev) {
        if (phases[0].cosmetic.isStock) {
          ev.weaponsByDef.delete(normDef);
          ev.stockWeapons.add(normDef);
        } else if (phases[0].rawDec) {
          ev.stockWeapons.delete(normDef);
          ev.weaponsByDef.set(normDef, { score: 999999, data: phases[0].rawDec });
        }
      }

      if (phases.length >= 2 && WEAPON_DEF_TO_CS2_DESIGNER[normDef]) {
        const dName = WEAPON_DEF_TO_CS2_DESIGNER[normDef];
        for (let pi = 0; pi < phases.length; pi++) {
          const ph = phases[pi];
          const phaseTick = pi === 0 ? windowStart : Math.max(windowStart, ph.firstTick);
          let pk = (pass2.entityWeaponPickups || []).find(p =>
            p.steam64 === s64 && p.entKey === ph.entKey && Math.abs(p.tick - ph.firstTick) <= 16
          );
          if (!pk) {
            pk = (pass2.entityWeaponPickups || []).find(p =>
              p.steam64 === s64 && (p.def | 0) === normDef && Math.abs(p.tick - ph.firstTick) <= 16
            );
          }
          const pickupPos = pk && Array.isArray(pk.pos)
            ? [round3(pk.pos[0] + args.offsetX), round3(pk.pos[1] + args.offsetY), round3(pk.pos[2] + args.offsetZ)]
            : null;
          const c = ph.cosmetic;
          weaponCosmeticTimeline.push({
            tick: phaseTick,
            tickIndex: pi === 0 ? 0 : toTickIndex(phaseTick),
            steam64: s64,
            weaponDefIndex: normDef,
            designerName: dName,
            phaseIndex: pi,
            isStock: !!c.isStock,
            paintKit: c.paint_kit | 0,
            seed: c.seed | 0,
            wear: Number((c.wear || 0).toFixed(5)),
            quality: c.quality ?? null,
            stattrakCounter: c.stattrak_counter ?? null,
            originalOwnerSteamId: c.original_owner_steam_id ? c.original_owner_steam_id.toString() : null,
            itemAccountId: c.item_account_id ?? null,
            itemId: c.item_id ? c.item_id.toString() : null,
            customName: c.custom_name ?? null,
            stickers: (c.stickers || []).map(s => ({
              slot: s.slot | 0,
              stickerId: s.sticker_id | 0,
              wear: Number((s.wear || 0).toFixed(4)),
              offsetX: s.offset_x || 0,
              offsetY: s.offset_y || 0,
              scale: s.scale !== undefined ? s.scale : null,
              rotation: s.rotation !== undefined ? s.rotation : null
            })),
            pickupPos
          });
        }
      }
    }
  }
  weaponCosmeticTimeline.sort((a, b) =>
    a.tickIndex - b.tickIndex ||
    a.steam64.localeCompare(b.steam64) ||
    a.weaponDefIndex - b.weaponDefIndex ||
    a.phaseIndex - b.phaseIndex
  );

  const cosmeticsSummary = { knives: 0, gloves: 0, skinnedWeapons: 0, stickers: 0, customNames: 0 };
  for (const tr of tracks) {
    const recBytes = encodePlayerRec(tr);
    resources.push({ path: tr.relPath, bytes: recBytes });
    const baseCosmetics = buildPlayerCosmetics(pass2.cosmeticEvidence.get(tr.steam64Str), econIndex);
    const cosmetics = applyCosmeticOverrides(baseCosmetics, tr.steam64Str, overrideMap, econIndex);
    if (cosmetics) {
      if (cosmetics.knife) cosmeticsSummary.knives++;
      if (cosmetics.glove) cosmeticsSummary.gloves++;
      for (const w of cosmetics.weapons || []) {
        if (w.paint_kit > 0) cosmeticsSummary.skinnedWeapons++;
        cosmeticsSummary.stickers += (w.stickers || []).length;
        if (w.custom_name) cosmeticsSummary.customNames++;
      }
    }
    manifestFiles.push({
      path: tr.relPath,
      round: tr.round,
      side: tr.sideStr,
      steam_id: tr.steamId,
      player_name: tr.playerName,
      first_weapon_def_index: tr.firstWeaponDefIndex,
      preload_weapon_def_indices: tr.preloadWeaponDefIndices,
      loadout: tr.loadout,
      ...(cosmetics ? { cosmetics } : {}),
      view: { crosshair_code: null, viewmodel: null },
      scoreboard: { player_user_id: null, player_entity_id: null, player_color: null }
    });
  }
  for (const avRes of avatarBundle.resources) {
    resources.push(avRes);
  }

  const resampledStart = 0;
  const resampledEnd = Math.floor((windowEnd - windowStart) / step);
  const bombPlantedEv = (pass2.eventsByTick.bombs || []).find(b => b.kind === "bomb_planted") || null;
  const bombPlantedTickIdx = bombPlantedEv ? Math.max(0, Math.round((bombPlantedEv.tick - windowStart) / step)) : null;
  const bombPlantedSeconds = bombPlantedEv ? Number(((bombPlantedEv.tick - windowStart) / srcTickRate).toFixed(3)) : null;
  const manifest = {
    demo_sha256: demoSha256,
    format_version: PAK_VERSION,
    abi: MANIFEST_ABI,
    map: mapName,
    tick_rate: 64.0,
    files: manifestFiles,
    rounds: [
      {
        round: args.round,
        recording_start_tick: resampledStart,
        start_tick: resampledStart,
        end_tick: resampledEnd,
        original_end_tick: Math.floor((Math.min(win.endTick, windowEnd) - windowStart) / step),
        bomb_planted_tick: bombPlantedTickIdx,
        freeze_preroll_ticks: 0,
        bomb_planted_seconds_after_live: bombPlantedSeconds,
        duration_seconds: Number(((windowEnd - windowStart) / srcTickRate).toFixed(3)),
        pistol_round: false,
        t_economy: { class: "unknown" },
        ct_economy: { class: "unknown" },
        chat_messages: []
      }
    ],
    avatar_overrides: avatarBundle.manifestEntries
  };

  const library = {
    demo_sha256: demoSha256,
    format_version: PAK_VERSION,
    abi: MANIFEST_ABI,
    map: mapName,
    tick_rate: 64.0,
    files: manifestFiles.map(f => ({
      round: f.round,
      side: f.side,
      steam_id: f.steam_id,
      player_name: f.player_name,
      scoreboard: f.scoreboard
    })),
    rounds: [{ round: args.round }],
    avatar_overrides: avatarBundle.manifestEntries
  };

  resources.push(
    { path: "manifest.json", bytes: Buffer.from(stringifyJsonWithBigInt(manifest, 2), "utf8") },
    { path: "library.json", bytes: Buffer.from(stringifyJsonWithBigInt(library, 2), "utf8") }
  );

  writeDtrContainer(args.out, resources);

  const directorPath = args.director || args.out.replace(/\.dtr$/i, "") + ".director.json";
  const ktrackPath = directorPath.replace(/\.director\.json$/i, "") + ".ktrack";
  const ktrackInfo = writeKinematicTrackFile(ktrackPath, tracks);

  const weaponAmmoSpecs = {};
  for (const [defKey, baseSpec] of Object.entries(CSGO_WEAPON_AMMO_DEFAULTS)) {
    const obs = pass2.observedMaxAmmo.get(Number(defKey));
    weaponAmmoSpecs[defKey] = {
      maxClip: Math.max(baseSpec.maxClip, obs ? obs.maxClip : 0),
      maxReserve: Math.max(baseSpec.maxReserve, obs ? obs.maxReserve : 0)
    };
  }
  for (const [defNum, obs] of pass2.observedMaxAmmo.entries()) {
    const defKey = String(defNum);
    if (!weaponAmmoSpecs[defKey] && obs.maxClip > 0) {
      weaponAmmoSpecs[defKey] = { maxClip: obs.maxClip, maxReserve: obs.maxReserve };
    }
  }

  const dedupAmmo = new Map();
  for (const a of pass2.ammoChangesRaw) {
    const tickIndex = toTickIndex(a.tick);
    dedupAmmo.set(`${tickIndex}|${a.steam64}|${a.weaponDefIndex}`, {
      tick: a.tick,
      tickIndex,
      steam64: a.steam64,
      weaponDefIndex: a.weaponDefIndex,
      clip1: a.clip1,
      reserve: a.reserve
    });
  }
  const ammoChanges = [...dedupAmmo.values()].sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);

  const healthChanges = (pass2.eventsByTick.hurts || [])
    .filter(h => h.victimSteam64 && h.health > 0)
    .map(h => {
      const postSample =
        pass2.tickSamples.get(Math.min(windowEnd, h.tick + step))?.get(h.victimSteam64) ||
        pass2.tickSamples.get(h.tick)?.get(h.victimSteam64);
      const victimPostVel = (postSample && postSample.isAlive && Array.isArray(postSample.velocity))
        ? [round3(postSample.velocity[0]), round3(postSample.velocity[1]), round3(postSample.velocity[2])]
        : null;
      return {
        tick: h.tick,
        tickIndex: toTickIndex(h.tick),
        victimSteam64: h.victimSteam64,
        attackerSteam64: h.attackerSteam64,
        health: Math.max(1, Math.min(100, h.health | 0)),
        armor: Math.max(0, Math.min(100, h.armor | 0)),
        dmgHealth: Math.max(0, h.dmgHealth | 0),
        dmgArmor: Math.max(0, h.dmgArmor | 0),
        weapon: h.weapon || "",
        hitgroup: h.hitgroup | 0,
        victimPostVel
      };
    })
    .sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);

  const bombEvents = (pass2.eventsByTick.bombs || [])
    .map(b => {
      const origin = b.playerSteam64 ? pass2.tickSamples.get(b.tick)?.get(b.playerSteam64)?.origin : null;
      return {
        ...b,
        tickIndex: toTickIndex(b.tick),
        pos: origin
          ? [
              Number((origin[0] + args.offsetX).toFixed(2)),
              Number((origin[1] + args.offsetY).toFixed(2)),
              Number((origin[2] + args.offsetZ).toFixed(2))
            ]
          : null
      };
    })
    .sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);

  const rawSmokeConflicts = detectSmokeConflicts(
    pass2.eventsByTick,
    projectiles,
    pass2.tickSamples,
    windowStart,
    windowEnd,
    step,
    offset
  );

  const shiftBySmokeId = new Map();
  for (const p of projectiles) {
    if (p.kind !== "smoke") continue;
    const csgoExp = Number.isInteger(p.expireTickIndex) ? p.expireTickIndex : (p.detonateTickIndex + 1155);
    const cs2VisualClear = p.detonateTickIndex + CS2_VISUAL_CLEAR_SMOKE_TICKS;
    const csgoDurTicks = Math.max(64, csgoExp - p.detonateTickIndex);
    const maxCsgoShift = Math.max(0, Math.min(320, CS2_VISUAL_CLEAR_SMOKE_TICKS - csgoDurTicks));
    let shift = 0;
    let reason = "cs2native";
    if (args.smokeMode === "csgo18") {
      shift = maxCsgoShift;
      reason = "csgo18";
    } else if (args.smokeMode === "smart") {
      const sConflicts = rawSmokeConflicts.filter(c => c.smokeId === p.id);
      if (sConflicts.length === 0) {
        shift = 0;
        reason = "smart_native";
      } else {
        const earliestTick = Math.min(...sConflicts.map(c => c.conflictTickIndex));
        const targetVisualClear = Math.max(csgoExp, earliestTick - SMART_SMOKE_CLEAR_LEAD_TICKS);
        shift = Math.max(0, Math.min(maxCsgoShift, cs2VisualClear - targetVisualClear));
        reason = shift > 16 ? "smart_conflict" : "smart_native";
      }
    }
    p.durationShiftTicks = shift;
    p.durationReason = reason;
    shiftBySmokeId.set(p.id, shift);
  }

  const smokeConflicts = rawSmokeConflicts.map(sc => ({
    ...sc,
    mitigated: (shiftBySmokeId.get(sc.smokeId) || 0) > 16
  }));

  const zoomChanges = [];
  const playerWeaponDrops = [];
  const playerDropSpots = [];
  const firearmCountMap = defs => {
    const m = new Map();
    for (const rawDef of defs || []) {
      const d = rawDef | 0;
      if (d <= 0 || isKnifeDefIndex(d) || isGrenadeDefIndex(d) || d === 49 || d === 31) continue;
      if (!WEAPON_DEF_TO_CS2_DESIGNER[d]) continue;
      m.set(d, (m.get(d) || 0) + 1);
    }
    return m;
  };
  const usedFlightIndices = new Set();
  const trackSteamSet = new Set(tracks.map(tr => tr.steam64Str));
  const deathTickBySteam64 = new Map();
  for (const d of (pass2.eventsByTick.deaths || [])) {
    if (d.victimSteam64 && d.tick >= windowStart && !deathTickBySteam64.has(d.victimSteam64)) {
      deathTickBySteam64.set(d.victimSteam64, d.tick);
    }
  }

  for (const tr of tracks) {
    const s64 = tr.steam64Str;
    let prevZoom = -1;
    let prevScoped = false;
    let prevSample = null;
    let prevCounts = null;
    const playerDeathTick = deathTickBySteam64.get(s64);

    for (let t = windowStart; t <= windowEnd; t += step) {
      const sp = pass2.tickSamples.get(t)?.get(s64);
      if (!sp) continue;
      if (!sp.isAlive) break;

      const curCounts = firearmCountMap(sp.inventoryDefs);
      const nearDeath = playerDeathTick !== undefined && Math.abs(playerDeathTick - t) <= step * 4;
      if (prevCounts !== null && prevSample && prevSample.isAlive && !nearDeath) {
        const next1 = pass2.tickSamples.get(t + step)?.get(s64);
        const next2 = pass2.tickSamples.get(t + step * 2)?.get(s64);
        const stillAliveAfter = (!next1 || next1.isAlive) && (!next2 || next2.isAlive);
        if (stillAliveAfter) {
          for (const [def, prevCnt] of prevCounts.entries()) {
            const curCnt = curCounts.get(def) || 0;
            if (curCnt >= prevCnt) continue;
            const c1 = next1 && next1.isAlive ? (firearmCountMap(next1.inventoryDefs).get(def) || 0) : curCnt;
            const c2 = next2 && next2.isAlive ? (firearmCountMap(next2.inventoryDefs).get(def) || 0) : curCnt;
            if (c1 <= curCnt && c2 <= curCnt) {
              const wasHeld = (prevSample && prevSample.activeWeaponDef === def) || sp.activeWeaponDef === def;
              const isHolstered = !wasHeld;
              const emitTick = isHolstered ? Math.max(windowStart, t - step) : t;
              const eyeRef = [
                sp.origin[0] + args.offsetX,
                sp.origin[1] + args.offsetY,
                sp.origin[2] + args.offsetZ + (sp.ducked ? 46 : 64)
              ];
              let bestFIdx = -1;
              let bestFDist = 128.0;
              for (let fi = 0; fi < (pass2.worldWeaponFlights || []).length; fi++) {
                if (usedFlightIndices.has(fi)) continue;
                const fl = pass2.worldWeaponFlights[fi];
                if (fl.def !== def) continue;
                if (fl.firstTick < t - step * 3 || fl.firstTick > t + step * 4) continue;
                const fx = fl.firstPos[0] + args.offsetX;
                const fy = fl.firstPos[1] + args.offsetY;
                const fz = fl.firstPos[2] + args.offsetZ;
                const dist = Math.hypot(fx - eyeRef[0], fy - eyeRef[1], fz - eyeRef[2]);
                if (dist <= bestFDist) {
                  bestFDist = dist;
                  bestFIdx = fi;
                }
              }
              let initVel = null;
              if (bestFIdx >= 0) {
                usedFlightIndices.add(bestFIdx);
                const iv = pass2.worldWeaponFlights[bestFIdx].initVel;
                if (Array.isArray(iv) && iv.length === 3 && Math.hypot(iv[0], iv[1], iv[2]) <= 1500) {
                  initVel = [round3(iv[0]), round3(iv[1]), round3(iv[2])];
                }
              }
              const designerName = WEAPON_DEF_TO_CS2_DESIGNER[def] || "";
              playerWeaponDrops.push({
                tick: emitTick,
                tickIndex: toTickIndex(emitTick),
                steam64: s64,
                weaponDefIndex: def,
                designerName,
                eyePitch: round3(sp.pitch),
                eyeYaw: round3(sp.yaw),
                initVel,
                isSameWeaponSwap: false,
                swapEquipTickIndex: -1,
                isHolstered
              });
              playerDropSpots.push({ tick: emitTick, weaponName: designerName, origin: sp.origin });
            }
          }
        }
      }
      prevSample = sp;
      prevCounts = curCounts;

      if (!ZOOMABLE_WEAPON_DEFS.has(sp.activeWeaponDef)) {
        prevZoom = 0;
        prevScoped = false;
        continue;
      }
      if (sp.zoomLevel !== prevZoom || sp.isScoped !== prevScoped) {
        if (prevZoom !== -1 || sp.zoomLevel > 0 || sp.isScoped) {
          zoomChanges.push({
            tick: t,
            tickIndex: toTickIndex(t),
            steam64: s64,
            zoomLevel: sp.zoomLevel,
            isScoped: !!sp.isScoped
          });
        }
        prevZoom = sp.zoomLevel;
        prevScoped = !!sp.isScoped;
      }
    }
  }

  for (const ed of (pass2.entityWeaponDrops || [])) {
    if (!ed.steam64 || !trackSteamSet.has(ed.steam64)) continue;
    if (ed.tick < windowStart || ed.tick > windowEnd) continue;
    const def = ed.def | 0;
    if (def <= 0 || isKnifeDefIndex(def) || isGrenadeDefIndex(def) || def === 49 || def === 31) continue;
    const designerName = WEAPON_DEF_TO_CS2_DESIGNER[def] || ed.designer || "";
    if (!designerName) continue;
    const playerDeathTick = deathTickBySteam64.get(ed.steam64);
    if (playerDeathTick !== undefined && Math.abs(playerDeathTick - ed.tick) <= step * 6) continue;

    const sampT = windowStart + Math.max(0, Math.round((ed.tick - windowStart) / step)) * step;
    const sp = pass2.tickSamples.get(sampT)?.get(ed.steam64);
    if (!sp || !sp.isAlive) continue;
    const next1 = pass2.tickSamples.get(sampT + step)?.get(ed.steam64);
    const next2 = pass2.tickSamples.get(sampT + step * 2)?.get(ed.steam64);
    const stillAliveAfter = (!next1 || next1.isAlive) && (!next2 || next2.isAlive);
    if (!stillAliveAfter) continue;
    const prevSp = pass2.tickSamples.get(sampT - step)?.get(ed.steam64);
    const wasHeld = (prevSp && prevSp.isAlive && prevSp.activeWeaponDef === def) || sp.activeWeaponDef === def;
    const isHolstered = !wasHeld;
    const emitTick = isHolstered ? Math.max(windowStart, ed.tick - step) : ed.tick;

    const existing = playerWeaponDrops.find(pd =>
      pd.steam64 === ed.steam64 &&
      pd.weaponDefIndex === def &&
      Math.abs(pd.tick - ed.tick) <= step * 6
    );
    if (existing) {
      if (existing.initVel == null && Array.isArray(ed.initVel)) {
        existing.initVel = ed.initVel;
      }
      continue;
    }

    const matchedPk = (pass2.entityWeaponPickups || []).find(pk =>
      pk.steam64 === ed.steam64 &&
      (pk.def | 0) === def &&
      pk.tick >= ed.tick - step * 2 &&
      pk.tick <= ed.tick + 64
    ) || null;
    const pickedSame = Boolean(matchedPk);
    let stillInInvSoon = false;
    for (let ft = sampT; ft <= Math.min(windowEnd, sampT + step * 12); ft += step) {
      const fsp = pass2.tickSamples.get(ft)?.get(ed.steam64);
      if (fsp && fsp.isAlive && (firearmCountMap(fsp.inventoryDefs).get(def) || 0) > 0) {
        stillInInvSoon = true;
        break;
      }
    }
    const isSameWeaponSwap = pickedSame || stillInInvSoon;
    let swapEquipTickIndex = -1;
    let swapPickupPos = null;
    let swapPickupOriginalOwnerSteamId = null;
    let swapPickupItemId = null;
    if (isSameWeaponSwap) {
      let swapEquipTick = Math.min(windowEnd, sampT + step);
      if (!isHolstered && sp.activeWeaponDef !== def) {
        for (let ft = sampT + step; ft <= Math.min(windowEnd, sampT + 64); ft += step) {
          const fsp = pass2.tickSamples.get(ft)?.get(ed.steam64);
          if (fsp && fsp.isAlive && fsp.activeWeaponDef === def) {
            swapEquipTick = ft;
            break;
          }
        }
      }
      swapEquipTickIndex = toTickIndex(swapEquipTick);
      if (matchedPk) {
        const pkDec = pass2.entityCosmeticBest.get(matchedPk.entKey)?.data || null;
        if (Array.isArray(matchedPk.pos)) {
          swapPickupPos = [round3(matchedPk.pos[0] + args.offsetX), round3(matchedPk.pos[1] + args.offsetY), round3(matchedPk.pos[2] + args.offsetZ)];
        }
        swapPickupOriginalOwnerSteamId = pkDec && pkDec.originalOwnerSteamId ? pkDec.originalOwnerSteamId.toString() : null;
        swapPickupItemId = pkDec && pkDec.itemId ? pkDec.itemId.toString() : null;
      }
    }

    playerWeaponDrops.push({
      tick: emitTick,
      tickIndex: toTickIndex(emitTick),
      steam64: ed.steam64,
      weaponDefIndex: def,
      designerName,
      eyePitch: round3(sp.pitch),
      eyeYaw: round3(sp.yaw),
      initVel: ed.initVel || null,
      isSameWeaponSwap,
      swapEquipTickIndex,
      swapPickupPos,
      swapPickupOriginalOwnerSteamId,
      swapPickupItemId,
      isHolstered
    });
    playerDropSpots.push({ tick: ed.tick, weaponName: designerName, origin: sp.origin });
  }

  zoomChanges.sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);
  playerWeaponDrops.sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);

  const weaponPickupsRaw = [];
  for (const pk of (pass2.entityWeaponPickups || [])) {
    if (!pk.steam64 || !trackSteamSet.has(pk.steam64)) continue;
    if (pk.tick < windowStart || pk.tick > windowEnd) continue;
    const def = pk.def | 0;
    const designerName = WEAPON_DEF_TO_CS2_DESIGNER[def] || pk.designer || "";
    if (!designerName || def <= 0 || isKnifeDefIndex(def) || isGrenadeDefIndex(def) || def === 49 || def === 31) continue;
    const dec = pass2.entityCosmeticBest.get(pk.entKey)?.data || null;
    weaponPickupsRaw.push({
      tick: pk.tick,
      tickIndex: toTickIndex(pk.tick),
      steam64: pk.steam64,
      weaponDefIndex: def,
      designerName,
      pos: Array.isArray(pk.pos)
        ? [round3(pk.pos[0] + args.offsetX), round3(pk.pos[1] + args.offsetY), round3(pk.pos[2] + args.offsetZ)]
        : null,
      originalOwnerSteamId: dec && dec.originalOwnerSteamId ? dec.originalOwnerSteamId.toString() : null,
      itemId: dec && dec.itemId ? dec.itemId.toString() : null
    });
  }
  weaponPickupsRaw.sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);
  const weaponPickups = [];
  for (const wp of weaponPickupsRaw) {
    const dup = weaponPickups.some(prev =>
      prev.steam64 === wp.steam64 &&
      prev.weaponDefIndex === wp.weaponDefIndex &&
      prev.itemId === wp.itemId &&
      Math.abs(prev.tick - wp.tick) <= 6
    );
    if (!dup) weaponPickups.push(wp);
  }

  const findBakedFloorZNear = (rx, ry, rawZ) => {
    let bestScore = Infinity;
    let bestZ = null;
    for (const tr of tracks) {
      const snaps = tr.snapshots;
      if (!Array.isArray(snaps) || snaps.length === 0) continue;
      for (let si = 0; si < snaps.length; si += 2) {
        const s = snaps[si];
        if (!s || !Array.isArray(s.origin)) continue;
        const dz = Math.abs(s.origin[2] - rawZ);
        if (dz > 72) continue;
        const dxy = Math.hypot(s.origin[0] - rx, s.origin[1] - ry);
        if (dxy > 220) continue;
        const vzPenalty = Math.abs(s.velocity?.[2] || 0) > 25 ? 80 : 0;
        const score = dxy + vzPenalty + dz * 0.15;
        if (score < bestScore) {
          bestScore = score;
          bestZ = s.origin[2];
        }
      }
    }
    return bestZ;
  };

  const groundWeaponAligns = [];
  const minAlignDelayTicks = Math.round(srcTickRate * 0.16);
  for (const wr of (pass2.worldWeaponRests || [])) {
    if (!wr || !wr.designer || !Array.isArray(wr.restPos)) continue;
    if (wr.firstTick <= windowStart + step * 2 || wr.firstTick > windowEnd) continue;
    const def = wr.def | 0;
    if (def <= 0 || isKnifeDefIndex(def) || isGrenadeDefIndex(def) || def === 49 || def === 31) continue;
    const designerName = WEAPON_DEF_TO_CS2_DESIGNER[def] || wr.designer || "";
    if (!designerName) continue;

    const rx = wr.restPos[0] + args.offsetX;
    const ry = wr.restPos[1] + args.offsetY;
    const rawZ = wr.restPos[2] + args.offsetZ;
    const floorZ = groundBakeSummary.bakedImmediately ? findBakedFloorZNear(rx, ry, rawZ) : null;
    const targetZ = floorZ != null ? (floorZ + 4.0) : (rawZ + 10.0);

    let targetTick = Math.max(wr.firstTick + minAlignDelayTicks, wr.settleTick || wr.firstTick);
    if (wr.lastTick > wr.firstTick + 6) {
      targetTick = Math.min(targetTick, wr.lastTick - 2);
    } else {
      targetTick = Math.min(targetTick, wr.lastTick);
    }
    targetTick = Math.max(wr.firstTick + 4, Math.min(windowEnd, targetTick));
    const tickIndex = toTickIndex(targetTick);
    const expireTickIndex = Math.min(
      toTickIndex(windowEnd),
      Math.max(tickIndex + 10, toTickIndex(wr.lastTick))
    );
    const dec = pass2.entityCosmeticBest.get(wr.entKey)?.data || null;
    groundWeaponAligns.push({
      tick: targetTick,
      tickIndex,
      expireTickIndex,
      firstTickIndex: toTickIndex(wr.firstTick),
      weaponDefIndex: def,
      designerName,
      pos: [round3(rx), round3(ry), Number(targetZ.toFixed(2))],
      paintKit: dec ? (dec.paintKit | 0) : 0,
      originalOwnerSteamId: dec && dec.originalOwnerSteamId ? dec.originalOwnerSteamId.toString() : null
    });
  }
  groundWeaponAligns.sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick);

  const deathOrigins = (pass2.eventsByTick.deaths || []).map(d => {
    const vp = d.victimSteam64 ? pass2.tickSamples.get(d.tick)?.get(d.victimSteam64)?.origin : null;
    return { tick: d.tick, pos: vp };
  });
  const droppedWeapons = (pass2.droppedWeaponsRaw || [])
    .filter(dw => {
      if (dw.tick <= windowStart + step * 4) return false;
      if (playerDropSpots.some(pd =>
        pd.origin &&
        pd.weaponName === dw.weaponName &&
        Math.abs(dw.tick - pd.tick) <= step * 8 &&
        Math.hypot(dw.pos[0] - pd.origin[0], dw.pos[1] - pd.origin[1], dw.pos[2] - pd.origin[2]) <= 256
      )) {
        return false;
      }
      return !deathOrigins.some(d =>
        d.pos &&
        Math.abs(dw.tick - d.tick) <= step * 16 &&
        Math.hypot(dw.pos[0] - d.pos[0], dw.pos[1] - d.pos[1], dw.pos[2] - d.pos[2]) <= 96
      );
    })
    .slice(0, 24)
    .map(dw => ({
      tick: dw.tick,
      tickIndex: toTickIndex(dw.tick),
      weaponName: dw.weaponName,
      pos: [
        Number((dw.pos[0] + args.offsetX).toFixed(2)),
        Number((dw.pos[1] + args.offsetY).toFixed(2)),
        Number((dw.pos[2] + args.offsetZ).toFixed(2))
      ]
    }));

  const SNIPER_WEAPONS = new Set(["awp", "ssg08", "scar20", "g3sg1"]);
  const SNIPER_DEFS = new Set([9, 40, 38, 11]);
  const INDIRECT_KILL_WEAPONS = new Set([
    "inferno", "molotov", "incgrenade", "hegrenade", "flashbang",
    "smokegrenade", "decoy", "planted_c4", "c4", "world", "worldspawn", "trigger_hurt"
  ]);
  const getTickSampleNear = (tick, s64) => {
    if (!s64) return null;
    const direct = pass2.tickSamples.get(tick)?.get(s64);
    if (direct) return direct;
    for (let dt = 1; dt <= Math.max(2, step); dt++) {
      const prev = pass2.tickSamples.get(tick - dt)?.get(s64);
      if (prev) return prev;
      const next = pass2.tickSamples.get(tick + dt)?.get(s64);
      if (next) return next;
    }
    return null;
  };
  const resolvedBlinds = (pass2.eventsByTick.blinds || []).map(b => {
    let thrower = b.attackerSteam64 || null;
    if (!thrower) {
      const vSmp = getTickSampleNear(b.tick, b.victimSteam64);
      let bestF = null;
      let bestD = Infinity;
      for (const f of (pass2.eventsByTick.flashes || [])) {
        if (Math.abs(f.tick - b.tick) > 1 || !f.throwerSteam64) continue;
        const d = vSmp
          ? Math.hypot(f.x - vSmp.origin[0], f.y - vSmp.origin[1], f.z - (vSmp.origin[2] + 48))
          : 0;
        if (d < bestD) {
          bestD = d;
          bestF = f;
        }
      }
      if (bestF) thrower = bestF.throwerSteam64;
    }
    return { ...b, attackerSteam64: thrower };
  });
  const activeSmokes = (projectiles || [])
    .filter(p => p.kind === "smoke" && Array.isArray(p.detonatePos) && p.detonatePos.length >= 3 && p.detonateTickIndex !== null)
    .map(p => {
      const detTick = windowStart + p.detonateTickIndex * step;
      const expTick = Number.isInteger(p.expireTickIndex)
        ? windowStart + p.expireTickIndex * step
        : detTick + Math.round(18.0 * srcTickRate);
      return {
        startTick: detTick + Math.round(0.75 * srcTickRate),
        endTick: expTick - Math.round(0.75 * srcTickRate),
        center: [p.detonatePos[0], p.detonatePos[1], p.detonatePos[2] + 52]
      };
    });
  for (const s of (pass2.eventsByTick.smokes || [])) {
    if (s.preElapsedSec > 0) {
      const expTick = Number.isFinite(s.expTick) ? s.expTick : (s.origDetTick + Math.round(18.0 * srcTickRate));
      activeSmokes.push({
        startTick: windowStart,
        endTick: expTick - Math.round(0.75 * srcTickRate),
        center: [s.x + args.offsetX, s.y + args.offsetY, s.z + args.offsetZ + 52]
      });
    }
  }
  const getDamageDealtBefore = (attSid, vicSid, killTick) => {
    if (!attSid || !vicSid) return 0;
    let total = 0;
    for (const h of (pass2.eventsByTick.hurts || [])) {
      if (h.tick <= killTick && h.attackerSteam64 === attSid && h.victimSteam64 === vicSid) {
        total += Number(h.dmgHealth || 0);
      }
    }
    return total;
  };

  const enrichedKills = pass2.eventsByTick.deaths.map(d => {
    const wNorm = String(d.weapon || "").toLowerCase().replace(/^weapon_/, "");
    const isIndirect = !wNorm || INDIRECT_KILL_WEAPONS.has(wNorm) || /^prop_/.test(wNorm);
    const isSuicide = !d.killerSteam64 || d.killerSteam64 === d.victimSteam64;
    const killerSample = getTickSampleNear(d.tick, d.killerSteam64);
    const victimSample = getTickSampleNear(d.tick, d.victimSteam64);

    const attackerinair = (!isIndirect && !isSuicide)
      ? (d.hasAttackerinairField
        ? !!d.attackerinair
        : !!(killerSample && (killerSample.entityFlags & 1) === 0 && killerSample.moveType !== 9 && killerSample.moveType !== 8))
      : false;

    let noscope = !!d.noscope;
    if (!d.hasNoscopeField) {
      if (SNIPER_WEAPONS.has(wNorm) && !isSuicide && d.killerSteam64 && killerSample) {
        let wasScoped = false;
        const lookback = Math.max(2, step);
        for (let tk = d.tick - lookback; tk <= d.tick; tk++) {
          const s = pass2.tickSamples.get(tk)?.get(d.killerSteam64);
          if (!s) continue;
          if (tk < d.tick && s.activeWeaponDef > 0 && !SNIPER_DEFS.has(s.activeWeaponDef)) continue;
          if (s.isScoped || s.zoomLevel > 0) {
            wasScoped = true;
            break;
          }
        }
        noscope = !wasScoped;
      } else {
        noscope = false;
      }
    }

    let thrusmoke = !!d.thrusmoke;
    if (!d.hasThrusmokeField) {
      thrusmoke = false;
      if (!isIndirect && !isSuicide && killerSample && victimSample && activeSmokes.length > 0) {
        const kEye = [
          killerSample.origin[0] + args.offsetX,
          killerSample.origin[1] + args.offsetY,
          killerSample.origin[2] + args.offsetZ + ((killerSample.ducked || killerSample.duckAmount > 0.5) ? 46 : 64)
        ];
        const vChest = [
          victimSample.origin[0] + args.offsetX,
          victimSample.origin[1] + args.offsetY,
          victimSample.origin[2] + args.offsetZ + 48
        ];
        const vEye = [
          victimSample.origin[0] + args.offsetX,
          victimSample.origin[1] + args.offsetY,
          victimSample.origin[2] + args.offsetZ + ((victimSample.ducked || victimSample.duckAmount > 0.5) ? 46 : 64)
        ];
        for (const smk of activeSmokes) {
          if (d.tick < smk.startTick || d.tick > smk.endTick) continue;
          const minDist = Math.min(
            pointToSegmentDistance3D(smk.center, kEye, vChest),
            pointToSegmentDistance3D(smk.center, kEye, vEye)
          );
          if (minDist <= 136.0) {
            thrusmoke = true;
            break;
          }
        }
      }
    }

    let attackerblind = !!d.attackerblind;
    if (!d.hasAttackerblindField) {
      attackerblind = false;
      if (!isIndirect && !isSuicide && d.killerSteam64) {
        for (let bi = resolvedBlinds.length - 1; bi >= 0; bi--) {
          const b = resolvedBlinds[bi];
          if (b.tick > d.tick || b.victimSteam64 !== d.killerSteam64) continue;
          const remaining = b.duration - ((d.tick - b.tick) / srcTickRate);
          if (b.duration >= 1.5 && b.maxAlpha >= 200 && remaining >= 1.25) {
            attackerblind = true;
          }
          break;
        }
      }
    }

    let assistedflash = !!d.assistedflash;
    if (!d.hasAssistedflashField) {
      assistedflash = false;
      if (!isIndirect && !isSuicide && d.assisterSteam64 && d.victimSteam64 && d.assisterSteam64 !== d.killerSteam64) {
        for (let bi = resolvedBlinds.length - 1; bi >= 0; bi--) {
          const b = resolvedBlinds[bi];
          if (b.tick > d.tick || b.victimSteam64 !== d.victimSteam64) continue;
          if (b.attackerSteam64 === d.assisterSteam64 && b.maxAlpha >= 180) {
            const remaining = b.duration - ((d.tick - b.tick) / srcTickRate);
            if (remaining >= 0.4 && getDamageDealtBefore(d.assisterSteam64, d.victimSteam64, d.tick) < 41) {
              assistedflash = true;
            }
            break;
          }
        }
      }
    }

    const {
      hasNoscopeField: _hn,
      hasThrusmokeField: _ht,
      hasAttackerblindField: _hb,
      hasAttackerinairField: _ha,
      hasAssistedflashField: _hf,
      ...restDeath
    } = d;

    return {
      ...restDeath,
      noscope,
      thrusmoke,
      attackerblind,
      assistedflash,
      attackerinair,
      tickIndex: toTickIndex(d.tick)
    };
  });

  const fireActionSeen = new Set();
  const fireActions = [];
  const addFireAction = (tick, steam64, kind, weapon = "") => {
    if (!steam64 || !Number.isFinite(tick) || tick < windowStart || tick > windowEnd) return;
    const tickIndex = Math.max(0, Math.floor((tick - windowStart) / step));
    const dedupKey = `${tickIndex}|${steam64}|${kind}`;
    if (fireActionSeen.has(dedupKey)) return;
    fireActionSeen.add(dedupKey);
    fireActions.push({ tick, tickIndex, steam64, kind, weapon });
  };
  for (const [key, weaponName] of (pass2.eventsByTick.fires || new Map()).entries()) {
    if (isNonFireActionWeapon(weaponName)) continue;
    const sep = key.indexOf("|");
    if (sep <= 0) continue;
    addFireAction(Number(key.slice(0, sep)), key.slice(sep + 1), "fire", weaponName || "");
  }
  for (const sk of collectSyntheticKnifeAttacks(pass2.eventsByTick, windowStart, windowEnd).values()) {
    addFireAction(sk.tick, sk.steam64, sk.kind, sk.weapon || "");
  }
  for (const key of (pass2.eventsByTick.zooms || new Set())) {
    const sep = key.indexOf("|");
    if (sep <= 0) continue;
    addFireAction(Number(key.slice(0, sep)), key.slice(sep + 1), "zoom", "");
  }
  fireActions.sort((a, b) => a.tickIndex - b.tickIndex || a.tick - b.tick || a.kind.localeCompare(b.kind));

  const director = {
    sourceDemo: args.demo,
    sourceNetworkProtocol,
    sourceMap: rawMapName,
    map: mapName,
    kinematicTrack: path.basename(ktrackPath),
    round: args.round,
    srcTickRate,
    dstTickRate: 64,
    step,
    windowStartTick: windowStart,
    windowEndTick: windowEnd,
    isClipped,
    bombAlreadyPlanted: Boolean(preBombPlanted),
    aliveAtStartNames: tracks.map(t => t.playerName),
    scoreCt: win.scoreCt,
    scoreT: win.scoreT,
    teamNameCt: pass2.teamNameCt || "",
    teamNameT: pass2.teamNameT || "",
    smokeDurationMode: args.smokeMode,
    matchCsgoSmokeDuration: Boolean(args.matchCsgoSmokeDuration),
    offset: { x: args.offsetX, y: args.offsetY, z: args.offsetZ },
    players: tracks.map(t => {
      const startP = playersAtStart.get(t.steam64Str);
      return {
        steamId: t.steam64Str,
        name: t.playerName,
        side: t.sideStr,
        ticks: t.frames.length,
        subticks: t.subticks.length,
        startAccount: startP ? startP.account : 800,
        startHealth: startP ? Math.max(1, Math.min(100, startP.health)) : 100,
        startArmor: startP ? startP.armor : 0,
        hasHelmet: startP ? !!startP.hasHelmet : false,
        hasDefuser: startP ? !!startP.hasDefuser : false,
        groundedRuns: t.groundPlan && Array.isArray(t.groundPlan.groundedRuns) ? t.groundPlan.groundedRuns : []
      };
    }),
    kills: enrichedKills,
    healthChanges,
    bombEvents,
    smokes: pass2.eventsByTick.smokes.map(s => ({
      tick: s.tick,
      tickIndex: toTickIndex(s.tick),
      x: s.x + args.offsetX,
      y: s.y + args.offsetY,
      z: s.z + args.offsetZ,
      preElapsedSec: s.preElapsedSec || 0
    })),
    smokeConflicts,
    zoomChanges,
    playerWeaponDrops,
    weaponPickups,
    weaponCosmeticTimeline,
    droppedWeapons,
    groundWeaponAligns,
    grenades: {
      flashes: pass2.eventsByTick.flashes.map(g => ({ ...g, tickIndex: toTickIndex(g.tick) })),
      hes: pass2.eventsByTick.hes.map(g => ({ ...g, tickIndex: toTickIndex(g.tick) })),
      infernos: pass2.eventsByTick.infernos.map(g => ({ ...g, tickIndex: toTickIndex(g.tick) })),
      decoys: pass2.eventsByTick.decoys.map(g => ({ ...g, tickIndex: toTickIndex(g.tick) }))
    },
    projectiles,
    weaponAmmoSpecs,
    ammoChanges,
    fireActions
  };
  fs.writeFileSync(directorPath, JSON.stringify(director, null, 2), "utf8");

  let verified = null;
  if (args.verify) {
    verified = verifyDtrContainerStrict(args.out);
  }

  for (const sc of smokeConflicts) {
    console.error(`[SMOKE_CONFLICT] type=${sc.type} ${sc.killerName}->${sc.victimName} @idx=${sc.conflictTickIndex} smoke#${sc.smokeId} csgoExp=${sc.csgoExpireTickIndex} cs2Rem=${sc.remainingCs2Seconds}s dist=${sc.minLineDistance}u shift=${shiftBySmokeId.get(sc.smokeId) || 0} mitigated=${sc.mitigated}`);
  }

  console.log(JSON.stringify({
    ok: true,
    out: args.out,
    director: directorPath,
    kinematicTrack: ktrackInfo.ktrackPath,
    ktrackBytes: ktrackInfo.bytes,
    sourceNetworkProtocol,
    sourceMap: rawMapName,
    map: mapName,
    round: args.round,
    isClipped,
    srcTickRate,
    step,
    windowStart,
    windowEnd,
    skippedPass1: hasPreparsedBounds,
    earlyCancelledAtTick: pass2.earlyCancelledAtTick || 0,
    teamNameCt: director.teamNameCt,
    teamNameT: director.teamNameT,
    smokeDurationMode: director.smokeDurationMode,
    matchCsgoSmokeDuration: director.matchCsgoSmokeDuration,
    deChokeSummary,
    playersExported: tracks.length,
    killsInWindow: director.kills.length,
    healthChangesCount: director.healthChanges.length,
    bombEventsCount: director.bombEvents.length,
    smokesInWindow: director.smokes.length,
    smokeConflictsCount: smokeConflicts.length,
    zoomChangesCount: zoomChanges.length,
    playerWeaponDropsCount: playerWeaponDrops.length,
    weaponPickupsCount: weaponPickups.length,
    weaponCosmeticTimelineCount: weaponCosmeticTimeline.length,
    droppedWeaponsCount: droppedWeapons.length,
    groundWeaponAlignsCount: groundWeaponAligns.length,
    projectilesInWindow: director.projectiles.length,
    ammoChangesCount: director.ammoChanges.length,
    fireActionsCount: fireActions.length,
    avatarsEmbedded: avatarBundle.manifestEntries.length,
    cosmeticsSummary,
    groundBake: groundBakeSummary,
    verified
  }, null, 2));
}

main().catch(err => {
  console.error(err && err.stack ? err.stack : String(err));
  process.exit(1);
});

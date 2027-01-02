"use strict";

// Parses Source 1 / CS:GO demos into a small, stable JSON contract for the UI.
const fs = require("fs");
const path = require("path");
const { DemoFile } = require("demofile");

const input = process.argv[2];
const output = process.argv[3];
if (!input || !output) {
  console.error("Usage: node parse-demo.js <demo.dem> <result.json>");
  process.exit(2);
}

function playerSnapshot(player) {
  if (!player) return { id: "unknown", name: "未知", steam64Id: null, entityIndex: null, teamNumber: null };
  const steam64Id = String(player.steam64Id || "");
  return {
    id: steam64Id || String(player.userId || player.name || "unknown"),
    name: player.name || "未知",
    steam64Id: steam64Id || null,
    // Source 1 player entities use the same edict / entity index that HLAE
    // expects in `mirv_pov`. It is also present on player_death entities.
    entityIndex: Number.isInteger(player.index) ? player.index : null,
    teamNumber: Number.isInteger(player.teamNumber) ? player.teamNumber : null
  };
}

function userInfoSnapshot(info, clientSlot) {
  const steam64Id = info && info.xuid ? String(info.xuid) : "";
  return {
    id: steam64Id || `slot:${clientSlot}`,
    name: (info && info.name) || "未知",
    steam64Id: steam64Id && steam64Id !== "0" ? steam64Id : null,
    // demofile maps userinfo clientSlot to the player entity as clientSlot + 1.
    entityIndex: Number.isInteger(clientSlot) ? clientSlot + 1 : null,
    teamNumber: null
  };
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

async function main() {
  const headerBuf = Buffer.alloc(16);
  const fd = fs.openSync(input, "r");
  try {
    fs.readSync(fd, headerBuf, 0, 16, 0);
  } finally {
    fs.closeSync(fd);
  }
  const magic = headerBuf.toString("ascii", 0, 8);
  const hl2NetworkProtocol = headerBuf.readInt32LE(12);
  if (magic.startsWith("PBDEMS2")) {
    throw new Error("这是一个 CS2 (Source 2) Demo，本工具仅用于将 CS:GO (Source 1) Demo 转换为 CS2 Demo。");
  }
  if (!magic.startsWith("HL2DEMO")) {
    throw new Error(`不支持的 DEM 文件格式（未知文件头：${magic.replace(/\0/g, "")}）`);
  }

  const demo = new DemoFile();
  const players = new Map();
  const kills = [];
  const deathEvents = [];
  const roundStarts = [];
  const roundFreezeEnds = [];
  const roundEnds = [];
  const smokes = [];
  const activeSmokesByEntity = new Map();
  const infernos = [];
  const activeInfernosByEntity = new Map();
  const rawPlayerActions = [];
  const seenActionKeys = new Set();
  const latestResourceStats = new Map();
  const resourceStatsHistory = new Map();
  const scoreboardKillIncrements = [];
  const scoreboardDeathIncrements = [];
  const recentHurts = [];
  let resourceSamplePending = false;
  let inFreezeTime = false;
  const lastActiveWeaponByPlayer = new Map();
  const lastEquipTickByPlayer = new Map();
  const matchAnnouncements = [];

  function readGameRulesState() {
    try {
      const ct = demo.teams && demo.teams[3] ? Number(demo.teams[3].score || 0) : 0;
      const t = demo.teams && demo.teams[2] ? Number(demo.teams[2].score || 0) : 0;
      const roundsPlayed = demo.gameRules ? Number(demo.gameRules.roundsPlayed || 0) : 0;
      const phase = demo.gameRules ? String(demo.gameRules.phase || "") : "";
      return { ct, t, roundsPlayed, phase };
    } catch {
      return { ct: 0, t: 0, roundsPlayed: 0, phase: "" };
    }
  }

  demo.gameEvents.on("round_announce_match_start", () => {
    // Tournament GOTV demos can emit this once for the knife round and again
    // for the real match. Filter later to avoid mid-match tech-pause resets.
    matchAnnouncements.push({ tick: demo.currentTick, event: "round_announce_match_start", ...readGameRulesState() });
  });

  demo.gameEvents.on("begin_new_match", () => {
    // Fallback for demos that omit round_announce_match_start. Record rules
    // state so mid-match restarts do not truncate earlier rounds.
    matchAnnouncements.push({ tick: demo.currentTick, event: "begin_new_match", ...readGameRulesState() });
  });

  function track(p) {
    if (!p || !p.id || p.id === "unknown") return;
    const old = players.get(p.id) || { ...p, kills: 0, deaths: 0 };
    const merged = { ...old, ...p };
    if (!Number.isInteger(merged.entityIndex) && Number.isInteger(old.entityIndex)) merged.entityIndex = old.entityIndex;
    if (!Number.isInteger(merged.teamNumber) && Number.isInteger(old.teamNumber)) merged.teamNumber = old.teamNumber;
    if ((merged.teamNumber !== 2 && merged.teamNumber !== 3) && (old.teamNumber === 2 || old.teamNumber === 3)) {
      merged.teamNumber = old.teamNumber;
    }
    players.set(p.id, merged);
  }

  // Older GOTV demos can omit some player_death events even though the
  // networked scoreboard still carries the authoritative K/D. Sample it at
  // event boundaries, including before a player entity disconnects.
  function sampleScoreboard() {
    for (const player of demo.players || []) {
      const rawSteam64Id = String(player.steam64Id || "");
      if (player.isHltv || rawSteam64Id === "0") continue;
      const snapshot = playerSnapshot(player);
      if (snapshot.id === "unknown") continue;
      track(snapshot);
      let scoreboardKills;
      let scoreboardDeaths;
      try {
        scoreboardKills = Number(player.kills);
        scoreboardDeaths = Number(player.deaths);
      } catch {
        continue;
      }
      if (!Number.isFinite(scoreboardKills) || !Number.isFinite(scoreboardDeaths)) continue;
      const previous = latestResourceStats.get(snapshot.id);
      if (previous && scoreboardKills === previous.kills + 1) {
        scoreboardKillIncrements.push({ tick: demo.currentTick, player: snapshot });
      }
      if (previous && scoreboardDeaths === previous.deaths + 1) {
        scoreboardDeathIncrements.push({ tick: demo.currentTick, player: snapshot });
      }
      if (!previous || scoreboardKills !== previous.kills || scoreboardDeaths !== previous.deaths) {
        const history = resourceStatsHistory.get(snapshot.id) || [];
        history.push({ tick: demo.currentTick, kills: scoreboardKills, deaths: scoreboardDeaths });
        resourceStatsHistory.set(snapshot.id, history);
      }
      latestResourceStats.set(snapshot.id, {
        kills: scoreboardKills,
        deaths: scoreboardDeaths
      });
    }
  }

  function scheduleScoreboardSample() {
    resourceSamplePending = true;
  }

  function isWarmup() {
    try { return !!(demo.gameRules && demo.gameRules.isWarmup); }
    catch { return false; }
  }

  function sampleActiveWeaponSwitches() {
    if (isWarmup() || inFreezeTime) return;
    for (const player of demo.players || []) {
      if (!player || player.isHltv || !player.isAlive) continue;
      const rawSteam64Id = String(player.steam64Id || "");
      if (rawSteam64Id === "0") continue;
      const snap = playerSnapshot(player);
      if (snap.id === "unknown") continue;
      let handle;
      try {
        handle = player.getProp("DT_BaseCombatCharacter", "m_hActiveWeapon");
      } catch {
        continue;
      }
      if (!handle || !handle.isValid) continue;
      const weaponKey = `${handle.index}:${handle.serialNum}`;
      const prev = lastActiveWeaponByPlayer.get(snap.id);
      lastActiveWeaponByPlayer.set(snap.id, weaponKey);
      if (prev === undefined || prev === weaponKey) continue;
      const prevEquipTick = lastEquipTickByPlayer.get(snap.id);
      if (prevEquipTick !== undefined && (demo.currentTick - prevEquipTick) < 16) continue;
      lastEquipTickByPlayer.set(snap.id, demo.currentTick);
      const key = `${snap.id}|${demo.currentTick}|equip`;
      if (seenActionKeys.has(key)) continue;
      seenActionKeys.add(key);
      rawPlayerActions.push({ playerId: snap.id, tick: demo.currentTick, kind: "equip" });
    }
  }

  demo.on("tickend", () => {
    if ((demo.currentTick & 7) === 0) sampleActiveWeaponSwitches();
    if (!resourceSamplePending) return;
    resourceSamplePending = false;
    sampleScoreboard();
  });

  // Sampling once on ticks that contain any game event is fast enough for
  // large demos and also catches scoreboard-only corrections in damaged GOTV
  // round tails where player_death / round_end are absent.
  demo.gameEvents.on("event", scheduleScoreboardSample);

  demo.stringTables.on("update", event => {
    if (event.table.name !== "userinfo" || !event.userData) return;
    const info = event.userData;
    // SourceTV is an entity too, but can never be a POV player.
    if (info.isHltv || String(info.xuid || "") === "0") return;
    track(userInfoSnapshot(info, event.entryIndex));
  });

  demo.gameEvents.on("round_start", () => {
    if (!isWarmup()) {
      inFreezeTime = true;
      roundStarts.push({ tick: demo.currentTick, ...readGameRulesState() });
      activeSmokesByEntity.clear();
      activeInfernosByEntity.clear();
      lastActiveWeaponByPlayer.clear();
      lastEquipTickByPlayer.clear();
    }
    scheduleScoreboardSample();
  });

  demo.gameEvents.on("round_freeze_end", () => {
    if (!isWarmup()) {
      inFreezeTime = false;
      lastActiveWeaponByPlayer.clear();
      roundFreezeEnds.push({ tick: demo.currentTick });
    }
    scheduleScoreboardSample();
  });

  demo.gameEvents.on("player_disconnect", () => {
    sampleScoreboard();
  });

  demo.gameEvents.on("player_hurt", event => {
    if (isWarmup()) return;
    const attacker = playerSnapshot(event.attackerEntity);
    const victim = playerSnapshot(event.player);
    if (attacker.id === "unknown" || victim.id === "unknown" || attacker.id === victim.id) return;
    if (Number.isInteger(attacker.teamNumber) && Number.isInteger(victim.teamNumber) &&
        attacker.teamNumber === victim.teamNumber) return;
    recentHurts.push({
      tick: demo.currentTick,
      attacker,
      victim,
      weapon: event.weapon || "未知",
      headshot: Number(event.hitgroup || 0) === 1,
      victimHealth: Number(event.health)
    });
  });

  demo.gameEvents.on("player_death", event => {
    // GOTV demos include warmup player_death events. Those are not match
    // highlights, and seeking back into the early sign-on / warmup area can
    // make CS:GO Legacy exit while HLAE POV is active.
    if (isWarmup()) return;

    const killer = playerSnapshot(event.attackerEntity);
    const victim = playerSnapshot(event.player);
    const assister = playerSnapshot(event.assisterEntity);
    const tick = demo.currentTick;
    const timeSeconds = Number.isFinite(demo.tickInterval) ? tick * demo.tickInterval : null;
    track(killer);
    track(victim);

    // World damage, suicides and team kills do not create an opponent highlight.
    const differentKnownPlayers = killer.id !== "unknown" && killer.id !== victim.id;
    const knownTeamKill = Number.isInteger(killer.teamNumber) &&
      Number.isInteger(victim.teamNumber) && killer.teamNumber === victim.teamNumber;
    if (differentKnownPlayers && !knownTeamKill) {
      const k = players.get(killer.id);
      k.kills += 1;
      const aliveByTeam = new Map();
      for (const player of demo.players || []) {
        if (!player || !player.isAlive || !Number.isInteger(player.teamNumber)) continue;
        aliveByTeam.set(player.teamNumber, (aliveByTeam.get(player.teamNumber) || 0) + 1);
      }
      let alliesAlive = Number.isInteger(killer.teamNumber) ? (aliveByTeam.get(killer.teamNumber) || 0) : 0;
      let enemiesAlive = Number.isInteger(victim.teamNumber) ? (aliveByTeam.get(victim.teamNumber) || 0) : 0;
      // Describe the state immediately before this kill even when the entity's
      // alive flag changed just before the player_death event was emitted.
      if (alliesAlive < 1) alliesAlive = 1;
      // demofile normally marks the victim dead before dispatching
      // player_death, so the alive-team snapshot no longer contains the
      // player who was alive immediately before this kill. Add that victim
      // back exactly once; otherwise a 1v2 is incorrectly reported as 1v1.
      const victimWasCountedAlive = !!(event.player && event.player.isAlive);
      if (!victimWasCountedAlive) enemiesAlive += 1;
      if (enemiesAlive < 1) enemiesAlive = 1;
      const clutch = alliesAlive === 1 && enemiesAlive >= 1 ? `1v${enemiesAlive}` : null;
      kills.push({
        tick,
        timeSeconds,
        killer,
        victim,
        assister: assister.id === "unknown" ? null : assister,
        weapon: event.weapon || "未知",
        headshot: !!event.headshot,
        noscope: !!event.noscope,
        thrusmoke: !!event.thrusmoke,
        attackerinair: !!event.attackerinair,
        attackerblind: !!event.attackerblind,
        assistedflash: !!event.assistedflash,
        penetrated: Number(event.penetrated || 0),
        clutch
      });
    }
    if (victim.id !== "unknown") {
      players.get(victim.id).deaths += 1;
      deathEvents.push({ tick, playerId: victim.id });
    }
    scheduleScoreboardSample();
  });

  demo.gameEvents.on("round_end", event => {
    const winnerTeam = Number(event.winner || 0) || null;
    const reason = Number(event.reason || 0);
    if (!isWarmup() && (winnerTeam === 2 || winnerTeam === 3) && reason !== 10) {
      roundEnds.push({ tick: demo.currentTick, winnerTeam, reason, ...readGameRulesState() });
    }
    scheduleScoreboardSample();
  });

  function getFallbackTickRate() {
    return Number.isFinite(demo.tickRate) && demo.tickRate > 0 ? demo.tickRate : 64;
  }

  demo.gameEvents.on("smokegrenade_detonate", event => {
    if (isWarmup()) return;
    const entityId = Number(event.entityid) || 0;
    const entry = { entityId, startTick: demo.currentTick, endTick: null };
    smokes.push(entry);
    if (entityId > 0) activeSmokesByEntity.set(entityId, entry);
  });

  demo.gameEvents.on("smokegrenade_expired", event => {
    if (isWarmup()) return;
    const entityId = Number(event.entityid) || 0;
    const active = entityId > 0 ? activeSmokesByEntity.get(entityId) : null;
    if (active && active.endTick === null && demo.currentTick >= active.startTick) {
      active.endTick = demo.currentTick;
      activeSmokesByEntity.delete(entityId);
    } else {
      smokes.push({
        entityId,
        startTick: Math.max(0, Math.round(demo.currentTick - 18.5 * getFallbackTickRate())),
        endTick: demo.currentTick
      });
    }
  });

  demo.gameEvents.on("inferno_startburn", event => {
    if (isWarmup()) return;
    const entityId = Number(event.entityid) || 0;
    const entry = { entityId, startTick: demo.currentTick, endTick: null };
    infernos.push(entry);
    if (entityId > 0) activeInfernosByEntity.set(entityId, entry);
  });

  demo.gameEvents.on("inferno_expire", event => {
    if (isWarmup()) return;
    const entityId = Number(event.entityid) || 0;
    const active = entityId > 0 ? activeInfernosByEntity.get(entityId) : null;
    if (active && active.endTick === null && demo.currentTick >= active.startTick) {
      active.endTick = demo.currentTick;
      activeInfernosByEntity.delete(entityId);
    } else {
      infernos.push({
        entityId,
        startTick: Math.max(0, Math.round(demo.currentTick - 7.5 * getFallbackTickRate())),
        endTick: demo.currentTick
      });
    }
  });

  function recordPlayerAction(event, kind) {
    if (isWarmup()) return;
    const player = playerSnapshot(event.player);
    if (!player || player.id === "unknown") return;
    const key = `${player.id}|${demo.currentTick}|${kind}`;
    if (seenActionKeys.has(key)) return;
    seenActionKeys.add(key);
    rawPlayerActions.push({ playerId: player.id, tick: demo.currentTick, kind });
  }

  demo.gameEvents.on("weapon_reload", event => recordPlayerAction(event, "reload"));

  await new Promise((resolve, reject) => {
    demo.once("end", event => event && event.error ? reject(event.error) : resolve());
    demo.once("error", reject);
    demo.parse(fs.readFileSync(input));
  });
  sampleScoreboard();
  // Some tournament demos have a separate knife round after warmup has ended.
  // It is still before round_announce_match_start and must not become a match
  // highlight. Mid-match technical pauses + mp_backup_restore can also emit
  // begin_new_match at non-zero scores, so only accept announcements that
  // lead into Round 1 (roundsPlayed <= 1 and total score <= 1).
  // Older GOTV demos can omit match-start announcements and begin recording
  // mid-Round-1 without its round_start; preserve Round 1 from tick 0 instead
  // of truncating pistol kills up to Round 2's round_start.
  const { startTick: selectedMatchStartTick, nextClusterTick } = selectPrimaryMatchSpan(matchAnnouncements, roundEnds);
  let effectiveMatchStartTick = selectedMatchStartTick;
  if (effectiveMatchStartTick === null) {
    const firstRoundStart = roundStarts.length > 0 ? roundStarts[0] : null;
    const firstRoundEnd = roundEnds.length > 0 ? roundEnds[0] : null;
    const demoStartedMidRoundOne =
      (firstRoundEnd && (!firstRoundStart || firstRoundEnd.tick < firstRoundStart.tick) && firstRoundEnd.roundsPlayed <= 1) ||
      (firstRoundStart && firstRoundStart.roundsPlayed >= 1);
    if (demoStartedMidRoundOne) {
      effectiveMatchStartTick = 0;
    } else if (firstRoundStart) {
      effectiveMatchStartTick = firstRoundStart.tick;
    } else if (roundFreezeEnds.length > 0) {
      effectiveMatchStartTick = roundFreezeEnds[0].tick;
    }
  }
  const matchRoundEnds = effectiveMatchStartTick === null
    ? roundEnds
    : roundEnds.filter(round => round.tick >= effectiveMatchStartTick && round.tick < nextClusterTick);
  // Source 1 can emit one world-caused player_death for every connected player
  // while cleaning up after the final round. Those deaths are outside the
  // match scoreboard even though they are present in the DEM event stream.
  const effectiveMatchEndTick = matchRoundEnds.length > 0
    ? matchRoundEnds[matchRoundEnds.length - 1].tick
    : (nextClusterTick < Number.POSITIVE_INFINITY ? nextClusterTick - 1 : null);

  function isWithinMatch(tick) {
    return (effectiveMatchStartTick === null || tick >= effectiveMatchStartTick) &&
      (effectiveMatchEndTick === null || tick <= effectiveMatchEndTick);
  }

  function resourceStatsAtMatchEnd(playerId) {
    const history = resourceStatsHistory.get(playerId) || [];
    for (let index = history.length - 1; index >= 0; index -= 1) {
      const sample = history[index];
      if ((effectiveMatchStartTick === null || sample.tick >= effectiveMatchStartTick) &&
          (effectiveMatchEndTick === null || sample.tick <= effectiveMatchEndTick)) {
        return sample;
      }
    }
    return null;
  }

  // A match restore / technical restart can kill every connected entity on
  // one tick without awarding any kill. Keep real world deaths and suicides,
  // but exclude this distinctive mass-cleanup event from player statistics.
  const playerDeathsByTick = new Map();
  for (const death of deathEvents) {
    const playerIds = playerDeathsByTick.get(death.tick) || new Set();
    playerIds.add(death.playerId);
    playerDeathsByTick.set(death.tick, playerIds);
  }
  const opponentKillTicks = new Set(kills.map(kill => kill.tick));
  const restartCleanupDeathTicks = new Set(
    [...playerDeathsByTick.entries()]
      .filter(([tick, playerIds]) => playerIds.size >= 8 && !opponentKillTicks.has(tick))
      .map(([tick]) => tick)
  );
  const statDeathEvents = deathEvents.filter(death => !restartCleanupDeathTicks.has(death.tick));

  function findUnmatchedIncrements(increments, events, eventPlayerId) {
    const eligible = increments.filter(increment => isWithinMatch(increment.tick));
    const usedEvents = new Set();
    const unmatched = [];
    for (const increment of eligible) {
      let bestIndex = -1;
      let bestDistance = Number.POSITIVE_INFINITY;
      for (let i = 0; i < events.length; i += 1) {
        if (usedEvents.has(i) || eventPlayerId(events[i]) !== increment.player.id) continue;
        const distance = Math.abs(events[i].tick - increment.tick);
        if (distance <= 64 && distance < bestDistance) {
          bestIndex = i;
          bestDistance = distance;
        }
      }
      if (bestIndex >= 0) usedEvents.add(bestIndex);
      else unmatched.push(increment);
    }
    return unmatched;
  }

  const missingKillIncrements = findUnmatchedIncrements(
    scoreboardKillIncrements,
    kills,
    kill => kill.killer.id
  );
  const missingDeathIncrements = findUnmatchedIncrements(
    scoreboardDeathIncrements,
    statDeathEvents,
    death => death.playerId
  );
  const eventKillCounts = new Map();
  const eventDeathCounts = new Map();
  for (const kill of kills) {
    if (!isWithinMatch(kill.tick)) continue;
    eventKillCounts.set(kill.killer.id, (eventKillCounts.get(kill.killer.id) || 0) + 1);
  }
  for (const death of statDeathEvents) {
    if (!isWithinMatch(death.tick)) continue;
    eventDeathCounts.set(death.playerId, (eventDeathCounts.get(death.playerId) || 0) + 1);
  }
  const recoveryKillBudget = new Map();
  const recoveryDeathBudget = new Map();
  for (const playerId of players.keys()) {
    const resource = resourceStatsAtMatchEnd(playerId);
    if (!resource) continue;
    recoveryKillBudget.set(playerId, Math.max(0, resource.kills - (eventKillCounts.get(playerId) || 0)));
    recoveryDeathBudget.set(playerId, Math.max(0, resource.deaths - (eventDeathCounts.get(playerId) || 0)));
  }
  const usedMissingDeaths = new Set();
  for (const killIncrement of missingKillIncrements) {
    if ((recoveryKillBudget.get(killIncrement.player.id) || 0) < 1) continue;
    const deathCandidates = missingDeathIncrements
      .map((increment, index) => ({ increment, index }))
      .filter(candidate =>
        !usedMissingDeaths.has(candidate.index) &&
        (recoveryDeathBudget.get(candidate.increment.player.id) || 0) > 0 &&
        candidate.increment.tick === killIncrement.tick &&
        candidate.increment.player.id !== killIncrement.player.id &&
        (!Number.isInteger(candidate.increment.player.teamNumber) ||
          !Number.isInteger(killIncrement.player.teamNumber) ||
          candidate.increment.player.teamNumber !== killIncrement.player.teamNumber)
      );
    let selected = null;
    let supportingHurt = null;
    for (const candidate of deathCandidates) {
      const hurt = [...recentHurts].reverse().find(event =>
        event.tick <= killIncrement.tick &&
        killIncrement.tick - event.tick <= 128 &&
        event.attacker.id === killIncrement.player.id &&
        event.victim.id === candidate.increment.player.id
      );
      if (hurt) {
        selected = candidate;
        supportingHurt = hurt;
        break;
      }
    }
    if (!selected && deathCandidates.length === 1) selected = deathCandidates[0];
    if (!selected) continue;

    usedMissingDeaths.add(selected.index);
    recoveryKillBudget.set(
      killIncrement.player.id,
      (recoveryKillBudget.get(killIncrement.player.id) || 0) - 1
    );
    recoveryDeathBudget.set(
      selected.increment.player.id,
      (recoveryDeathBudget.get(selected.increment.player.id) || 0) - 1
    );
    const recoveredTick = supportingHurt ? supportingHurt.tick : killIncrement.tick;
    kills.push({
      tick: recoveredTick,
      timeSeconds: Number.isFinite(demo.tickInterval) ? recoveredTick * demo.tickInterval : null,
      killer: killIncrement.player,
      victim: selected.increment.player,
      assister: null,
      weapon: supportingHurt ? supportingHurt.weapon : "未知",
      headshot: !!(supportingHurt && supportingHurt.victimHealth <= 0 && supportingHurt.headshot),
      noscope: false,
      thrusmoke: false,
      penetrated: 0,
      clutch: null,
      recoveredFromScoreboard: true
    });
    statDeathEvents.push({ tick: recoveredTick, playerId: selected.increment.player.id });
  }
  kills.sort((a, b) => a.tick - b.tick);
  statDeathEvents.sort((a, b) => a.tick - b.tick);

  let matchKills = kills.filter(kill => isWithinMatch(kill.tick));
  let matchDeaths = statDeathEvents.filter(death => isWithinMatch(death.tick));
  // The match-start announcement is normally emitted at freeze end, after the
  // first official round_start. Include that immediately preceding start.
  let roundStartBoundary = effectiveMatchStartTick;
  if (effectiveMatchStartTick !== null) {
    const precedingStart = [...roundStarts].reverse().find(round => round.tick <= effectiveMatchStartTick);
    if (precedingStart) roundStartBoundary = precedingStart.tick;
  }
  const candidateRoundStarts = roundStarts.filter(round =>
    (roundStartBoundary === null || round.tick >= roundStartBoundary) &&
    round.tick < nextClusterTick &&
    (effectiveMatchEndTick === null || round.tick <= effectiveMatchEndTick)
  );
  // Drop abandoned or backup-restored rounds (including tech-pause server
  // restarts before mp_backup_restore resets roundsPlayed) and exclude any
  // rolled-back kills/deaths that happened inside those aborted intervals.
  let highestRp = -1;
  const abortedIntervals = [];
  let matchRoundStarts = [];
  for (let index = 0; index < candidateRoundStarts.length; index += 1) {
    const roundStart = candidateRoundStarts[index];
    const nextRoundStart = candidateRoundStarts[index + 1];
    const intervalEnd = nextRoundStart ? nextRoundStart.tick : Number.POSITIVE_INFINITY;
    const hasRoundEnd = matchRoundEnds.some(round => round.tick > roundStart.tick && round.tick < intervalEnd);
    const hasKill = matchKills.some(kill => kill.tick >= roundStart.tick && kill.tick < intervalEnd);
    const isAborted = !hasRoundEnd && (
      roundStart.roundsPlayed < highestRp ||
      (nextRoundStart && nextRoundStart.roundsPlayed <= roundStart.roundsPlayed) ||
      (nextRoundStart && !hasKill)
    );
    if (isAborted) {
      if (nextRoundStart) abortedIntervals.push({ start: roundStart.tick, end: nextRoundStart.tick });
      continue;
    }
    matchRoundStarts.push(roundStart);
    highestRp = Math.max(highestRp, roundStart.roundsPlayed);
  }
  const isAbortedTick = tick => abortedIntervals.some(iv => tick >= iv.start && tick < iv.end);
  if (abortedIntervals.length > 0) {
    matchKills = matchKills.filter(kill => !isAbortedTick(kill.tick));
    matchDeaths = matchDeaths.filter(death => !isAbortedTick(death.tick));
  }
  // If the authoritative match start is followed by official kills / a round
  // end before the first recorded round_start, synthesize that missing first
  // round. This keeps its kills and preserves every later round number.
  const firstRecordedRoundStartTick = matchRoundStarts.length > 0
    ? matchRoundStarts[0].tick
    : Number.POSITIVE_INFINITY;
  const firstOfficialTimelineTick = Math.min(
    matchKills.length > 0 ? matchKills[0].tick : Number.POSITIVE_INFINITY,
    matchRoundEnds.length > 0 ? matchRoundEnds[0].tick : Number.POSITIVE_INFINITY
  );
  if (effectiveMatchStartTick !== null && firstOfficialTimelineTick < firstRecordedRoundStartTick) {
    matchRoundStarts = [{ tick: effectiveMatchStartTick, recovered: true }, ...matchRoundStarts];
  }
  const roundsPlayed = matchRoundStarts.length || matchRoundEnds.length;
  const matchRoundFreezeEnds = roundFreezeEnds.filter(round =>
    (roundStartBoundary === null || round.tick >= roundStartBoundary) &&
    round.tick < nextClusterTick &&
    (effectiveMatchEndTick === null || round.tick <= effectiveMatchEndTick)
  );
  const rounds = Array.from({ length: roundsPlayed }, (_, index) => {
    const startTick = matchRoundStarts[index]
      ? matchRoundStarts[index].tick
      : (index === 0 ? Number(roundStartBoundary || 0) : Number((matchRoundEnds[index - 1] || {}).tick || 0));
    const nextStartTick = matchRoundStarts[index + 1]
      ? matchRoundStarts[index + 1].tick
      : Number.POSITIVE_INFINITY;
    const freezeEnd = matchRoundFreezeEnds.find(round => round.tick >= startTick && round.tick < nextStartTick);
    const earliestEndTick = freezeEnd ? freezeEnd.tick : startTick;
    const roundEnd = matchRoundEnds.find(round => round.tick >= earliestEndTick && round.tick < nextStartTick);
    return {
      roundNumber: index + 1,
      startTick,
      freezeEndTick: freezeEnd ? freezeEnd.tick : startTick,
      endTick: roundEnd ? roundEnd.tick : null,
      scoreCt: Number((matchRoundStarts[index] && matchRoundStarts[index].ct) || 0),
      scoreT: Number((matchRoundStarts[index] && matchRoundStarts[index].t) || 0)
    };
  });
  for (const player of players.values()) {
    player.kills = 0;
    player.deaths = 0;
  }
  function resolveRoundNumber(tick) {
    let roundIndex = -1;
    for (let i = 0; i < matchRoundStarts.length; i += 1) {
      if (matchRoundStarts[i].tick > tick) break;
      roundIndex = i;
    }
    if (roundIndex < 0) {
      roundIndex = matchRoundEnds.findIndex(round => tick <= round.tick);
      if (roundIndex < 0) roundIndex = matchRoundEnds.length;
    }
    return roundIndex + 1;
  }

  function getRoundUpperBoundTick(roundNumber) {
    return roundNumber >= 1 && roundNumber < matchRoundStarts.length
      ? matchRoundStarts[roundNumber].tick
      : Number.POSITIVE_INFINITY;
  }

  for (const kill of matchKills) {
    kill.roundNumber = resolveRoundNumber(kill.tick);
    const nextRoundStartTick = getRoundUpperBoundTick(kill.roundNumber);
    const roundEnd = matchRoundEnds.find(round =>
      round.tick >= kill.tick && round.tick < nextRoundStartTick
    );
    kill.roundWinnerTeam = roundEnd ? roundEnd.winnerTeam : null;
    kill.clutchWon = !!(kill.clutch && roundEnd && kill.killer.teamNumber === roundEnd.winnerTeam);
    const player = players.get(kill.killer.id);
    if (player) {
      player.kills += 1;
    }
  }

  const safeTickRate = getFallbackTickRate();
  function normalizeUtilityIntervals(events, defaultDurationSeconds) {
    return events
      .filter(entry => isWithinMatch(entry.startTick) && !isAbortedTick(entry.startTick))
      .map(entry => {
        const roundNumber = resolveRoundNumber(entry.startTick);
        const upperBound = getRoundUpperBoundTick(roundNumber);
        const fallbackEnd = Math.round(entry.startTick + defaultDurationSeconds * safeTickRate);
        const rawEnd = entry.endTick !== null && entry.endTick >= entry.startTick ? entry.endTick : fallbackEnd;
        const endTick = Math.min(upperBound, rawEnd);
        return { roundNumber, startTick: entry.startTick, endTick };
      })
      .sort((a, b) => a.startTick - b.startTick);
  }

  const matchSmokes = normalizeUtilityIntervals(smokes, 19.0);
  const matchInfernos = normalizeUtilityIntervals(infernos, 8.0);
  const playerActions = {};
  for (const action of rawPlayerActions) {
    if (!isWithinMatch(action.tick) || isAbortedTick(action.tick)) continue;
    const roundNumber = resolveRoundNumber(action.tick);
    if (!playerActions[action.playerId]) playerActions[action.playerId] = [];
    playerActions[action.playerId].push({
      roundNumber,
      tick: action.tick,
      kind: action.kind
    });
  }
  for (const list of Object.values(playerActions)) {
    list.sort((a, b) => a.tick - b.tick);
  }
  for (const death of matchDeaths) {
    const player = players.get(death.playerId);
    if (player) player.deaths += 1;
  }
  // Reconcile against the last scoreboard value inside the official match.
  // Taking the larger value preserves valid opponent kills when CS:GO lowers
  // the scoreboard score for a team kill, while filling omitted GOTV events.
  for (const player of players.values()) {
    const resource = resourceStatsAtMatchEnd(player.id);
    if (!resource) continue;
    player.kills = Math.max(player.kills, resource.kills);
    player.deaths = Math.max(player.deaths, resource.deaths);
  }
  // GOTV userinfo also contains casters and observer accounts with real Steam
  // IDs. They are valid entities, but not match participants and must never be
  // offered as HLAE POV targets. Keep active T/CT entities and anyone with
  // match statistics so a player who disconnected or moved to spectators at
  // the end of the match is still preserved.
  const statPlayers = [...players.values()]
    .filter(player => player.teamNumber === 2 || player.teamNumber === 3 || player.kills > 0 || player.deaths > 0)
    .sort((a, b) => b.kills - a.kills || a.name.localeCompare(b.name));
  const rawNetProto = hl2NetworkProtocol || (demo.header && Number(demo.header.networkProtocol)) || 0;
  const enrichedHeader = {
    ...(demo.header || {}),
    networkProtocol: rawNetProto
  };
  const result = {
    game: "csgo",
    demoName: path.basename(input, path.extname(input)),
    demoModifiedAt: fs.statSync(input).mtime.toISOString(),
    networkProtocol: rawNetProto,
    header: enrichedHeader,
    tickRate: demo.tickRate,
    players: statPlayers,
    kills: matchKills,
    rounds,
    roundsPlayed,
    smokes: matchSmokes,
    infernos: matchInfernos,
    playerActions
  };
  fs.writeFileSync(output, JSON.stringify(result, null, 2), "utf8");
  console.log(JSON.stringify({
    ok: true,
    game: "csgo",
    players: statPlayers.length,
    kills: matchKills.length,
    rounds: rounds.length,
    smokes: matchSmokes.length,
    infernos: matchInfernos.length,
    tickRate: demo.tickRate
  }));
}

main().catch(error => {
  console.error(error && error.stack ? error.stack : String(error));
  process.exit(1);
});

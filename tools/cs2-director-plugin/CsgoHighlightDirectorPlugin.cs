using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using CounterStrikeSharp.API;
using CounterStrikeSharp.API.Core;
using CounterStrikeSharp.API.Core.Attributes.Registration;
using CounterStrikeSharp.API.Modules.Commands;
using CounterStrikeSharp.API.Modules.Memory;
using CounterStrikeSharp.API.Modules.Memory.DynamicFunctions;
using CounterStrikeSharp.API.Modules.Utils;

namespace CsgoHighlightDirector;

public sealed class CsgoHighlightDirectorPlugin : BasePlugin
{
    public override string ModuleName => "CsgoHighlightDirector";
    public override string ModuleVersion => "0.1.0";
    public override string ModuleAuthor => "DemoRecorder";
    public override string ModuleDescription => "Deterministic kills, killfeed icons, health protection, score sync, and smoke snapping for CS:GO -> CS2 replays.";

    private const int Cs2VisualClearSmokeTicks = 1283;
    private const int NativeKillFallbackDelayTicks = 1;
    private const int NativeHurtFallbackDelayTicks = 2;
    private const int MaxFirearmCooldownClampTicks = 12;
    private const string ParticleBloodBasic = "particles/blood_impact/blood_impact_basic.vpcf";
    private const string ParticleBloodHeavy = "particles/blood_impact/blood_impact_heavy.vpcf";
    private const string ParticleBloodFriendly = "particles/blood_impact/blood_impact_friendly.vpcf";
    private const string ParticleBloodHighVisSpray = "particles/blood_impact/blood_impact_high_vis_spray.vpcf";
    private const string ParticleHelmetHeadshot = "particles/impact_fx/impact_helmet_headshot.vpcf";
    private const string ParticleWallbangHeavy = "particles/impact_fx/impact_wallbang_heavy.vpcf";

    private const string DefaultSigSetAbsOrigin = "48 89 5C 24 ? 57 48 83 EC 60 48 8B 01 48 8B FA 48 8B D9 FF 90 ? ? ? ? 84 C0";
    private const string DefaultSigSetAbsVelocity = "48 89 5C 24 ? 48 89 6C 24 ? 48 89 74 24 ? 57 48 81 EC 80 00 00 00 80 B9 ? ? ? ? 05 48 8B FA 48 8B D9";
    private const string DefaultSigSetAttributeByNameWin = "48 89 4C 24 08 53 41 55 41 56 48 81 EC A0 00 00 00 0F 29 74 24 70 48 8B DA 0F 28 F2 4C 8B E9 E8 ? ? ? ?";
    private const string DefaultSigSetAttributeByNameLinux = "55 48 89 E5 41 57 41 56 49 89 FE 41 55 41 54 53 48 89 F3 48 83 EC ? F3 0F 11 85";
    private const string DefaultSigEconItemViewCtorWin = "48 89 5C 24 ? 48 89 6C 24 ? 48 89 74 24 ? 57 41 54 41 55 41 56 41 57 48 83 EC ? 48 8B F9 48 8D 05";
    private const string DefaultSigEconItemViewCtorLinux = "55 48 8D 05 ? ? ? ? 66 0F EF C0 48 89 E5 41 57 45 31 FF";
    private const string DefaultSigEconItemViewDtorWin = "48 89 5C 24 08 48 89 6C 24 10 48 89 74 24 18 48 89 7C 24 20 41 56 48 83 EC 20 48 8D 05 ? ? ? ? 8B EA 48 89 01 48 8B D9 83 79 78 00";

    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private DirectorScript? _script;
    private KinematicTrackData? _ktrack;
    private bool _kinematicEnabled = true;
    private bool _nativeKinematicReady;
    private bool _kinematicPhaseLocked;
    private int _kinematicTickOffset;
    private long _kinematicTicksApplied;
    private uint _worldGroundHandle = 0xFFFFFFFFu;
    private IntPtr _vecScratch = IntPtr.Zero;
    private MemoryFunctionVoid<nint, nint>? _fnSetAbsOrigin;
    private MemoryFunctionVoid<nint, nint>? _fnSetAbsVelocity;
    private readonly Dictionary<ulong, int> _slotBySteamId = new();
    private bool _armed;
    private bool _active;
    private int _liveStartTick;
    private int _maxReplayTick;
    private int _roundEndedServerTick = -1;
    private int _nextKillIdx;
    private int _nextHurtIdx;
    private int _nextAmmoIdx;
    private int _nextZoomIdx;
    private int _nextDropIdx;
    private int _nextWeaponDropIdx;
    private int _weaponDropsFired;
    private int _nextFireActionIdx;
    private int _fireCooldownClamps;
    private int _falseAirborneGuards;
    private int _killsFired;
    private int _attributedKills;
    private int _nativeKills;
    private int _fallbackKills;
    private int _hurtsApplied;
    private int _nativeHurts;
    private int _fallbackHurts;
    private int _fxSpawned;
    private int _sfxEmitted;
    private int _smokesSnapped;
    private int _smokesDurationAligned;
    private int _droppedSpawns;
    private int _projectilesTracked;
    private int _projectileOriginSnaps;
    private int _allowLethalDamageSlot = -1;
    private bool _lastKillAttributed;
    private bool _postDoneGuard;
    private bool _nativeBombPlanted;
    private bool _nativeBombDefused;
    private readonly Dictionary<int, PendingKill> _pendingKills = new();
    private readonly HashSet<int> _silentClipSlaySlots = new();
    private bool _clipDeadBotsCleaned;
    private readonly HashSet<int> _consumedKillIndices = new();
    private readonly HashSet<int> _consumedHurtIndices = new();
    private readonly Dictionary<int, DirectorHurt> _pendingNativeHurts = new();
    private readonly HashSet<int> _consumedFireActionIndices = new();
    private readonly Dictionary<ulong, int> _lastFireServerTickBySteamId = new();
    private readonly Dictionary<ulong, int> _lastZoomServerTickBySteamId = new();
    private readonly Dictionary<int, uint> _lastGroundHandleBySlot = new();
    private readonly HashSet<int> _matchedSmokes = new();
    private readonly HashSet<uint> _handledSmokeEntities = new();
    private readonly HashSet<int> _matchedProjectiles = new();
    private readonly HashSet<uint> _handledProjectileEntities = new();
    private readonly List<ActiveProjectile> _activeProjectiles = new();
    private readonly List<(int EntityIndex, string Name, int DropTick, float StartZ)> _trackedWeaponDropArcs = new();
    private readonly List<PendingWeaponSwap> _pendingWeaponSwaps = new();
    private readonly Dictionary<int, int> _roundKillsBySlot = new();
    private readonly Dictionary<int, int> _roundHsBySlot = new();
    private readonly Dictionary<int, int> _expectedHealthBySlot = new();
    private readonly Dictionary<int, int> _expectedArmorBySlot = new();
    private readonly Dictionary<int, int> _expectedAccountBySlot = new();
    private readonly Dictionary<(ulong SteamId, int DefIdx), (int Clip1, int Reserve)> _latestAmmo = new();
    private readonly Dictionary<int, (CCSWeaponBaseVData VData, int OrigMaxClip, int OrigDefaultClip, int OrigMaxReserve)> _patchedVData = new();
    private MemoryFunctionWithReturn<nint, string, float, nint>? _fnSetAttributeByName;
    private MemoryFunctionWithReturn<nint, nint>? _fnEconItemViewCtor;
    private MemoryFunctionWithReturn<nint, int, nint>? _fnEconItemViewDtor;
    private bool _nativeCosmeticsReady;
    private bool _giveNamedItemHooked;
    private ulong _nextSyntheticItemId = 0x0002_0000_0000_0001UL;
    private readonly Dictionary<(int Slot, int DefIdx), IntPtr> _cosmeticItemViews = new();
    private readonly Dictionary<(ulong SteamId, int DefIdx), List<DirectorWeaponCosmeticEntry>> _weaponCosmeticTimelines = new();
    private readonly Dictionary<int, (int DefIdx, DirectorWeaponCosmeticEntry Entry)> _pendingGiveCosmeticPost = new();
    private readonly Dictionary<(ulong SteamId, int DefIdx), int> _appliedCosmeticPhase = new();
    private readonly Dictionary<(ulong SteamId, int DefIdx), int> _consumedPickupTick = new();
    private readonly List<(int EntityIndex, int DropTick)> _recentDroppedWeaponEntities = new();
    private int _nextWeaponPickupIdx;
    private int _cosmeticOverridesApplied;
    private int _weaponPickupsConsumed;
    private int _holsteredSwapsApplied;
    private int _dropWeaponVtableSlot = -1;
    private readonly Dictionary<int, int> _holsteredDropProtectActive = new();
    private readonly Dictionary<int, bool> _savedAutoDeployForGive = new();
    private readonly List<GroundWeaponAlignState> _groundWeaponAlignStates = new();
    private readonly HashSet<int> _alignedGroundEntityIndices = new();
    private int _holsteredDropsFired;
    private int _groundWeaponsAligned;
    private readonly Dictionary<int, (float Pitch, float Yaw, float Roll, int DeathTick, int ExpireTick)> _frozenDeathAnglesBySlot = new();
    private int _deathAngleSnapsPrevented;
    private GroundProbeSession? _probeSession;

    public override void Load(bool hotReload)
    {
        AddCommand("csd_load", "Load a .director.json highlight timeline", OnLoadCommand);
        AddCommand("csd_status", "Show director timeline status", OnStatusCommand);
        AddCommand("csd_clear", "Clear armed director timeline", OnClearCommand);
        AddCommand("csd_kinematic", "Enable or disable kinematic direct-drive playback (0/1)", OnKinematicCommand);
        AddCommand("csd_probe_ground", "Probe CS2 native ground-Z heights for CS:GO track points", OnProbeGroundCommand);

        RegisterListener<Listeners.OnTick>(OnTick);
        RegisterListener<Listeners.OnServerPostEntityThink>(OnServerPostEntityThink);
        RegisterListener<Listeners.OnEntitySpawned>(OnEntitySpawned);
        RegisterListener<Listeners.OnMapEnd>(OnMapEnd);
        RegisterListener<Listeners.OnEntityTakeDamagePre>(OnEntityTakeDamagePre);
        RegisterListener<Listeners.OnServerPrecacheResources>(OnServerPrecacheResources);

        InitNativeKinematicFunctions();
        InitNativeCosmeticFunctions();
        Server.PrintToConsole($"[CSD OK] CsgoHighlightDirector loaded. [CSD KINEMATIC] native_ready={_nativeKinematicReady} [CSD COSMETIC] native_ready={_nativeCosmeticsReady}");
    }

    public override void OnAllPluginsLoaded(bool hotReload)
    {
        if (_nativeCosmeticsReady && !_giveNamedItemHooked)
        {
            try
            {
                VirtualFunctions.GiveNamedItemFunc.Hook(OnGiveNamedItemPre, HookMode.Pre);
                VirtualFunctions.GiveNamedItemFunc.Hook(OnGiveNamedItemPost, HookMode.Post);
                _giveNamedItemHooked = true;
            }
            catch (Exception ex)
            {
                Server.PrintToConsole($"[CSD WARN] GiveNamedItem hook failed: {ex.Message}");
                _giveNamedItemHooked = false;
            }
        }
        Server.PrintToConsole($"[CSD COSMETIC] give_hooked={_giveNamedItemHooked}");
    }

    public override void Unload(bool hotReload)
    {
        if (_giveNamedItemHooked)
        {
            try
            {
                VirtualFunctions.GiveNamedItemFunc.Unhook(OnGiveNamedItemPre, HookMode.Pre);
                VirtualFunctions.GiveNamedItemFunc.Unhook(OnGiveNamedItemPost, HookMode.Post);
            }
            catch { }
            _giveNamedItemHooked = false;
        }
        RemoveListener<Listeners.OnServerPostEntityThink>(OnServerPostEntityThink);
        RemoveListener<Listeners.OnServerPrecacheResources>(OnServerPrecacheResources);
        RemoveListener<Listeners.OnEntityTakeDamagePre>(OnEntityTakeDamagePre);
        _probeSession = null;
        ResetState(restoreDamageCvars: true);
        DisposeCosmeticItemViews();
        _weaponCosmeticTimelines.Clear();
        if (_vecScratch != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(_vecScratch);
            _vecScratch = IntPtr.Zero;
        }
        _fnSetAbsOrigin = null;
        _fnSetAbsVelocity = null;
        _nativeKinematicReady = false;
        _fnSetAttributeByName = null;
        _fnEconItemViewCtor = null;
        _fnEconItemViewDtor = null;
        _nativeCosmeticsReady = false;
    }

    private void OnServerPrecacheResources(ResourceManifest manifest)
    {
        manifest.AddResource(ParticleBloodBasic);
        manifest.AddResource(ParticleBloodHeavy);
        manifest.AddResource(ParticleBloodFriendly);
        manifest.AddResource(ParticleBloodHighVisSpray);
        manifest.AddResource(ParticleHelmetHeadshot);
        manifest.AddResource(ParticleWallbangHeavy);
    }

    private void OnMapEnd()
    {
        _probeSession = null;
        ResetState(restoreDamageCvars: true);
        DisposeCosmeticItemViews();
        _weaponCosmeticTimelines.Clear();
    }

    private void OnLoadCommand(CCSPlayerController? caller, CommandInfo command)
    {
        if (command.ArgCount < 2)
        {
            command.ReplyToCommand("[CSD ERR] usage: csd_load <director.json>");
            return;
        }

        var rawPath = command.GetArg(1).Trim().Replace('/', Path.DirectorySeparatorChar);
        var fullPath = Path.IsPathRooted(rawPath)
            ? Path.GetFullPath(rawPath)
            : Path.GetFullPath(rawPath, Server.GameDirectory);

        if (!File.Exists(fullPath))
        {
            command.ReplyToCommand($"[CSD ERR] file not found: {fullPath}");
            return;
        }

        try
        {
            var json = File.ReadAllText(fullPath);
            var parsed = JsonSerializer.Deserialize<DirectorScript>(json, JsonOpts)
                ?? throw new InvalidDataException("director JSON deserialized to null");

            parsed.Kills = parsed.Kills.OrderBy(k => k.TickIndex).ToList();
            parsed.HealthChanges = parsed.HealthChanges.OrderBy(h => h.TickIndex).ToList();
            parsed.BombEvents = parsed.BombEvents.OrderBy(b => b.TickIndex).ToList();
            parsed.Smokes = parsed.Smokes.OrderBy(s => s.TickIndex).ToList();
            parsed.Projectiles = parsed.Projectiles.OrderBy(p => p.SpawnTickIndex).ToList();
            parsed.AmmoChanges = parsed.AmmoChanges.OrderBy(a => a.TickIndex).ToList();
            parsed.ZoomChanges = parsed.ZoomChanges.OrderBy(z => z.TickIndex).ToList();
            parsed.PlayerWeaponDrops = parsed.PlayerWeaponDrops.OrderBy(w => w.TickIndex).ToList();
            parsed.WeaponPickups = parsed.WeaponPickups.OrderBy(w => w.TickIndex).ToList();
            parsed.WeaponCosmeticTimeline = parsed.WeaponCosmeticTimeline
                .OrderBy(w => w.TickIndex)
                .ThenBy(w => w.PhaseIndex)
                .ToList();
            parsed.DroppedWeapons = parsed.DroppedWeapons.OrderBy(dw => dw.TickIndex).ToList();
            parsed.GroundWeaponAligns = parsed.GroundWeaponAligns.OrderBy(a => a.TickIndex).ToList();

            if (parsed.FireActions.Count == 0)
            {
                var fallbackSeen = new HashSet<(int TickIndex, string Steam64, string Kind)>();
                foreach (var k in parsed.Kills)
                {
                    if (!string.IsNullOrWhiteSpace(k.KillerSteam64) && (!IsNonFirearmDesignerName(k.Weapon) || IsKnifeDesignerName(k.Weapon)))
                    {
                        var key = (k.TickIndex, k.KillerSteam64, "fire");
                        if (fallbackSeen.Add(key))
                        {
                            parsed.FireActions.Add(new DirectorFireAction
                            {
                                Tick = k.Tick,
                                TickIndex = k.TickIndex,
                                Steam64 = k.KillerSteam64,
                                Kind = "fire",
                                Weapon = k.Weapon
                            });
                        }
                    }
                }
                var prevClip = new Dictionary<(string Steam64, int DefIdx), int>();
                foreach (var a in parsed.AmmoChanges)
                {
                    if (!string.IsNullOrWhiteSpace(a.Steam64) &&
                        prevClip.TryGetValue((a.Steam64, a.WeaponDefIndex), out var prev) &&
                        a.Clip1 < prev)
                    {
                        var key = (a.TickIndex, a.Steam64, "fire");
                        if (fallbackSeen.Add(key))
                        {
                            parsed.FireActions.Add(new DirectorFireAction
                            {
                                Tick = a.Tick,
                                TickIndex = a.TickIndex,
                                Steam64 = a.Steam64,
                                Kind = "fire"
                            });
                        }
                    }
                    if (!string.IsNullOrWhiteSpace(a.Steam64))
                        prevClip[(a.Steam64, a.WeaponDefIndex)] = a.Clip1;
                }
                foreach (var z in parsed.ZoomChanges)
                {
                    if (z.IsScoped && !string.IsNullOrWhiteSpace(z.Steam64))
                    {
                        var key = (z.TickIndex, z.Steam64, "zoom");
                        if (fallbackSeen.Add(key))
                        {
                            parsed.FireActions.Add(new DirectorFireAction
                            {
                                Tick = z.Tick,
                                TickIndex = z.TickIndex,
                                Steam64 = z.Steam64,
                                Kind = "zoom"
                            });
                        }
                    }
                }
            }
            parsed.FireActions = parsed.FireActions.OrderBy(f => f.TickIndex).ToList();

            ResetState(restoreDamageCvars: false);
            _script = parsed;
            RebuildGroundWeaponAlignStates();
            _weaponCosmeticTimelines.Clear();
            foreach (var entry in parsed.WeaponCosmeticTimeline)
            {
                if (!ulong.TryParse(entry.Steam64, out var sid) || entry.WeaponDefIndex <= 0)
                    continue;
                var key = (sid, entry.WeaponDefIndex);
                if (!_weaponCosmeticTimelines.TryGetValue(key, out var list))
                {
                    list = new List<DirectorWeaponCosmeticEntry>();
                    _weaponCosmeticTimelines[key] = list;
                }
                list.Add(entry);
            }
            foreach (var list in _weaponCosmeticTimelines.Values)
            {
                list.Sort((a, b) =>
                {
                    var cmp = a.TickIndex.CompareTo(b.TickIndex);
                    return cmp != 0 ? cmp : a.PhaseIndex.CompareTo(b.PhaseIndex);
                });
            }
            _ktrack = TryLoadCompanionKinematicTrack(fullPath, parsed);
            _armed = true;
            _postDoneGuard = false;
            ApplyProtectionCvars();
            var step = Math.Max(1, parsed.Step);
            _maxReplayTick = Math.Max(0, (parsed.WindowEndTick - parsed.WindowStartTick) / step);
            var ktPlayers = _ktrack?.Players.Count ?? 0;
            var ktTicks = _ktrack?.TickCount ?? 0;
            command.ReplyToCommand(
                $"[CSD OK] loaded round={parsed.Round} map={parsed.Map} kills={parsed.Kills.Count} hurts={parsed.HealthChanges.Count} bombs={parsed.BombEvents.Count} smokes={parsed.Smokes.Count} projs={parsed.Projectiles.Count} ammo={parsed.AmmoChanges.Count} fires={parsed.FireActions.Count} maxTick={_maxReplayTick} ktrack_players={ktPlayers} ktrack_ticks={ktTicks} cosmetic_timelines={_weaponCosmeticTimelines.Count} pickups={parsed.WeaponPickups.Count} ground_aligns={parsed.GroundWeaponAligns.Count}");
        }
        catch (Exception ex)
        {
            command.ReplyToCommand($"[CSD ERR] failed to load {fullPath}: {ex.Message}");
        }
    }

    private void OnStatusCommand(CCSPlayerController? caller, CommandInfo command)
    {
        var replayTick = _active ? Server.TickCount - _liveStartTick : -1;
        var totalKills = _script?.Kills.Count ?? 0;
        var totalSmokes = _script?.Smokes.Count ?? 0;
        var totalProjs = _script?.Projectiles.Count ?? 0;
        var ktPlayers = _ktrack?.Players.Count ?? 0;
        command.ReplyToCommand(
            $"[CSD OK] map={Server.MapName} armed={_armed} active={_active} replayTick={replayTick}/{_maxReplayTick} kills={_killsFired}/{totalKills} smokes={_smokesSnapped}/{totalSmokes} projs={_projectilesTracked}/{totalProjs} kinematic={_kinematicEnabled && _nativeKinematicReady && ktPlayers > 0} phase_locked={_kinematicPhaseLocked} offset={_kinematicTickOffset} kticks={_kinematicTicksApplied}");
    }

    private void OnKinematicCommand(CCSPlayerController? caller, CommandInfo command)
    {
        if (command.ArgCount >= 2)
        {
            var raw = command.GetArg(1).Trim().ToLowerInvariant();
            _kinematicEnabled = raw is "1" or "true" or "on" or "yes";
        }
        command.ReplyToCommand($"[CSD KINEMATIC] enabled={_kinematicEnabled} native_ready={_nativeKinematicReady} ktrack_players={_ktrack?.Players.Count ?? 0}");
    }

    private void OnClearCommand(CCSPlayerController? caller, CommandInfo command)
    {
        _ktrack = null;
        ResetState(restoreDamageCvars: true);
        command.ReplyToCommand("[CSD OK] director cleared.");
    }

    [GameEventHandler]
    public HookResult OnRoundStart(EventRoundStart @event, GameEventInfo info)
    {
        if (!_armed || _script == null)
            return HookResult.Continue;

        _active = false;
        ResetRoundTrackingState();

        ApplyProtectionCvars();
        SyncTeamScores(_script.ScoreCt, _script.ScoreT);
        SyncTeamNames(_script.TeamNameCt, _script.TeamNameT);
        Server.PrintToConsole($"[CSD ARMED] round={_script.Round} score_ct={_script.ScoreCt} score_t={_script.ScoreT}");
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnRoundFreezeEnd(EventRoundFreezeEnd @event, GameEventInfo info)
    {
        if (!_armed || _script == null)
            return HookResult.Continue;

        ApplyProtectionCvars();
        SyncTeamScores(_script.ScoreCt, _script.ScoreT);
        SyncTeamNames(_script.TeamNameCt, _script.TeamNameT);

        // DemoTracer invokes StartLoaded on the frame immediately following freeze end.
        Server.NextFrame(() =>
        {
            if (!_armed || _script == null) return;
            _liveStartTick = Server.TickCount;
            _active = true;
            ResetRoundTrackingState();
            while (_nextAmmoIdx < _script.AmmoChanges.Count && _script.AmmoChanges[_nextAmmoIdx].TickIndex <= 0)
            {
                var ch = _script.AmmoChanges[_nextAmmoIdx++];
                if (ulong.TryParse(ch.Steam64, out var sid))
                    _latestAmmo[(sid, ch.WeaponDefIndex)] = (ch.Clip1, ch.Reserve);
            }
            SyncInitialPlayersEconomyAndArmor();
            foreach (var p in Utilities.GetPlayers())
            {
                ClampGrenadeDeployCooldown(p);
                SyncPlayerWeaponAmmo(p);
            }
            Server.NextFrame(() =>
            {
                if (!_armed || !_active) return;
                SyncInitialPlayersEconomyAndArmor();
                foreach (var p in Utilities.GetPlayers())
                {
                    ClampGrenadeDeployCooldown(p);
                    SyncPlayerWeaponAmmo(p);
                }
            });
            Server.PrintToConsole($"[CSD START] tick={_liveStartTick} kills={_script.Kills.Count} hurts={_script.HealthChanges.Count} bombs={_script.BombEvents.Count} smokes={_script.Smokes.Count} projs={_script.Projectiles.Count} ammo={_script.AmmoChanges.Count}");
        });
        return HookResult.Continue;
    }

    [GameEventHandler(HookMode.Pre)]
    public HookResult OnRoundAnnounceMatchStart(EventRoundAnnounceMatchStart @event, GameEventInfo info)
    {
        if (_armed && _script != null && _script.Round > 1)
        {
            info.DontBroadcast = true;
            return HookResult.Handled;
        }
        return HookResult.Continue;
    }

    [GameEventHandler(HookMode.Pre)]
    public HookResult OnBeginNewMatch(EventBeginNewMatch @event, GameEventInfo info)
    {
        if (_armed && _script != null && _script.Round > 1)
        {
            info.DontBroadcast = true;
            return HookResult.Handled;
        }
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnRoundEnd(EventRoundEnd @event, GameEventInfo info)
    {
        if (_active && _script != null)
        {
            _roundEndedServerTick = Server.TickCount;
            var finalCt = _script.ScoreCt + (@event.Winner == 3 ? 1 : 0);
            var finalT = _script.ScoreT + (@event.Winner == 2 ? 1 : 0);
            SyncTeamScores(finalCt, finalT);
            Server.NextFrame(() => SyncTeamScores(finalCt, finalT));
        }
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnBombBeginplant(EventBombBeginplant @event, GameEventInfo info)
    {
        if (!_active || _script == null || @event.Userid is not { IsValid: true } planter)
            return HookResult.Continue;

        var replayTick = Server.TickCount - _liveStartTick;
        var steamStr = planter.SteamID.ToString();
        var plantedEv = _script.BombEvents.FirstOrDefault(b =>
            string.Equals(b.Kind, "bomb_planted", StringComparison.OrdinalIgnoreCase) &&
            b.TickIndex >= replayTick && b.TickIndex <= replayTick + 260 &&
            string.Equals(b.PlayerSteam64, steamStr, StringComparison.Ordinal))
            ?? _script.BombEvents.FirstOrDefault(b =>
            string.Equals(b.Kind, "bomb_planted", StringComparison.OrdinalIgnoreCase) &&
            b.TickIndex >= replayTick && b.TickIndex <= replayTick + 260);
        if (plantedEv == null)
            return HookResult.Continue;

        var slot = planter.Slot;
        var targetTickIdx = plantedEv.TickIndex;
        TryClampC4ArmedTime(slot, targetTickIdx);
        Server.NextFrame(() =>
        {
            if (_active && _script != null)
                TryClampC4ArmedTime(slot, targetTickIdx);
        });
        return HookResult.Continue;
    }

    private void TryClampC4ArmedTime(int slot, int targetTickIdx)
    {
        var planter = Utilities.GetPlayerFromSlot(slot);
        var pawn = planter?.PlayerPawn.Value;
        if (pawn == null || !pawn.IsValid)
            return;

        CC4? c4 = null;
        var activeWep = pawn.WeaponServices?.ActiveWeapon.Value;
        if (activeWep is { IsValid: true } && string.Equals(activeWep.DesignerName, "weapon_c4", StringComparison.Ordinal))
        {
            c4 = activeWep.As<CC4>();
        }
        if (c4 == null || !c4.IsValid)
        {
            foreach (var cand in Utilities.FindAllEntitiesByDesignerName<CC4>("weapon_c4"))
            {
                if (cand != null && cand.IsValid && cand.OwnerEntity.Value is { IsValid: true } owner &&
                    owner.EntityHandle.Raw == pawn.EntityHandle.Raw)
                {
                    c4 = cand;
                    break;
                }
            }
        }
        if (c4 != null && c4.IsValid && c4.StartedArming)
        {
            var curReplayTick = Server.TickCount - _liveStartTick;
            var targetRemSec = Math.Clamp((targetTickIdx - curReplayTick - 24) / 64.0f, 0.15f, 2.75f);
            var desired = Server.CurrentTime + targetRemSec;
            if (c4.ArmedTime > desired)
            {
                c4.ArmedTime = desired;
                Utilities.SetStateChanged(c4, "CC4", "m_fArmedTime");
                Server.PrintToConsole($"[CSD C4] clamped CC4.ArmedTime -> {desired:F2} (rem={targetRemSec:F3}s targetTick={targetTickIdx})");
            }
        }
    }

    [GameEventHandler]
    public HookResult OnBombBegindefuse(EventBombBegindefuse @event, GameEventInfo info)
    {
        if (!_active || _script == null || @event.Userid is not { IsValid: true } defuser)
            return HookResult.Continue;

        var replayTick = Server.TickCount - _liveStartTick;
        var defusedEv = _script.BombEvents.FirstOrDefault(b =>
            string.Equals(b.Kind, "bomb_defused", StringComparison.OrdinalIgnoreCase) &&
            b.TickIndex > replayTick);
        if (defusedEv == null)
            return HookResult.Continue;

        var defuserSteam = defuser.SteamID.ToString();
        var lastBegin = _script.BombEvents
            .Where(b => string.Equals(b.Kind, "bomb_begindefuse", StringComparison.OrdinalIgnoreCase) &&
                        b.TickIndex < defusedEv.TickIndex &&
                        string.Equals(b.PlayerSteam64, defuserSteam, StringComparison.Ordinal))
            .OrderByDescending(b => b.TickIndex)
            .FirstOrDefault()
            ?? _script.BombEvents
            .Where(b => string.Equals(b.Kind, "bomb_begindefuse", StringComparison.OrdinalIgnoreCase) &&
                        b.TickIndex < defusedEv.TickIndex)
            .OrderByDescending(b => b.TickIndex)
            .FirstOrDefault();
        if (lastBegin == null || Math.Abs(replayTick - lastBegin.TickIndex) > 32)
            return HookResult.Continue;

        var defusedTick = defusedEv.TickIndex;
        var hasKit = @event.Haskit || defusedEv.HasKit || lastBegin.HasKit;
        var maxCap = hasKit ? 4.80f : 9.80f;
        Server.NextFrame(() =>
        {
            if (!_active || _script == null) return;
            var curReplayTick = Server.TickCount - _liveStartTick;
            var targetRemSec = Math.Clamp((defusedTick - curReplayTick - 16) / 64.0f, 0.20f, maxCap);
            var desired = Server.CurrentTime + targetRemSec;
            foreach (var c4 in Utilities.FindAllEntitiesByDesignerName<CPlantedC4>("planted_c4"))
            {
                if (c4 != null && c4.IsValid && c4.BeingDefused && c4.DefuseCountDown > desired)
                {
                    c4.DefuseCountDown = desired;
                    Utilities.SetStateChanged(c4, "CPlantedC4", "m_flDefuseCountDown");
                    Server.PrintToConsole($"[CSD C4] clamped CPlantedC4.DefuseCountDown -> {desired:F2} (rem={targetRemSec:F3}s targetTick={defusedTick})");
                }
            }
        });
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnBombPlanted(EventBombPlanted @event, GameEventInfo info)
    {
        if (!_active || _script == null)
            return HookResult.Continue;

        _nativeBombPlanted = true;
        var replayTick = Server.TickCount - _liveStartTick;
        Server.PrintToConsole($"[CSD C4] native bomb_planted tick={replayTick} site={@event.Site}");

        var defuseEv = _script.BombEvents.FirstOrDefault(b =>
            string.Equals(b.Kind, "bomb_defused", StringComparison.OrdinalIgnoreCase));
        if (defuseEv != null)
        {
            var plantedTickIdx = Math.Max(0, replayTick);
            var targetDefuseSec = Math.Max(1.0f, (defuseEv.TickIndex - plantedTickIdx) / 64.0f);
            var minBlowTime = Server.CurrentTime + targetDefuseSec + 3.0f;
            foreach (var c4 in Utilities.FindAllEntitiesByDesignerName<CPlantedC4>("planted_c4"))
            {
                if (c4 != null && c4.IsValid && c4.C4Blow < minBlowTime)
                {
                    var oldBlow = c4.C4Blow;
                    c4.C4Blow = minBlowTime;
                    Utilities.SetStateChanged(c4, "CPlantedC4", "m_flC4Blow");
                    Server.PrintToConsole($"[CSD C4] extended C4Blow {oldBlow:F2}->{minBlowTime:F2} for defuse @tick={defuseEv.TickIndex}");
                }
            }
        }
        else
        {
            var explodeEv = _script.BombEvents.FirstOrDefault(b =>
                string.Equals(b.Kind, "bomb_exploded", StringComparison.OrdinalIgnoreCase));
            if (explodeEv != null)
            {
                var plantedTickIdx = Math.Max(0, replayTick);
                var targetExplodeSec = Math.Max(0.5f, (explodeEv.TickIndex - plantedTickIdx) / 64.0f);
                var targetBlowTime = Server.CurrentTime + targetExplodeSec;
                foreach (var c4 in Utilities.FindAllEntitiesByDesignerName<CPlantedC4>("planted_c4"))
                {
                    if (c4 != null && c4.IsValid)
                    {
                        var oldBlow = c4.C4Blow;
                        c4.C4Blow = targetBlowTime;
                        Utilities.SetStateChanged(c4, "CPlantedC4", "m_flC4Blow");
                        Server.PrintToConsole($"[CSD C4] aligned C4Blow {oldBlow:F2}->{targetBlowTime:F2} (+{targetExplodeSec:F2}s) for bomb_exploded @tick={explodeEv.TickIndex}");
                    }
                }
            }
        }
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnBombDefused(EventBombDefused @event, GameEventInfo info)
    {
        if (!_active || _script == null)
            return HookResult.Continue;

        _nativeBombDefused = true;
        var replayTick = Server.TickCount - _liveStartTick;
        Server.PrintToConsole($"[CSD C4] native bomb_defused tick={replayTick} site={@event.Site}");
        return HookResult.Continue;
    }

    private static CCSPlayerController? ResolveControllerFromEntity(CBaseEntity? ent)
    {
        if (ent == null || !ent.IsValid)
            return null;

        var dName = ent.DesignerName ?? string.Empty;
        if (string.Equals(dName, "player", StringComparison.Ordinal))
            return ent.As<CCSPlayerPawn>()?.OriginalController.Value;
        if (string.Equals(dName, "cs_player_controller", StringComparison.Ordinal))
            return ent.As<CCSPlayerController>();
        if (IsSupportedProjectileDesignerName(dName))
        {
            var proj = ent.As<CBaseCSGrenadeProjectile>();
            if (proj.Thrower.Value is { IsValid: true } thPawn && thPawn.OriginalController.Value is { IsValid: true } thCtrl)
                return thCtrl;
            if (proj.OriginalThrower.Value is { IsValid: true } oPawn && oPawn.OriginalController.Value is { IsValid: true } oCtrl)
                return oCtrl;
        }
        var owner = ent.OwnerEntity.Value;
        if (owner is { IsValid: true })
        {
            var od = owner.DesignerName ?? string.Empty;
            if (string.Equals(od, "player", StringComparison.Ordinal))
                return owner.As<CCSPlayerPawn>()?.OriginalController.Value;
            if (string.Equals(od, "cs_player_controller", StringComparison.Ordinal))
                return owner.As<CCSPlayerController>();
        }
        return null;
    }

    private static CCSPlayerController? ResolveDamageAttacker(CTakeDamageInfo info)
    {
        var ctrl = ResolveControllerFromEntity(info.Attacker.Value);
        if (ctrl is { IsValid: true })
            return ctrl;
        ctrl = ResolveControllerFromEntity(info.Inflictor.Value);
        return (ctrl is { IsValid: true }) ? ctrl : null;
    }

    private static bool IsDamageCompatible(string? scriptWeapon, DamageTypes_t dmgType, string? attackerWeaponName = null)
    {
        var w = NormalizeKillWeapon(scriptWeapon).ToLowerInvariant();
        if (w is "inferno" or "molotov" or "incgrenade")
            return (dmgType & DamageTypes_t.DMG_BURN) != 0;
        if (w == "hegrenade")
            return (dmgType & (DamageTypes_t.DMG_BLAST | DamageTypes_t.DMG_BLAST_SURFACE)) != 0;
        if (string.IsNullOrEmpty(w) || w == "world")
            return (dmgType & DamageTypes_t.DMG_FALL) != 0;
        if (w.Contains("knife") || w.Contains("bayonet"))
            return (dmgType & (DamageTypes_t.DMG_SLASH | DamageTypes_t.DMG_CLUB)) != 0 ||
                   dmgType == DamageTypes_t.DMG_GENERIC ||
                   IsKnifeDesignerName(attackerWeaponName);
        if (w == "taser")
            return (dmgType & (DamageTypes_t.DMG_SHOCK | DamageTypes_t.DMG_BULLET)) != 0;
        return (dmgType & DamageTypes_t.DMG_BULLET) != 0;
    }

    private int TryMatchNativeKill(ulong victimSid, ulong attackerSid, DamageTypes_t dmgType, int replayTick, string? attackerWeaponName = null)
    {
        if (_script == null || victimSid == 0UL || attackerSid == 0UL)
            return -1;

        var bestIdx = -1;
        var bestDist = int.MaxValue;
        for (var i = 0; i < _script.Kills.Count; i++)
        {
            if (_consumedKillIndices.Contains(i))
                continue;
            var k = _script.Kills[i];
            // Bullet can land from [TickIndex - 2 .. TickIndex + 1] before fallback fires at TickIndex + 2
            if (k.TickIndex < replayTick - 1 || k.TickIndex > replayTick + 2)
                continue;
            if (!ulong.TryParse(k.VictimSteam64, out var kVicSid) || kVicSid != victimSid)
                continue;
            if (!ulong.TryParse(k.KillerSteam64, out var kAttSid) || kAttSid != attackerSid)
                continue;
            if (!IsDamageCompatible(k.Weapon, dmgType, attackerWeaponName))
                continue;

            var dist = Math.Abs(k.TickIndex - replayTick);
            if (dist < bestDist)
            {
                bestDist = dist;
                bestIdx = i;
            }
        }

        if (bestIdx < 0)
            return -1;

        // Guard: if bullet landed earlier than k.TickIndex and an unconsumed non-lethal hurt precedes it, let hurt win
        var candKill = _script.Kills[bestIdx];
        if (candKill.TickIndex > replayTick)
        {
            var killDist = candKill.TickIndex - replayTick;
            for (var j = 0; j < _script.HealthChanges.Count; j++)
            {
                if (_consumedHurtIndices.Contains(j))
                    continue;
                var h = _script.HealthChanges[j];
                if (h.Health <= 0 || h.TickIndex >= candKill.TickIndex)
                    continue;
                var hDist = Math.Abs(h.TickIndex - replayTick);
                if (hDist > 1 || hDist > killDist)
                    continue;
                if (!ulong.TryParse(h.VictimSteam64, out var hVicSid) || hVicSid != victimSid)
                    continue;
                if (!ulong.TryParse(h.AttackerSteam64, out var hAttSid) || hAttSid != attackerSid)
                    continue;
                if (IsDamageCompatible(h.Weapon, dmgType, attackerWeaponName))
                    return -1;
            }
        }

        return bestIdx;
    }

    private int TryMatchNativeHurt(ulong victimSid, ulong attackerSid, DamageTypes_t dmgType, int replayTick, string? attackerWeaponName = null)
    {
        if (_script == null || victimSid == 0UL)
            return -1;

        var isSpecialDmg = (dmgType & (DamageTypes_t.DMG_FALL | DamageTypes_t.DMG_BLAST | DamageTypes_t.DMG_BLAST_SURFACE | DamageTypes_t.DMG_BURN)) != 0;
        var isKnife = IsKnifeDesignerName(attackerWeaponName);
        var minTick = (isSpecialDmg || isKnife) ? replayTick - 2 : replayTick - 1;
        var maxTick = replayTick + 2;

        var bestIdx = -1;
        var bestDist = int.MaxValue;
        for (var i = 0; i < _script.HealthChanges.Count; i++)
        {
            if (_consumedHurtIndices.Contains(i))
                continue;
            var h = _script.HealthChanges[i];
            if (h.Health <= 0)
                continue;
            if (h.TickIndex < minTick || h.TickIndex > maxTick)
                continue;
            var dist = Math.Abs(h.TickIndex - replayTick);
            if (!ulong.TryParse(h.VictimSteam64, out var hVicSid) || hVicSid != victimSid)
                continue;

            if (string.IsNullOrWhiteSpace(h.AttackerSteam64))
            {
                if (attackerSid != 0UL && attackerSid != victimSid)
                    continue;
            }
            else if (!ulong.TryParse(h.AttackerSteam64, out var hAttSid) || hAttSid != attackerSid)
            {
                continue;
            }

            if (!IsDamageCompatible(h.Weapon, dmgType, attackerWeaponName))
                continue;

            if (dist < bestDist)
            {
                bestDist = dist;
                bestIdx = i;
            }
        }

        return bestIdx;
    }

    private static bool IsPawnAlive(CCSPlayerController? ctrl)
        => ctrl is { IsValid: true } &&
           ctrl.PlayerPawn.Value is { IsValid: true, Health: > 0, LifeState: 0 };

    private HookResult OnEntityTakeDamagePre(CBaseEntity entity, CTakeDamageInfo info)
    {
        if (!_armed && !_active && !_postDoneGuard && _probeSession == null)
            return HookResult.Continue;

        if (entity == null || !entity.IsValid || !string.Equals(entity.DesignerName, "player", StringComparison.Ordinal))
            return HookResult.Continue;

        if (_probeSession != null)
        {
            info.Damage = 0.0f;
            return HookResult.Handled;
        }

        var pawn = entity.As<CCSPlayerPawn>();
        var victimCtrl = pawn?.OriginalController.Value;
        if (pawn == null || !pawn.IsValid || victimCtrl == null || !victimCtrl.IsValid)
            return HookResult.Continue;

        if (_active && _allowLethalDamageSlot == victimCtrl.Slot && _silentClipSlaySlots.Contains(victimCtrl.Slot))
        {
            return HookResult.Continue;
        }

        if (_active && _allowLethalDamageSlot == victimCtrl.Slot && _pendingKills.ContainsKey(victimCtrl.Slot))
        {
            _lastKillAttributed = true;
            return HookResult.Continue;
        }

        if (!_active || _script == null || pawn.Health <= 0 || pawn.LifeState != 0)
        {
            info.Damage = 0.0f;
            return HookResult.Handled;
        }

        var attackerCtrl = ResolveDamageAttacker(info);
        var attackerSid = attackerCtrl is { IsValid: true } ? attackerCtrl.SteamID : 0UL;
        var attackerWeaponName = attackerCtrl is { IsValid: true }
            ? attackerCtrl.PlayerPawn.Value?.WeaponServices?.ActiveWeapon.Value?.DesignerName
            : null;
        var victimSid = victimCtrl.SteamID;
        var replayTick = Server.TickCount - _liveStartTick;

        // 1. Check matching unconsumed lethal kill first
        var killIdx = TryMatchNativeKill(victimSid, attackerSid, info.BitsDamageType, replayTick, attackerWeaponName);
        if (killIdx >= 0 && attackerCtrl is { IsValid: true })
        {
            var kill = _script.Kills[killIdx];
            _consumedKillIndices.Add(killIdx);

            var (pending, killerPawn, _, killerSlotForAcc) = PreparePendingKill(kill, attackerCtrl, victimCtrl, isNativeHit: true);
            _pendingKills[victimCtrl.Slot] = pending;
            if (killerSlotForAcc.HasValue)
                ScheduleKillerAccountSync(killerSlotForAcc.Value);

            var actualHg = info.GetHitGroup();
            var rawDmg = info.Damage;
            var isHeadScale = actualHg == HitGroup_t.HITGROUP_HEAD;
            var minLethalRaw = isHeadScale
                ? MathF.Max(80.0f, pawn.Health * 0.9f + 15.0f)
                : MathF.Max(140.0f, pawn.Health * 2.8f + 20.0f);
            if (info.Damage < minLethalRaw)
                info.Damage = minLethalRaw;
            if (kill.Headshot)
            {
                pawn.KilledByHeadshot = true;
                pawn.RagdollDamageHeadshot = true;
                if (actualHg != HitGroup_t.HITGROUP_HEAD)
                {
                    info.HitGroupId = HitGroup_t.HITGROUP_HEAD;
                    SpawnNativeImpactFeedback(pawn, killerPawn, kill.Weapon, isHeadshot: true, isLethal: true, hitgroup: 1, spawnParticles: true, emitSound: false, penetrated: kill.Penetrated);
                }
            }
            else if (actualHg == HitGroup_t.HITGROUP_HEAD)
            {
                info.HitGroupId = HitGroup_t.HITGROUP_CHEST;
                pawn.KilledByHeadshot = false;
                pawn.RagdollDamageHeadshot = false;
            }

            _killsFired++;
            _attributedKills++;
            _nativeKills++;
            Server.PrintToConsole(
                $"[CSD KILL] tick={replayTick} method=native_hit dt={replayTick - kill.TickIndex} rawDmg={rawDmg:F1} hg={actualHg} {attackerCtrl.PlayerName} [{NormalizeKillWeapon(kill.Weapon)}] -> {victimCtrl.PlayerName} hs={kill.Headshot} pen={kill.Penetrated} ns={kill.Noscope} smk={kill.Thrusmoke} bld={kill.Attackerblind} air={kill.Attackerinair} af={kill.Assistedflash}");
            return HookResult.Continue;
        }

        // 2. Check matching unconsumed non-lethal hurt second
        var hurtIdx = TryMatchNativeHurt(victimSid, attackerSid, info.BitsDamageType, replayTick, attackerWeaponName);
        if (hurtIdx >= 0)
        {
            var hurt = _script.HealthChanges[hurtIdx];
            _consumedHurtIndices.Add(hurtIdx);

            var targetHp = Math.Clamp(hurt.Health, 1, 100);
            var targetArmor = Math.Clamp(hurt.Armor, 0, 100);
            _expectedHealthBySlot[victimCtrl.Slot] = targetHp;
            _expectedArmorBySlot[victimCtrl.Slot] = targetArmor;
            _pendingNativeHurts[victimCtrl.Slot] = hurt;

            var actualHg = info.GetHitGroup();
            var rawDmg = info.Damage;
            // ScaleDamage runs AFTER OnEntityTakeDamagePre (headshot = 4x); guarantee non-lethal HP margin
            if (pawn.Health <= 6)
                pawn.Health = 20;
            var safeHp = pawn.Health;
            var maxSafeInfoDmg = MathF.Max(1.0f, MathF.Floor((safeHp - 1) / 4.2f));
            var desired = hurt.DmgHealth > 0
                ? (actualHg == HitGroup_t.HITGROUP_HEAD ? hurt.DmgHealth / 4.0f : hurt.DmgHealth)
                : 1.0f;
            info.Damage = Math.Clamp(desired, 1.0f, maxSafeInfoDmg);

            var vSlot = victimCtrl.Slot;
            Server.NextFrame(() =>
            {
                if (!_active) return;
                _pendingNativeHurts.Remove(vSlot);
                if (_pendingKills.ContainsKey(vSlot)) return;
                var vCtrl = Utilities.GetPlayerFromSlot(vSlot);
                var vPawn = vCtrl?.PlayerPawn.Value;
                if (vCtrl == null || !vCtrl.IsValid || vPawn == null || !vPawn.IsValid || vPawn.LifeState != 0 || vPawn.Health <= 0)
                    return;
                var expHp = _expectedHealthBySlot.TryGetValue(vSlot, out var hpVal) ? hpVal : targetHp;
                if (vPawn.Health != expHp)
                {
                    vPawn.Health = expHp;
                    Utilities.SetStateChanged(vPawn, "CBaseEntity", "m_iHealth");
                }
                var expArm = _expectedArmorBySlot.TryGetValue(vSlot, out var armVal) ? armVal : targetArmor;
                if (vPawn.ArmorValue != expArm)
                {
                    vPawn.ArmorValue = expArm;
                    Utilities.SetStateChanged(vPawn, "CCSPlayerPawn", "m_ArmorValue");
                }
            });

            _hurtsApplied++;
            _nativeHurts++;
            Server.PrintToConsole(
                $"[CSD HURT] tick={replayTick} method=native_hit dt={replayTick - hurt.TickIndex} rawDmg={rawDmg:F1} safeDmg={info.Damage:F1} hg={actualHg} {attackerCtrl?.PlayerName ?? "world"} -> {victimCtrl.PlayerName} hp={targetHp} arm={targetArmor}");
            return HookResult.Continue;
        }

        if (IsKnifeDesignerName(attackerWeaponName))
        {
            Server.PrintToConsole($"[CSD KNIFE_BLOCK] tick={replayTick} att={attackerCtrl?.PlayerName} vic={victimCtrl.PlayerName} dmg={info.Damage:F1} bits={info.BitsDamageType} wep={attackerWeaponName}");
        }
        info.Damage = 0.0f;
        return HookResult.Handled;
    }

    [GameEventHandler(HookMode.Pre)]
    public HookResult OnPlayerHurt(EventPlayerHurt @event, GameEventInfo info)
    {
        if (!_active || @event.Userid is not { IsValid: true } victim)
            return HookResult.Continue;

        var pawnRef = victim.PlayerPawn;
        var pawn = (pawnRef is { IsValid: true, Value.IsValid: true }) ? pawnRef.Value : null;

        if (_pendingNativeHurts.Remove(victim.Slot, out var nh))
        {
            var targetHp = Math.Clamp(nh.Health, 1, 100);
            var targetArmor = Math.Clamp(nh.Armor, 0, 100);
            if (pawn != null && pawn.IsValid && pawn.LifeState == 0)
            {
                if (pawn.Health != targetHp)
                {
                    pawn.Health = targetHp;
                    Utilities.SetStateChanged(pawn, "CBaseEntity", "m_iHealth");
                }
                if (pawn.ArmorValue != targetArmor)
                {
                    pawn.ArmorValue = targetArmor;
                    Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_ArmorValue");
                }
            }

            if (@event.Attacker is { IsValid: true } atk &&
                atk.ActionTrackingServices is { } ats &&
                nh.DmgHealth > @event.DmgHealth)
            {
                ats.TotalRoundDamageDealt += (nh.DmgHealth - @event.DmgHealth);
                Utilities.SetStateChanged(atk, "CCSPlayerController", "m_pActionTrackingServices");
            }

            @event.Health = targetHp;
            @event.Armor = targetArmor;
            @event.DmgHealth = Math.Max(0, nh.DmgHealth);
            @event.DmgArmor = Math.Max(0, nh.DmgArmor);
            @event.Hitgroup = nh.Hitgroup;
            return HookResult.Changed;
        }

        if (_allowLethalDamageSlot == victim.Slot || _pendingKills.ContainsKey(victim.Slot))
        {
            if (_allowLethalDamageSlot == victim.Slot &&
                @event.Attacker is { IsValid: true } selfAtk &&
                selfAtk.Slot == victim.Slot)
            {
                info.DontBroadcast = true;
                return HookResult.Handled;
            }
            if (@event.DmgHealth > 500)
            {
                @event.DmgHealth = Math.Clamp(@event.DmgHealth, 1, 500);
                return HookResult.Changed;
            }
            return HookResult.Continue;
        }

        if (pawn != null && pawn.IsValid)
        {
            var expectedHp = _expectedHealthBySlot.TryGetValue(victim.Slot, out var hp) ? hp : 100;
            if (pawn.Health != expectedHp)
            {
                pawn.Health = expectedHp;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_iHealth");
            }
            if (_expectedArmorBySlot.TryGetValue(victim.Slot, out var arm) && pawn.ArmorValue != arm)
            {
                pawn.ArmorValue = arm;
                Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_ArmorValue");
            }
        }
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnItemEquip(EventItemEquip @event, GameEventInfo info)
    {
        if (!_active || @event.Userid is not { IsValid: true } player)
            return HookResult.Continue;

        var slot = player.Slot;
        Server.NextFrame(() =>
        {
            if (!_active) return;
            var ctrl = Utilities.GetPlayerFromSlot(slot);
            ClampGrenadeDeployCooldown(ctrl);
            SyncPlayerWeaponAmmo(ctrl);
        });
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnItemPickup(EventItemPickup @event, GameEventInfo info)
    {
        if (!_active || @event.Userid is not { IsValid: true } player)
            return HookResult.Continue;

        var slot = player.Slot;
        Server.NextFrame(() =>
        {
            if (!_active) return;
            SyncPlayerWeaponAmmo(Utilities.GetPlayerFromSlot(slot));
        });
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnWeaponFire(EventWeaponFire @event, GameEventInfo info)
    {
        if (!_active || @event.Userid is not { IsValid: true } shooter)
            return HookResult.Continue;

        _lastFireServerTickBySteamId[shooter.SteamID] = Server.TickCount;

        var slot = shooter.Slot;
        Server.NextFrame(() =>
        {
            if (!_active) return;
            var ctrl = Utilities.GetPlayerFromSlot(slot);
            var pawn = ctrl?.PlayerPawn.Value;
            var weapon = pawn?.WeaponServices?.ActiveWeapon.Value;
            if (ctrl == null || !ctrl.IsValid || weapon == null || !weapon.IsValid) return;

            var name = weapon.DesignerName ?? string.Empty;
            if (IsNonFirearmDesignerName(name))
                return;

            var defIdx = GetWeaponDefIndex(weapon);
            if (_latestAmmo.TryGetValue((ctrl.SteamID, defIdx), out var ammo))
            {
                ApplyWeaponCsgoAmmo(weapon, weapon.Clip1 <= 0 && ammo.Clip1 > 0 ? ammo.Clip1 : null, ammo.Reserve);
            }
            else if (weapon.Clip1 >= 0 && weapon.Clip1 <= 1)
            {
                weapon.Clip1 = 2;
                Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_iClip1");
            }
        });
        return HookResult.Continue;
    }

    [GameEventHandler]
    public HookResult OnWeaponZoom(EventWeaponZoom @event, GameEventInfo info)
    {
        if (!_active || @event.Userid is not { IsValid: true } player)
            return HookResult.Continue;

        _lastZoomServerTickBySteamId[player.SteamID] = Server.TickCount;
        return HookResult.Continue;
    }

    private static void SyncControllerDeadState(CCSPlayerController? victim)
    {
        if (victim == null || !victim.IsValid)
            return;
        if (victim.PawnIsAlive)
        {
            victim.PawnIsAlive = false;
            Utilities.SetStateChanged(victim, "CCSPlayerController", "m_bPawnIsAlive");
        }
        if (victim.PawnHealth != 0)
        {
            victim.PawnHealth = 0;
            Utilities.SetStateChanged(victim, "CCSPlayerController", "m_iPawnHealth");
        }
    }

    [GameEventHandler(HookMode.Pre)]
    public HookResult OnPlayerDeathPre(EventPlayerDeath @event, GameEventInfo info)
    {
        if (@event.Userid is not { IsValid: true } victim)
            return HookResult.Continue;

        if (_silentClipSlaySlots.Remove(victim.Slot))
        {
            info.DontBroadcast = true;
            SyncControllerDeadState(victim);
            Server.NextFrame(() =>
            {
                if (victim.IsValid)
                {
                    SyncControllerDeadState(victim);
                    if (victim.Score < 0)
                    {
                        victim.Score = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_iScore");
                    }
                    if (victim.ActionTrackingServices != null &&
                        victim.ActionTrackingServices.MatchStats.Kills < 0)
                    {
                        victim.ActionTrackingServices.MatchStats.Kills = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_pActionTrackingServices");
                    }
                }
            });
            return HookResult.Changed;
        }

        if (!_pendingKills.Remove(victim.Slot, out var pending))
            return HookResult.Continue;

        if (pending.Killer is { IsValid: true })
            @event.Attacker = pending.Killer;
        @event.Assister = (pending.Assister is { IsValid: true }) ? pending.Assister : null;

        @event.Weapon = NormalizeKillWeapon(pending.Kill.Weapon);
        @event.Headshot = pending.Kill.Headshot;
        @event.Noscope = pending.Kill.Noscope;
        @event.Thrusmoke = pending.Kill.Thrusmoke;
        @event.Penetrated = pending.Kill.Penetrated;
        @event.Attackerblind = pending.Kill.Attackerblind;
        @event.Attackerinair = pending.Kill.Attackerinair;
        @event.Assistedflash = pending.Kill.Assistedflash;
        @event.DmgHealth = 100;
        @event.Hitgroup = pending.Kill.Headshot ? 1 : 2;
        @event.Noreplay = false;
        if (pending.DistanceMeters > 0.0f)
            @event.Distance = pending.DistanceMeters;
        if (!string.IsNullOrEmpty(pending.WeaponItemId) && string.IsNullOrEmpty(@event.WeaponItemid))
            @event.WeaponItemid = pending.WeaponItemId;

        SyncControllerDeadState(victim);

        var killerCtrl = pending.Killer;
        var headshot = pending.Kill.Headshot;
        if (killerCtrl is { IsValid: true })
        {
            var killerSlot = killerCtrl.Slot;
            var nextKills = _roundKillsBySlot.TryGetValue(killerSlot, out var curK) ? curK + 1 : 1;
            _roundKillsBySlot[killerSlot] = nextKills;
            var curHs = _roundHsBySlot.TryGetValue(killerSlot, out var curH) ? curH : 0;
            var nextHs = headshot ? curHs + 1 : curHs;
            _roundHsBySlot[killerSlot] = nextHs;

            SyncKillerRoundStats(killerCtrl, nextKills, nextHs, headshot);
            Server.NextFrame(() =>
            {
                if (killerCtrl is { IsValid: true })
                    SyncKillerRoundStats(killerCtrl, nextKills, nextHs, headshot);
                if (victim.IsValid)
                {
                    SyncControllerDeadState(victim);
                    if (victim.Score < 0)
                    {
                        victim.Score = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_iScore");
                    }
                    if (victim.ActionTrackingServices != null &&
                        victim.ActionTrackingServices.MatchStats.Kills < 0)
                    {
                        victim.ActionTrackingServices.MatchStats.Kills = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_pActionTrackingServices");
                    }
                }
            });
        }
        else
        {
            Server.NextFrame(() =>
            {
                if (victim.IsValid)
                {
                    SyncControllerDeadState(victim);
                    if (victim.Score < 0)
                    {
                        victim.Score = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_iScore");
                    }
                    if (victim.ActionTrackingServices != null &&
                        victim.ActionTrackingServices.MatchStats.Kills < 0)
                    {
                        victim.ActionTrackingServices.MatchStats.Kills = 0;
                        Utilities.SetStateChanged(victim, "CCSPlayerController", "m_pActionTrackingServices");
                    }
                }
            });
        }

        return HookResult.Changed;
    }

    private void OnTick()
    {
        if (_probeSession != null)
        {
            TickGroundProbe();
            return;
        }

        if (!_active || _script == null)
            return;

        if (_script.IsClipped && !_clipDeadBotsCleaned)
        {
            _clipDeadBotsCleaned = true;
            var aliveNames = new HashSet<string>(
                _script.AliveAtStartNames.Where(n => !string.IsNullOrWhiteSpace(n)),
                StringComparer.OrdinalIgnoreCase);
            if (_ktrack != null)
            {
                foreach (var kp in _ktrack.Players)
                {
                    if (!string.IsNullOrWhiteSpace(kp.NameHint))
                        aliveNames.Add(kp.NameHint);
                }
            }
            if (aliveNames.Count > 0)
            {
                var slayed = 0;
                foreach (var p in Utilities.GetPlayers())
                {
                    if (p is { IsValid: true, IsBot: true, PawnIsAlive: true } &&
                        !aliveNames.Contains(p.PlayerName ?? string.Empty))
                    {
                        _silentClipSlaySlots.Add(p.Slot);
                        _allowLethalDamageSlot = p.Slot;
                        try
                        {
                            p.CommitSuicide(false, true);
                        }
                        finally
                        {
                            _allowLethalDamageSlot = -1;
                        }
                        slayed++;
                    }
                }
                if (slayed > 0)
                    Server.PrintToConsole($"[CSD CLIP] cleared {slayed} pre-dead spawn bots (alive={aliveNames.Count})");
            }
        }

        var replayTick = Server.TickCount - _liveStartTick;
        ClampUpcomingFirearmCooldowns(replayTick);
        while (_nextAmmoIdx < _script.AmmoChanges.Count && _script.AmmoChanges[_nextAmmoIdx].TickIndex <= replayTick)
        {
            var ch = _script.AmmoChanges[_nextAmmoIdx++];
            if (ulong.TryParse(ch.Steam64, out var sid))
            {
                _latestAmmo[(sid, ch.WeaponDefIndex)] = (ch.Clip1, ch.Reserve);
                var player = FindPlayer(ch.Steam64, null);
                SyncPlayerWeaponAmmo(player, ch.WeaponDefIndex);
            }
        }

        while (_nextHurtIdx < _script.HealthChanges.Count &&
               _script.HealthChanges[_nextHurtIdx].TickIndex + NativeHurtFallbackDelayTicks <= replayTick)
        {
            var hIdx = _nextHurtIdx++;
            if (_consumedHurtIndices.Add(hIdx))
                ApplyHealthChange(_script.HealthChanges[hIdx], replayTick);
        }

        while (_nextZoomIdx < _script.ZoomChanges.Count)
        {
            var nextZc = _script.ZoomChanges[_nextZoomIdx];
            var dueTick = nextZc.IsScoped ? nextZc.TickIndex : nextZc.TickIndex + 2;
            if (dueTick > replayTick)
                break;
            _nextZoomIdx++;
            ApplyZoomChange(nextZc);
        }

        while (_nextDropIdx < _script.DroppedWeapons.Count && _script.DroppedWeapons[_nextDropIdx].TickIndex <= replayTick)
        {
            SpawnDroppedWeapon(_script.DroppedWeapons[_nextDropIdx++], replayTick);
        }

        if (!(_kinematicEnabled && _ktrack != null && _nativeKinematicReady))
        {
            ProcessPlayerWeaponDrops(replayTick);
            ProcessPendingWeaponSwaps(replayTick);
            ProcessWeaponPickups(replayTick);
            ProcessHolsteredCosmeticSwaps(replayTick);
            ProcessGroundWeaponAligns(replayTick);
        }
        UpdateWeaponDropArcTraces(replayTick);

        while (_nextKillIdx < _script.Kills.Count &&
               _script.Kills[_nextKillIdx].TickIndex + NativeKillFallbackDelayTicks <= replayTick)
        {
            var kIdx = _nextKillIdx++;
            var kill = _script.Kills[kIdx];
            if (_consumedKillIndices.Add(kIdx))
            {
                TriggerKill(kill, replayTick);
            }
            else
            {
                var v = FindPlayer(kill.VictimSteam64, kill.VictimName);
                if (v != null && _pendingKills.ContainsKey(v.Slot) && IsPawnAlive(v))
                {
                    _pendingKills.Remove(v.Slot);
                    _nativeKills = Math.Max(0, _nativeKills - 1);
                    _killsFired = Math.Max(0, _killsFired - 1);
                    _attributedKills = Math.Max(0, _attributedKills - 1);
                    Server.PrintToConsole($"[CSD WARN] native_hit kill did not kill {v.PlayerName} by tick={replayTick}; falling back");
                    TriggerKill(kill, replayTick);
                }
            }
        }

        UpdateActiveProjectiles(replayTick);
        GuardFalseAirborne(replayTick);

        var postRoundDone = _roundEndedServerTick >= 0 && (Server.TickCount - _roundEndedServerTick) >= 160;
        var windowDone = replayTick >= (_maxReplayTick + 192);
        if (_nextKillIdx >= _script.Kills.Count && (postRoundDone || windowDone))
        {
            var fired = _killsFired;
            var attr = _attributedKills;
            var totalK = _script.Kills.Count;
            var nativeK = _nativeKills;
            var fallbackK = _fallbackKills;
            var hurts = _hurtsApplied;
            var totalH = _script.HealthChanges.Count;
            var nativeH = _nativeHurts;
            var fallbackH = _fallbackHurts;
            var fx = _fxSpawned;
            var sfx = _sfxEmitted;
            var snapped = _smokesSnapped;
            var totalS = _script.Smokes.Count;
            var smokes18s = _smokesDurationAligned;
            var drops = _droppedSpawns;
            var tracked = _projectilesTracked;
            var totalP = _script.Projectiles.Count;
            var snaps = _projectileOriginSnaps;
            var c4p = _nativeBombPlanted;
            var c4d = _nativeBombDefused;
            var fireClamps = _fireCooldownClamps;
            var airGuards = _falseAirborneGuards;
            var kinTicks = _kinematicTicksApplied;
            var kinOffset = _kinematicTickOffset;
            var wepDrops = _weaponDropsFired;
            var totalWepDrops = _script.PlayerWeaponDrops.Count;
            var cosmeticOverrides = _cosmeticOverridesApplied;
            var pickupsConsumed = _weaponPickupsConsumed;
            var holsteredSwaps = _holsteredSwapsApplied;
            var holsteredDrops = _holsteredDropsFired;
            var groundAligns = _groundWeaponsAligned;
            var deathAngFixes = _deathAngleSnapsPrevented;
            var smokeMode = string.IsNullOrWhiteSpace(_script.SmokeDurationMode)
                ? (_script.MatchCsgoSmokeDuration ? "csgo18" : "cs2native")
                : _script.SmokeDurationMode;
            ResetState(restoreDamageCvars: false);
            _postDoneGuard = true;
            Server.PrintToConsole($"[CSD DONE] kills_fired={fired}/{totalK} attributed={attr}/{fired} native_kills={nativeK}/{fired} fallback_kills={fallbackK}/{fired} hurts={hurts}/{totalH} native_hurts={nativeH}/{hurts} fallback_hurts={fallbackH}/{hurts} fx_spawned={fx} sfx_emitted={sfx} smokes_snapped={snapped}/{totalS} smokes_18s={smokes18s} smoke_mode={smokeMode} drops={drops} weapon_drops={wepDrops}/{totalWepDrops} projs_tracked={tracked}/{totalP} origin_snaps={snaps} c4_planted={c4p} c4_defused={c4d} fire_clamps={fireClamps} air_guards={airGuards} kinematic_ticks={kinTicks} kinematic_offset={kinOffset} cosmetic_overrides={cosmeticOverrides} pickups_consumed={pickupsConsumed} holstered_swaps={holsteredSwaps} holstered_drops={holsteredDrops} ground_aligns={groundAligns} death_ang_fixes={deathAngFixes}");
        }
    }

    private void OnEntitySpawned(CEntityInstance entity)
    {
        if (!_active || _script == null || !entity.IsValid)
            return;

        var designerName = entity.DesignerName ?? string.Empty;
        if (!IsSupportedProjectileDesignerName(designerName))
            return;

        var rawHandle = entity.EntityHandle.Raw;
        if (_script.Projectiles.Count > 0)
        {
            if (!_handledProjectileEntities.Add(rawHandle))
                return;

            var entIdx = (int)entity.Index;
            var spawnServerTick = Server.TickCount;
            Server.NextFrame(() => TryBindProjectile(entIdx, rawHandle, designerName, spawnServerTick));
            return;
        }

        // Legacy fallback when .director.json has no `projectiles` trajectory array
        if (!string.Equals(designerName, "smokegrenade_projectile", StringComparison.Ordinal))
            return;
        if (!_handledSmokeEntities.Add(rawHandle))
            return;

        var replayTick = Server.TickCount - _liveStartTick;
        var bestIdx = -1;
        var bestDist = int.MaxValue;
        for (var i = 0; i < _script.Smokes.Count; i++)
        {
            if (_matchedSmokes.Contains(i)) continue;
            var s = _script.Smokes[i];
            if (s.TickIndex < replayTick - 64 || s.TickIndex > replayTick + 384) continue;
            var dist = Math.Abs(s.TickIndex - replayTick);
            if (dist < bestDist)
            {
                bestDist = dist;
                bestIdx = i;
            }
        }
        if (bestIdx < 0)
            return;

        _matchedSmokes.Add(bestIdx);
        var smoke = _script.Smokes[bestIdx];
        var legacyEntIdx = (int)entity.Index;
        Server.NextFrame(() =>
        {
            var proj = Utilities.GetEntityFromIndex<CSmokeGrenadeProjectile>(legacyEntIdx);
            if (proj == null || !proj.IsValid || proj.EntityHandle.Raw != rawHandle)
                return;

            proj.Teleport(new Vector(smoke.X, smoke.Y, smoke.Z + 8.0f), null, new Vector(0.0f, 0.0f, 0.0f));
            _smokesSnapped++;
            Server.PrintToConsole($"[CSD SMOKE] tick={replayTick} target=({smoke.X:F1},{smoke.Y:F1},{smoke.Z:F1})");
        });
    }

    private void TryBindProjectile(int entIdx, uint rawHandle, string designerName, int spawnServerTick)
    {
        if (!_active || _script == null)
            return;

        var proj = Utilities.GetEntityFromIndex<CBaseCSGrenadeProjectile>(entIdx);
        if (proj == null || !proj.IsValid || proj.EntityHandle.Raw != rawHandle)
            return;

        ulong throwerSid = 0UL;
        if (proj.Thrower.Value is { IsValid: true } thPawn && thPawn.OriginalController.Value is { IsValid: true } thCtrl)
            throwerSid = thCtrl.SteamID;
        else if (proj.OriginalThrower.Value is { IsValid: true } oPawn && oPawn.OriginalController.Value is { IsValid: true } oCtrl)
            throwerSid = oCtrl.SteamID;

        var curOrigin = proj.AbsOrigin;
        var spawnReplayTick = spawnServerTick - _liveStartTick;
        var bestIdx = -1;
        var bestScore = double.MaxValue;

        for (var i = 0; i < _script.Projectiles.Count; i++)
        {
            if (_matchedProjectiles.Contains(i)) continue;
            var p = _script.Projectiles[i];
            if (!DoesKindMatchDesigner(p.Kind, designerName)) continue;
            var tickDelta = Math.Abs(p.SpawnTickIndex - spawnReplayTick);
            if (tickDelta > 96 || spawnReplayTick > p.DetonateTickIndex + 8) continue;

            double sidBonus = 0.0;
            if (throwerSid != 0UL && ulong.TryParse(p.ThrowerSteam64, out var psid) && psid == throwerSid)
                sidBonus = -100000.0;

            double dist = 0.0;
            if (curOrigin != null && p.InitPos.Length >= 3)
            {
                var dx = curOrigin.X - p.InitPos[0];
                var dy = curOrigin.Y - p.InitPos[1];
                var dz = curOrigin.Z - p.InitPos[2];
                dist = Math.Sqrt(dx * dx + dy * dy + dz * dz);
            }

            var score = sidBonus + tickDelta * 20.0 + dist;
            if (score < bestScore)
            {
                bestScore = score;
                bestIdx = i;
            }
        }

        if (bestIdx < 0)
            return;

        _matchedProjectiles.Add(bestIdx);
        _projectilesTracked++;
        var matched = _script.Projectiles[bestIdx];
        var ap = new ActiveProjectile(entIdx, rawHandle, matched);
        _activeProjectiles.Add(ap);
        // Align initial velocity only (null pos/ang) so Source 2 preserves the 3D projectile model.
        if (matched.InitVel.Length >= 3)
            proj.Teleport(null, null, ToVec(matched.InitVel));
        Server.PrintToConsole(
            $"[CSD PROJ] kind={matched.Kind} id={matched.Id} spawnTick={spawnReplayTick} (src={matched.SpawnTickIndex}..{matched.DetonateTickIndex}) pts={matched.Points.Count} effects=0x{proj.Effects:X}");
    }

    private void UpdateActiveProjectiles(int replayTick)
    {
        for (var i = _activeProjectiles.Count - 1; i >= 0; i--)
        {
            var ap = _activeProjectiles[i];
            var proj = Utilities.GetEntityFromIndex<CBaseCSGrenadeProjectile>(ap.EntityIndex);
            if (proj == null || !proj.IsValid || proj.EntityHandle.Raw != ap.RawHandle)
            {
                _activeProjectiles.RemoveAt(i);
                continue;
            }
            if (!ApplyProjectileStep(proj, ap, replayTick))
            {
                _activeProjectiles.RemoveAt(i);
            }
        }
    }

    private void SteerProjectile(CBaseCSGrenadeProjectile proj, ActiveProjectile ap, Vector snapPos, Vector vel, float err, int replayTick)
    {
        if (err > 64.0f)
        {
            ap.StuckTicks++;
            if (ap.StuckTicks >= 3 && (replayTick - ap.LastOriginSnapTick) >= 16)
            {
                ap.StuckTicks = 0;
                ap.LastOriginSnapTick = replayTick;
                _projectileOriginSnaps++;
                proj.Teleport(snapPos, null, vel);
                Server.PrintToConsole($"[CSD PROJ_SNAP] tick={replayTick} id={ap.Script.Id} kind={ap.Script.Kind} err={err:F1}");
                return;
            }
        }
        else
        {
            ap.StuckTicks = 0;
        }
        proj.Teleport(null, null, vel);
    }

    private bool ApplyProjectileStep(CBaseCSGrenadeProjectile proj, ActiveProjectile ap, int replayTick)
    {
        var p = ap.Script;
        if (p.Points.Count == 0 || p.DetonatePos.Length < 3)
            return false;

        var cur = proj.AbsOrigin;
        if (cur == null)
            return true;

        var rawIdx = replayTick - p.SpawnTickIndex;
        var idx = Math.Clamp(rawIdx, 0, p.Points.Count - 1);
        var pos = ToVec(p.Points[idx]);
        var nextIdx = Math.Min(idx + 1, p.Points.Count - 1);
        var target = ToVec(p.Points[nextIdx]);
        var det = ToVec(p.DetonatePos);

        var isMolotov = string.Equals(p.Kind, "molotov", StringComparison.Ordinal) ||
                        string.Equals(p.Kind, "incgrenade", StringComparison.Ordinal);
        var targetZ = (isMolotov && replayTick < p.DetonateTickIndex - 2) ? (target.Z + 2.5f) : target.Z;
        var vx = (target.X - cur.X) * 64.0f;
        var vy = (target.Y - cur.Y) * 64.0f;
        var vz = (targetZ - cur.Z) * 64.0f + 2.5f;
        var speed = MathF.Sqrt(vx * vx + vy * vy + vz * vz);
        if (speed > 1400.0f)
        {
            var scale = 1400.0f / speed;
            vx *= scale;
            vy *= scale;
            vz *= scale;
            speed = 1400.0f;
        }
        var vel = new Vector(vx, vy, vz);
        var err = Dist3(cur, pos);

        if (string.Equals(p.Kind, "smoke", StringComparison.Ordinal))
        {
            var sp = proj.As<CSmokeGrenadeProjectile>();
            if (sp != null && sp.IsValid && sp.DidSmokeEffect)
            {
                if (!ap.CountedSmoke)
                {
                    ap.CountedSmoke = true;
                    _smokesSnapped++;
                }

                int shift;
                if (p.DurationShiftTicks.HasValue)
                {
                    shift = Math.Clamp(p.DurationShiftTicks.Value, 0, 320);
                }
                else if (_script?.MatchCsgoSmokeDuration == true)
                {
                    var csgoDurTicks = (p.ExpireTickIndex.HasValue && p.ExpireTickIndex.Value > p.DetonateTickIndex)
                        ? (p.ExpireTickIndex.Value - p.DetonateTickIndex)
                        : 1155;
                    shift = Math.Clamp(Cs2VisualClearSmokeTicks - csgoDurTicks, 0, 320);
                }
                else
                {
                    shift = 0;
                }
                if (shift <= 16)
                    return false;

                if (!ap.AdjustedSmokeDuration)
                {
                    ap.AdjustedSmokeDuration = true;
                    if (sp.SmokeEffectTickBegin > shift + 1)
                    {
                        var oldBegin = sp.SmokeEffectTickBegin;
                        sp.SmokeEffectTickBegin = oldBegin - shift;
                        Utilities.SetStateChanged(sp, "CSmokeGrenadeProjectile", "m_nSmokeEffectTickBegin");
                        _smokesDurationAligned++;
                        Server.PrintToConsole($"[CSD SMOKE_DUR] tick={replayTick} id={p.Id} reason={p.DurationReason ?? "legacy"} begin={oldBegin}->{sp.SmokeEffectTickBegin} shift={shift}");
                    }
                    return false;
                }
                return false;
            }

            if (replayTick < p.DetonateTickIndex - 2)
            {
                if (speed < 55.0f)
                {
                    if (speed > 1e-3f)
                    {
                        var boost = 60.0f / speed;
                        vel = new Vector(vel.X * boost, vel.Y * boost, vel.Z * boost);
                    }
                    else
                    {
                        vel = new Vector(55.0f, 0.0f, 15.0f);
                    }
                }
                SteerProjectile(proj, ap, new Vector(pos.X, pos.Y, pos.Z + 2.0f), vel, err, replayTick);
                return true;
            }

            if (!ap.SnappedLanding)
            {
                ap.SnappedLanding = true;
                var detErr = Dist3(cur, det);
                var didSnap = detErr > 24.0f;
                if (didSnap)
                {
                    _projectileOriginSnaps++;
                    proj.Teleport(new Vector(det.X, det.Y, det.Z + 4.0f), null, new Vector(0.0f, 0.0f, 0.0f));
                }
                else
                {
                    proj.Teleport(null, null, new Vector(0.0f, 0.0f, 0.0f));
                }
                if (!ap.CountedSmoke)
                {
                    ap.CountedSmoke = true;
                    _smokesSnapped++;
                    Server.PrintToConsole($"[CSD SMOKE] tick={replayTick} id={p.Id} bloom=({det.X:F1},{det.Y:F1},{det.Z:F1}) err={detErr:F1} snap={didSnap} exp={p.ExpireTickIndex}");
                }
            }
            return replayTick <= p.DetonateTickIndex + 128;
        }

        if (isMolotov)
        {
            if (replayTick < p.DetonateTickIndex - 2)
            {
                SteerProjectile(proj, ap, new Vector(pos.X, pos.Y, pos.Z + 2.5f), vel, err, replayTick);
                return true;
            }

            if (!ap.ReleasedMolotov)
            {
                ap.ReleasedMolotov = true;
                var xyErr = MathF.Sqrt((cur.X - det.X) * (cur.X - det.X) + (cur.Y - det.Y) * (cur.Y - det.Y));
                var zErr = MathF.Abs(cur.Z - det.Z);
                var didSnap = xyErr > 28.0f || zErr > 48.0f;
                if (didSnap)
                {
                    _projectileOriginSnaps++;
                    proj.Teleport(new Vector(det.X, det.Y, det.Z + 18.0f), null, new Vector(0.0f, 0.0f, -450.0f));
                }
                else
                {
                    proj.Teleport(null, null, new Vector((det.X - cur.X) * 64.0f, (det.Y - cur.Y) * 64.0f, -450.0f));
                }
                Server.PrintToConsole($"[CSD MOLO] tick={replayTick} id={p.Id} ignite=({det.X:F1},{det.Y:F1},{det.Z:F1}) xyErr={xyErr:F1} snap={didSnap}");
            }
            return false;
        }

        // flash / he / decoy
        if (replayTick < p.DetonateTickIndex)
        {
            SteerProjectile(proj, ap, pos, vel, err, replayTick);
            return true;
        }

        proj.Teleport(null, null, new Vector(0.0f, 0.0f, 0.0f));
        return false;
    }

    private static float Dist3(Vector a, Vector b)
    {
        var dx = a.X - b.X;
        var dy = a.Y - b.Y;
        var dz = a.Z - b.Z;
        return MathF.Sqrt(dx * dx + dy * dy + dz * dz);
    }

    private static bool IsSupportedProjectileDesignerName(string name)
        => name is "smokegrenade_projectile"
            or "flashbang_projectile"
            or "hegrenade_projectile"
            or "molotov_projectile"
            or "decoy_projectile";

    private static bool DoesKindMatchDesigner(string kind, string designerName)
        => designerName switch
        {
            "smokegrenade_projectile" => string.Equals(kind, "smoke", StringComparison.Ordinal),
            "flashbang_projectile" => string.Equals(kind, "flash", StringComparison.Ordinal),
            "hegrenade_projectile" => string.Equals(kind, "he", StringComparison.Ordinal),
            "molotov_projectile" => string.Equals(kind, "molotov", StringComparison.Ordinal) ||
                                    string.Equals(kind, "incgrenade", StringComparison.Ordinal),
            "decoy_projectile" => string.Equals(kind, "decoy", StringComparison.Ordinal),
            _ => false
        };

    private static void ClampGrenadeDeployCooldown(CCSPlayerController? ctrl)
    {
        if (ctrl == null || !ctrl.IsValid || !ctrl.PawnIsAlive)
            return;
        var weapon = ctrl.PlayerPawn.Value?.WeaponServices?.ActiveWeapon.Value;
        if (weapon == null || !weapon.IsValid)
            return;
        var name = weapon.DesignerName ?? string.Empty;
        if (!name.Contains("grenade", StringComparison.OrdinalIgnoreCase) &&
            !name.Contains("flashbang", StringComparison.OrdinalIgnoreCase) &&
            !name.Contains("molotov", StringComparison.OrdinalIgnoreCase) &&
            !name.Contains("decoy", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        var maxReady = Server.TickCount + 1;
        if (weapon.NextPrimaryAttackTick > maxReady)
        {
            weapon.NextPrimaryAttackTick = maxReady;
            Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_nNextPrimaryAttackTick");
        }
        if (weapon.NextSecondaryAttackTick > maxReady)
        {
            weapon.NextSecondaryAttackTick = maxReady;
            Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_nNextSecondaryAttackTick");
        }
    }

    private void ClampUpcomingFirearmCooldowns(int replayTick)
    {
        if (_script == null || _script.FireActions.Count == 0)
            return;

        while (_nextFireActionIdx < _script.FireActions.Count &&
               _script.FireActions[_nextFireActionIdx].TickIndex < replayTick - 1)
        {
            _nextFireActionIdx++;
        }

        var nowTick = Server.TickCount;
        var nowTime = Server.CurrentTime;

        for (var i = _nextFireActionIdx; i < _script.FireActions.Count; i++)
        {
            var act = _script.FireActions[i];
            if (act.TickIndex > replayTick + 2)
                break;
            if (_consumedFireActionIndices.Contains(i))
                continue;
            if (!ulong.TryParse(act.Steam64, out var sid))
                continue;

            var isZoom = string.Equals(act.Kind, "zoom", StringComparison.OrdinalIgnoreCase);
            var isSecondary = string.Equals(act.Kind, "secondary", StringComparison.OrdinalIgnoreCase);
            var targetServerTick = _liveStartTick + act.TickIndex;
            if (isZoom)
            {
                if (_lastZoomServerTickBySteamId.TryGetValue(sid, out var lastZ) && lastZ >= targetServerTick - 2)
                {
                    _consumedFireActionIndices.Add(i);
                    continue;
                }
            }
            else if (!isSecondary)
            {
                if (_lastFireServerTickBySteamId.TryGetValue(sid, out var lastF) && lastF >= targetServerTick - 2)
                {
                    _consumedFireActionIndices.Add(i);
                    continue;
                }
            }

            var player = FindPlayer(act.Steam64, null);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            var ws = pawn?.WeaponServices;
            var weapon = ws?.ActiveWeapon.Value;
            if (pawn == null || !pawn.IsValid || weapon == null || !weapon.IsValid)
                continue;

            var dName = weapon.DesignerName ?? string.Empty;
            var isKnife = IsKnifeDesignerName(dName);
            if (IsNonFirearmDesignerName(dName) && !isKnife)
                continue;

            var effMaxClampTicks = isKnife ? 24 : MaxFirearmCooldownClampTicks;
            var maxClampTick = nowTick + effMaxClampTicks;
            var maxClampTime = nowTime + (effMaxClampTicks / 64.0f) + 0.02f;

            var clamped = false;
            var oldPri = weapon.NextPrimaryAttackTick;
            var oldSec = weapon.NextSecondaryAttackTick;
            var oldNextAtk = 0.0f;

            if ((!isZoom && !isSecondary) || isKnife)
            {
                if (weapon.NextPrimaryAttackTick > nowTick && weapon.NextPrimaryAttackTick <= maxClampTick)
                {
                    weapon.NextPrimaryAttackTick = nowTick;
                    weapon.NextPrimaryAttackTickRatio = 0.0f;
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_nNextPrimaryAttackTick");
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_flNextPrimaryAttackTickRatio");
                    clamped = true;
                }
                else if (weapon.NextPrimaryAttackTick == nowTick && weapon.NextPrimaryAttackTickRatio > 0.0f)
                {
                    weapon.NextPrimaryAttackTickRatio = 0.0f;
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_flNextPrimaryAttackTickRatio");
                    clamped = true;
                }
            }
            if (isZoom || isSecondary || isKnife)
            {
                if (weapon.NextSecondaryAttackTick > nowTick && weapon.NextSecondaryAttackTick <= maxClampTick)
                {
                    weapon.NextSecondaryAttackTick = nowTick;
                    weapon.NextSecondaryAttackTickRatio = 0.0f;
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_nNextSecondaryAttackTick");
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_flNextSecondaryAttackTickRatio");
                    clamped = true;
                }
                else if (weapon.NextSecondaryAttackTick == nowTick && weapon.NextSecondaryAttackTickRatio > 0.0f)
                {
                    weapon.NextSecondaryAttackTickRatio = 0.0f;
                    Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_flNextSecondaryAttackTickRatio");
                    clamped = true;
                }
            }

            try
            {
                var csWs = ws?.As<CCSPlayer_WeaponServices>();
                if (csWs != null && csWs.NextAttack > nowTime && csWs.NextAttack <= maxClampTime)
                {
                    oldNextAtk = csWs.NextAttack;
                    csWs.NextAttack = nowTime;
                    Utilities.SetStateChanged(pawn, "CBasePlayerPawn", "m_pWeaponServices");
                    clamped = true;
                }
            }
            catch { }

            if (clamped)
            {
                _fireCooldownClamps++;
                var clampTag = isZoom ? "ZOOM_CLAMP" : (isSecondary ? "SEC_CLAMP" : "FIRE_CLAMP");
                Server.PrintToConsole(
                    $"[CSD {clampTag}] tick={replayTick} actTick={act.TickIndex} player={player.PlayerName} wep={dName} pri={oldPri}->{weapon.NextPrimaryAttackTick} sec={oldSec}->{weapon.NextSecondaryAttackTick} nextAtk={oldNextAtk:F3}->{nowTime:F3}");
            }
        }
    }

    private static bool IsInsideGroundedRun(List<int[]> runs, int replayTick)
    {
        for (var i = 0; i < runs.Count; i++)
        {
            var r = runs[i];
            if (r.Length < 2) continue;
            if (replayTick < r[0] + 2) return false;
            if (replayTick <= r[1] - 2) return true;
        }
        return false;
    }

    private void InitNativeKinematicFunctions()
    {
        if (_vecScratch == IntPtr.Zero)
            _vecScratch = Marshal.AllocHGlobal(12);

        var sigOrigin = DefaultSigSetAbsOrigin;
        var sigVel = DefaultSigSetAbsVelocity;
        try
        {
            var gdPath = Path.Combine(Server.GameDirectory, "csgo", "addons", "dtr-controller", "gamedata.json");
            if (!File.Exists(gdPath))
                gdPath = Path.Combine(Server.GameDirectory, "addons", "dtr-controller", "gamedata.json");
            if (File.Exists(gdPath))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(gdPath));
                if (doc.RootElement.TryGetProperty("CBaseEntity::SetAbsOrigin", out var oEl) &&
                    oEl.TryGetProperty("signatures", out var oSig) &&
                    oSig.TryGetProperty("windows", out var oWin))
                {
                    var s = oWin.GetString();
                    if (!string.IsNullOrWhiteSpace(s)) sigOrigin = s.Trim();
                }
                if (doc.RootElement.TryGetProperty("CBaseEntity::SetAbsVelocity", out var vEl) &&
                    vEl.TryGetProperty("signatures", out var vSig) &&
                    vSig.TryGetProperty("windows", out var vWin))
                {
                    var s = vWin.GetString();
                    if (!string.IsNullOrWhiteSpace(s)) sigVel = s.Trim();
                }
            }
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD KINEMATIC WARN] gamedata read fallback: {ex.Message}");
        }

        try
        {
            _fnSetAbsOrigin = new MemoryFunctionVoid<nint, nint>(sigOrigin, Addresses.ServerPath);
            _fnSetAbsVelocity = new MemoryFunctionVoid<nint, nint>(sigVel, Addresses.ServerPath);
            _nativeKinematicReady = true;
        }
        catch (Exception ex)
        {
            _fnSetAbsOrigin = null;
            _fnSetAbsVelocity = null;
            _nativeKinematicReady = false;
            Server.PrintToConsole($"[CSD KINEMATIC ERR] native init failed: {ex.Message}");
        }
    }

    private KinematicTrackData? TryLoadCompanionKinematicTrack(string directorJsonPath, DirectorScript script)
    {
        var dir = Path.GetDirectoryName(directorJsonPath) ?? Server.GameDirectory;
        var candidates = new List<string>();
        if (!string.IsNullOrWhiteSpace(script.KinematicTrack))
            candidates.Add(Path.IsPathRooted(script.KinematicTrack) ? script.KinematicTrack : Path.Combine(dir, script.KinematicTrack));
        if (directorJsonPath.EndsWith(".director.json", StringComparison.OrdinalIgnoreCase))
            candidates.Add(directorJsonPath[..^".director.json".Length] + ".ktrack");
        candidates.Add(Path.ChangeExtension(directorJsonPath, ".ktrack"));

        string? foundPath = null;
        foreach (var c in candidates)
        {
            if (!string.IsNullOrWhiteSpace(c) && File.Exists(c))
            {
                foundPath = c;
                break;
            }
        }
        if (foundPath == null)
            return null;

        try
        {
            var bytes = File.ReadAllBytes(foundPath);
            if (bytes.Length < 16 || bytes[0] != (byte)'C' || bytes[1] != (byte)'S' || bytes[2] != (byte)'K' || bytes[3] != (byte)'T')
            {
                Server.PrintToConsole($"[CSD KINEMATIC WARN] invalid header in {foundPath}");
                return null;
            }
            using var ms = new MemoryStream(bytes, writable: false);
            using var br = new BinaryReader(ms, Encoding.UTF8);
            br.ReadBytes(4);
            var version = br.ReadUInt32();
            var tickCount = (int)br.ReadUInt32();
            var playerCount = (int)br.ReadUInt32();
            if (version != 1 || tickCount <= 0 || playerCount <= 0)
                return null;

            var nameBySid = new Dictionary<ulong, string>();
            foreach (var dp in script.Players)
            {
                if (ulong.TryParse(dp.SteamId, out var sid))
                    nameBySid[sid] = dp.Name;
            }

            var players = new List<KinematicPlayerTrack>(playerCount);
            for (var p = 0; p < playerCount; p++)
            {
                var steamId = br.ReadUInt64();
                var firstTick = br.ReadInt32();
                var sampleCount = (int)br.ReadUInt32();
                var samples = new KinematicSample[sampleCount];
                for (var i = 0; i < sampleCount; i++)
                {
                    var x = br.ReadSingle();
                    var y = br.ReadSingle();
                    var z = br.ReadSingle();
                    var vx = br.ReadSingle();
                    var vy = br.ReadSingle();
                    var vz = br.ReadSingle();
                    var duck = br.ReadSingle();
                    var flags = br.ReadByte();
                    br.ReadBytes(3);
                    samples[i] = new KinematicSample(x, y, z, vx, vy, vz, duck, flags);
                }
                nameBySid.TryGetValue(steamId, out var nameHint);
                players.Add(new KinematicPlayerTrack(steamId, steamId.ToString(), nameHint ?? string.Empty, firstTick, samples));
            }
            return new KinematicTrackData(tickCount, players);
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD KINEMATIC ERR] failed reading {foundPath}: {ex.Message}");
            return null;
        }
    }

    private CCSPlayerController? ResolveKinematicPlayer(KinematicPlayerTrack kp)
    {
        if (_slotBySteamId.TryGetValue(kp.SteamId, out var cachedSlot))
        {
            var cachedCtrl = Utilities.GetPlayerFromSlot(cachedSlot);
            if (cachedCtrl is { IsValid: true } && cachedCtrl.SteamID == kp.SteamId)
                return cachedCtrl;
        }
        var found = FindPlayer(kp.SteamIdStr, kp.NameHint);
        if (found is { IsValid: true })
            _slotBySteamId[kp.SteamId] = found.Slot;
        return found;
    }

    private bool TryLockKinematicPhase(int replayTick)
    {
        if (_ktrack == null)
            return false;
        if (replayTick < 1)
            return false;

        var anyMoving = false;
        foreach (var kp in _ktrack.Players)
        {
            var ctrl = ResolveKinematicPlayer(kp);
            var pawn = ctrl?.PlayerPawn.Value;
            if (!IsPawnAlive(ctrl) || pawn == null || !pawn.IsValid || pawn.AbsOrigin == null || pawn.AbsVelocity == null)
                continue;
            var spd = MathF.Sqrt(pawn.AbsVelocity.X * pawn.AbsVelocity.X + pawn.AbsVelocity.Y * pawn.AbsVelocity.Y);
            if (spd > 50.0f)
            {
                anyMoving = true;
                break;
            }
        }
        if (!anyMoving && replayTick < 60)
            return false;

        var bestOffset = 0;
        var bestMeanDist = double.MaxValue;
        for (var d = -2; d <= 2; d++)
        {
            double totalDist = 0;
            var matchedCount = 0;
            foreach (var kp in _ktrack.Players)
            {
                var ctrl = ResolveKinematicPlayer(kp);
                var pawn = ctrl?.PlayerPawn.Value;
                if (!IsPawnAlive(ctrl) || pawn == null || !pawn.IsValid || pawn.AbsOrigin == null)
                    continue;
                if (anyMoving && pawn.AbsVelocity != null)
                {
                    var spd = MathF.Sqrt(pawn.AbsVelocity.X * pawn.AbsVelocity.X + pawn.AbsVelocity.Y * pawn.AbsVelocity.Y);
                    if (spd <= 50.0f)
                        continue;
                }
                if (!kp.TryGetSample(replayTick + d, out var smp) || !smp.IsAlive)
                    continue;
                var dx = pawn.AbsOrigin.X - smp.X;
                var dy = pawn.AbsOrigin.Y - smp.Y;
                var dz = pawn.AbsOrigin.Z - smp.Z;
                totalDist += Math.Sqrt(dx * dx + dy * dy + dz * dz);
                matchedCount++;
            }
            if (matchedCount > 0)
            {
                var meanDist = totalDist / matchedCount;
                if (meanDist < bestMeanDist)
                {
                    bestMeanDist = meanDist;
                    bestOffset = d;
                }
            }
        }

        _kinematicTickOffset = bestOffset;
        _kinematicPhaseLocked = true;
        var distLog = bestMeanDist < 1e9 ? bestMeanDist : 0.0;
        Server.PrintToConsole($"[CSD KINEMATIC] phase_locked offset={_kinematicTickOffset} dist={distLog:F3} replayTick={replayTick}");
        return true;
    }

    private void CallSetAbsOrigin(nint entityHandle, float x, float y, float z)
    {
        if (_fnSetAbsOrigin == null || _vecScratch == IntPtr.Zero) return;
        Marshal.WriteInt32(_vecScratch, 0, BitConverter.SingleToInt32Bits(x));
        Marshal.WriteInt32(_vecScratch, 4, BitConverter.SingleToInt32Bits(y));
        Marshal.WriteInt32(_vecScratch, 8, BitConverter.SingleToInt32Bits(z));
        _fnSetAbsOrigin.Invoke(entityHandle, _vecScratch);
    }

    private void CallSetAbsVelocity(nint entityHandle, float vx, float vy, float vz)
    {
        if (_fnSetAbsVelocity == null || _vecScratch == IntPtr.Zero) return;
        Marshal.WriteInt32(_vecScratch, 0, BitConverter.SingleToInt32Bits(vx));
        Marshal.WriteInt32(_vecScratch, 4, BitConverter.SingleToInt32Bits(vy));
        Marshal.WriteInt32(_vecScratch, 8, BitConverter.SingleToInt32Bits(vz));
        _fnSetAbsVelocity.Invoke(entityHandle, _vecScratch);
    }

    private static float WrapAngleDelta(float a, float b)
    {
        var d = (a - b) % 360.0f;
        if (d > 180.0f) d -= 360.0f;
        else if (d < -180.0f) d += 360.0f;
        return d;
    }

    private static void SyncBotLookAngles(CCSPlayerPawn pawn, float pitch, float yaw)
    {
        try
        {
            if (pawn.Bot is { } bot && bot.Handle != IntPtr.Zero)
            {
                bot.LookPitch = pitch;
                bot.LookYaw = yaw;
                bot.LookPitchVel = 0f;
                bot.LookYawVel = 0f;
                bot.LookAheadAngle = yaw;
                bot.LookAtSpotDuration = 0f;
            }
        }
        catch { }
    }

    private void CaptureAndFreezeDeathAngles(CCSPlayerController victim, CCSPlayerPawn? victimPawn)
    {
        if (victimPawn is not { IsValid: true })
            return;
        var eye = victimPawn.EyeAngles;
        SyncBotLookAngles(victimPawn, eye.X, eye.Y);
        var now = Server.TickCount;
        _frozenDeathAnglesBySlot[victim.Slot] = (eye.X, eye.Y, eye.Z, now, now + 8);
    }

    private void RestoreFrozenDeathAngles()
    {
        if (_frozenDeathAnglesBySlot.Count == 0)
            return;

        var now = Server.TickCount;
        List<int>? toRemove = null;

        foreach (var kv in _frozenDeathAnglesBySlot)
        {
            var slot = kv.Key;
            var entry = kv.Value;
            if (now > entry.ExpireTick)
            {
                (toRemove ??= new List<int>()).Add(slot);
                continue;
            }

            var ctrl = Utilities.GetPlayerFromSlot(slot);
            var pawn = ctrl?.PlayerPawn.Value;
            if (ctrl == null || !ctrl.IsValid || pawn == null || !pawn.IsValid)
            {
                (toRemove ??= new List<int>()).Add(slot);
                continue;
            }

            if (now > entry.DeathTick && pawn.Health > 0 && pawn.LifeState == 0)
            {
                (toRemove ??= new List<int>()).Add(slot);
                continue;
            }

            SyncBotLookAngles(pawn, entry.Pitch, entry.Yaw);

            var eye = pawn.EyeAngles;
            var dp = MathF.Abs(eye.X - entry.Pitch);
            var dy = MathF.Abs(WrapAngleDelta(eye.Y, entry.Yaw));
            var drifted = dp > 0.05f || dy > 0.05f;
            if (drifted || now <= entry.DeathTick + 1)
            {
                eye.X = entry.Pitch;
                eye.Y = entry.Yaw;
                eye.Z = entry.Roll;
                Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_angEyeAngles");

                var vAng = pawn.V_angle;
                vAng.X = entry.Pitch;
                vAng.Y = entry.Yaw;
                vAng.Z = entry.Roll;
                Utilities.SetStateChanged(pawn, "CBasePlayerPawn", "v_angle");

                var dEye = pawn.DeathEyeAngles;
                dEye.X = entry.Pitch;
                dEye.Y = entry.Yaw;
                dEye.Z = entry.Roll;

                if (pawn.CBodyComponent?.SceneNode is { } node)
                {
                    var absRot = node.AbsRotation;
                    absRot.Y = entry.Yaw;
                    var rot = node.Rotation;
                    rot.Y = entry.Yaw;
                }

                if (dp > 0.5f || dy > 0.5f)
                {
                    _deathAngleSnapsPrevented++;
                    var replayTick = now - _liveStartTick;
                    Server.PrintToConsole(
                        $"[CSD DEATH_ANG_FIX] tick={replayTick} player={ctrl.PlayerName} dp={dp:F2} dy={dy:F2} restored=({entry.Pitch:F2},{entry.Yaw:F2})");
                }
            }
        }

        if (toRemove != null)
        {
            foreach (var s in toRemove)
                _frozenDeathAnglesBySlot.Remove(s);
        }
    }

    private void OnServerPostEntityThink()
    {
        if (!_active)
            return;

        RestoreFrozenDeathAngles();

        if (!_kinematicEnabled || _ktrack == null || !_nativeKinematicReady)
            return;

        var replayTick = Server.TickCount - _liveStartTick;
        if (replayTick < 0)
            return;

        if (!_kinematicPhaseLocked && !TryLockKinematicPhase(replayTick))
            return;

        var kTick = replayTick + _kinematicTickOffset;
        if (kTick < 0 || kTick >= _ktrack.TickCount)
            return;

        if (_worldGroundHandle == 0xFFFFFFFFu)
            _worldGroundHandle = Utilities.GetEntityFromIndex<CBaseEntity>(0)?.EntityHandle.Raw ?? 0xFFFFFFFFu;

        foreach (var kp in _ktrack.Players)
        {
            if (!kp.TryGetSample(kTick, out var sample) || !sample.IsAlive)
                continue;

            var ctrl = ResolveKinematicPlayer(kp);
            if (!IsPawnAlive(ctrl) || _pendingKills.ContainsKey(ctrl!.Slot))
                continue;

            var pawn = ctrl.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid)
                continue;

            var targetMt = sample.IsLadder ? MoveType_t.MOVETYPE_LADDER : MoveType_t.MOVETYPE_WALK;
            if (pawn.MoveType != targetMt || pawn.ActualMoveType != targetMt)
            {
                pawn.MoveType = targetMt;
                pawn.ActualMoveType = targetMt;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_MoveType");
            }

            if ((pawn.Flags & 1u) != 0 && pawn.GroundEntity.IsValid && pawn.GroundEntity.Raw != 0xFFFFFFFFu)
                _lastGroundHandleBySlot[ctrl.Slot] = pawn.GroundEntity.Raw;

            var nextFlags = sample.OnGround ? (pawn.Flags | 1u) : (pawn.Flags & ~1u);
            nextFlags = sample.Ducked ? (nextFlags | 2u) : (nextFlags & ~2u);
            if (nextFlags != pawn.Flags)
            {
                pawn.Flags = nextFlags;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_fFlags");
            }

            if (sample.OnGround)
            {
                if (!pawn.GroundEntity.IsValid)
                {
                    var gndRaw = _lastGroundHandleBySlot.TryGetValue(ctrl.Slot, out var prevGnd) && prevGnd != 0xFFFFFFFFu
                        ? prevGnd
                        : _worldGroundHandle;
                    if (gndRaw != 0xFFFFFFFFu)
                    {
                        pawn.GroundEntity.Raw = gndRaw;
                        Utilities.SetStateChanged(pawn, "CBaseEntity", "m_hGroundEntity");
                    }
                }
            }
            else if (pawn.GroundEntity.IsValid)
            {
                pawn.GroundEntity.Raw = 0xFFFFFFFFu;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_hGroundEntity");
            }

            if (pawn.MovementServices is { } rawMs && rawMs.Handle != IntPtr.Zero)
            {
                var ms = new CCSPlayer_MovementServices(rawMs.Handle);
                if (MathF.Abs(ms.DuckAmount - sample.DuckAmount) > 0.005f ||
                    ms.Ducked != sample.Ducked ||
                    ms.Ducking != sample.Ducking)
                {
                    ms.DuckAmount = sample.DuckAmount;
                    ms.Ducked = sample.Ducked;
                    ms.Ducking = sample.Ducking;
                    Utilities.SetStateChanged(pawn, "CBasePlayerPawn", "m_pMovementServices");
                }
            }

            var expectedViewZ = 64.093811f - 18.017593f * sample.DuckAmount;
            if (MathF.Abs(pawn.ViewOffset.Z - expectedViewZ) > 0.1f)
            {
                pawn.ViewOffset.Z = expectedViewZ;
                Utilities.SetStateChanged(pawn, "CBaseModelEntity", "m_vecViewOffset");
            }

            CallSetAbsOrigin(pawn.Handle, sample.X, sample.Y, sample.Z);
            CallSetAbsVelocity(pawn.Handle, sample.Vx, sample.Vy, sample.Vz);
            _kinematicTicksApplied++;
        }

        ProcessPlayerWeaponDrops(replayTick);
        ProcessPendingWeaponSwaps(replayTick);
        ProcessWeaponPickups(replayTick);
        ProcessHolsteredCosmeticSwaps(replayTick);
        ProcessGroundWeaponAligns(replayTick);
    }

    private int TryResolveDropWeaponVtableSlot(IntPtr itemServicesHandle)
    {
        if (_dropWeaponVtableSlot >= 0)
            return _dropWeaponVtableSlot;
        if (itemServicesHandle == IntPtr.Zero)
            return -1;
        try
        {
            var dropActiveSlot = GameData.GetOffset("CCSPlayer_ItemServices_DropActivePlayerWeapon");
            if (dropActiveSlot < 0 || dropActiveSlot > 512)
            {
                Server.PrintToConsole($"[CSD WEP_DROP_RESOLVE_ERR] invalid gamedata offset={dropActiveSlot}");
                return -1;
            }
            var vtable = Marshal.ReadIntPtr(itemServicesHandle);
            if (vtable == IntPtr.Zero)
                return -1;
            var fnPtr = Marshal.ReadIntPtr(vtable, dropActiveSlot * IntPtr.Size);
            if (fnPtr == IntPtr.Zero)
                return -1;

            if (Marshal.ReadByte(fnPtr, 0) == 0xE9)
            {
                var rel = Marshal.ReadInt32(fnPtr, 1);
                fnPtr = IntPtr.Add(fnPtr, 5 + rel);
            }

            var buf = new byte[384];
            var len = 0;
            for (; len < buf.Length; len++)
            {
                var b = Marshal.ReadByte(fnPtr, len);
                buf[len] = b;
                if (len >= 4 && b == 0xCC && buf[len - 1] == 0xCC && buf[len - 2] == 0xCC && buf[len - 3] == 0xCC)
                {
                    len -= 3;
                    break;
                }
            }

            for (var i = 0; i + 9 <= len; i++)
            {
                if (buf[i] == 0x48 && buf[i + 1] == 0x8B && buf[i + 2] == 0xCF &&
                    buf[i + 3] == 0xFF && buf[i + 4] == 0x90)
                {
                    var disp = BitConverter.ToInt32(buf, i + 5);
                    if (disp > 0 && disp % IntPtr.Size == 0 && disp / IntPtr.Size >= 8 && disp / IntPtr.Size < 256)
                    {
                        _dropWeaponVtableSlot = disp / IntPtr.Size;
                        Server.PrintToConsole($"[CSD WEP_DROP_RESOLVE] DropWeapon vtable slot={_dropWeaponVtableSlot} (disp=0x{disp:X}, from gamedata slot={dropActiveSlot})");
                        return _dropWeaponVtableSlot;
                    }
                }
            }

            for (var i = 0; i + 6 <= len; i++)
            {
                if (buf[i] == 0xFF && buf[i + 1] >= 0x90 && buf[i + 1] <= 0x97 && buf[i + 1] != 0x94)
                {
                    var hasMovRcx = false;
                    for (var back = Math.Max(0, i - 9); back <= i - 3; back++)
                    {
                        if (buf[back] == 0x48 && buf[back + 1] == 0x8B && buf[back + 2] >= 0xC8 && buf[back + 2] <= 0xCF)
                        {
                            hasMovRcx = true;
                            break;
                        }
                    }
                    if (!hasMovRcx)
                        continue;
                    var disp = BitConverter.ToInt32(buf, i + 2);
                    if (disp > 0 && disp % IntPtr.Size == 0 && disp / IntPtr.Size >= 8 && disp / IntPtr.Size < 256)
                    {
                        _dropWeaponVtableSlot = disp / IntPtr.Size;
                        Server.PrintToConsole($"[CSD WEP_DROP_RESOLVE] DropWeapon vtable slot={_dropWeaponVtableSlot} (fallback disp=0x{disp:X}, from gamedata slot={dropActiveSlot})");
                        return _dropWeaponVtableSlot;
                    }
                }
            }

            Server.PrintToConsole($"[CSD WEP_DROP_RESOLVE_ERR] DropWeapon call pattern not found in slot={dropActiveSlot} len={len}");
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD WEP_DROP_RESOLVE_ERR] {ex.Message}");
        }
        return -1;
    }

    private void ProcessPlayerWeaponDrops(int replayTick)
    {
        if (_script == null || _script.PlayerWeaponDrops.Count == 0)
            return;

        while (_nextWeaponDropIdx < _script.PlayerWeaponDrops.Count &&
               _script.PlayerWeaponDrops[_nextWeaponDropIdx].TickIndex <= replayTick)
        {
            var wd = _script.PlayerWeaponDrops[_nextWeaponDropIdx++];
            var player = FindPlayer(wd.Steam64, null);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid || pawn.WeaponServices == null ||
                pawn.ItemServices == null || pawn.ItemServices.Handle == IntPtr.Zero)
                continue;

            var ws = pawn.WeaponServices;
            var active = ws.ActiveWeapon.Value;
            CBasePlayerWeapon? targetWeapon = null;
            var activeMatches = active is { IsValid: true } && MatchesWeaponDrop(active, wd);
            if (!wd.IsHolstered && activeMatches)
            {
                targetWeapon = active;
            }
            else if (wd.IsHolstered)
            {
                if (activeMatches)
                {
                    targetWeapon = active;
                }
                else
                {
                    foreach (var h in ws.MyWeapons)
                    {
                        var w = h.Value;
                        if (w is { IsValid: true } && MatchesWeaponDrop(w, wd))
                        {
                            targetWeapon = w;
                            break;
                        }
                    }
                }
                if (targetWeapon == null)
                {
                    Server.PrintToConsole(
                        $"[CSD WEP_DROP_SKIP_HOLSTERED] tick={replayTick} player={player.PlayerName} want={wd.DesignerName} (def={wd.WeaponDefIndex}) holstered_missing active={active?.DesignerName ?? "null"}");
                    continue;
                }
            }
            else
            {
                Server.PrintToConsole(
                    $"[CSD WEP_DROP_SKIP_HOLSTERED] tick={replayTick} player={player.PlayerName} want={wd.DesignerName} (def={wd.WeaponDefIndex}) active={active?.DesignerName ?? "null"}");
                continue;
            }

            if (targetWeapon == null || !targetWeapon.IsValid)
                continue;

            var pVel = pawn.AbsVelocity;
            var pAng = pawn.EyeAngles;
            var wepName = targetWeapon.DesignerName ?? wd.DesignerName;
            var entIdx = (int)targetWeapon.Index;
            var isTrueHolstered = active == null || !active.IsValid || targetWeapon.Index != active.Index;
            try
            {
                if (isTrueHolstered)
                {
                    var dropSlot = TryResolveDropWeaponVtableSlot(pawn.ItemServices.Handle);
                    if (dropSlot < 0)
                    {
                        Server.PrintToConsole(
                            $"[CSD WEP_DROP_HOLSTER_UNRESOLVED] tick={replayTick} player={player.PlayerName} wep={wepName}");
                        continue;
                    }
                    _holsteredDropProtectActive[player.Slot] = replayTick + 8;
                    var dropFn = VirtualFunction.CreateVoid<IntPtr, IntPtr, IntPtr, IntPtr>(ws.Handle, dropSlot);
                    dropFn(ws.Handle, targetWeapon.Handle, IntPtr.Zero, IntPtr.Zero);
                    _holsteredDropsFired++;
                }
                else
                {
                    var itemSvc = new CCSPlayer_ItemServices(pawn.ItemServices.Handle);
                    itemSvc.DropActivePlayerWeapon(targetWeapon);
                }
                _weaponDropsFired++;
                _recentDroppedWeaponEntities.Add((entIdx, replayTick));
                _alignedGroundEntityIndices.Remove(entIdx);

                var thrown = Utilities.GetEntityFromIndex<CBasePlayerWeapon>(entIdx);
                if (thrown is { IsValid: true } && !thrown.OwnerEntity.IsValid)
                {
                    Vector? throwVel = null;
                    if (wd.InitVel is { Length: >= 3 })
                    {
                        throwVel = ToVec(wd.InitVel);
                    }
                    else
                    {
                        var pRad = wd.EyePitch * (MathF.PI / 180.0f);
                        var yRad = wd.EyeYaw * (MathF.PI / 180.0f);
                        var cp = MathF.Cos(pRad);
                        throwVel = new Vector(
                            (pVel?.X ?? 0f) + cp * MathF.Cos(yRad) * 300.0f,
                            (pVel?.Y ?? 0f) + cp * MathF.Sin(yRad) * 300.0f,
                            (pVel?.Z ?? 0f) - MathF.Sin(pRad) * 300.0f + 80.0f
                        );
                    }
                    if (throwVel != null)
                        thrown.Teleport(null, null, throwVel);
                }

                var thrownPos = thrown is { IsValid: true } ? thrown.AbsOrigin : null;
                var thrownVel = thrown is { IsValid: true } ? thrown.AbsVelocity : null;
                var ownerValid = thrown is { IsValid: true } && thrown.OwnerEntity.IsValid;
                var startZ = thrownPos?.Z ?? (pawn.AbsOrigin?.Z ?? 0f);
                if (thrown is { IsValid: true })
                    _trackedWeaponDropArcs.Add((entIdx, wepName, replayTick, startZ));

                if (wd.IsSameWeaponSwap && !string.IsNullOrWhiteSpace(wepName))
                {
                    var giveTick = wd.SwapEquipTickIndex > replayTick ? wd.SwapEquipTickIndex : replayTick + 1;
                    _pendingWeaponSwaps.Add(new PendingWeaponSwap
                    {
                        Steam64 = wd.Steam64,
                        WeaponDefIndex = wd.WeaponDefIndex,
                        DesignerName = wepName,
                        DroppedEntityIndex = entIdx,
                        TargetTickIndex = giveTick,
                        PickupPos = wd.SwapPickupPos,
                        ExpectedItemId = TryParseUlong(wd.SwapPickupItemId) ?? 0UL,
                        ExpectedOrigOwner = TryParseUlong(wd.SwapPickupOriginalOwnerSteamId) ?? 0UL,
                        IsHolstered = wd.IsHolstered || isTrueHolstered
                    });
                }

                Server.PrintToConsole(
                    $"[CSD WEP_DROP] tick={replayTick} player={player.PlayerName} wep={wepName} def={wd.WeaponDefIndex} holstered={isTrueHolstered} pawnVel=({pVel?.X ?? 0:F0},{pVel?.Y ?? 0:F0},{pVel?.Z ?? 0:F0}) ang=({pAng?.X ?? 0:F1},{pAng?.Y ?? 0:F1}) thrownPos=({thrownPos?.X ?? 0:F1},{thrownPos?.Y ?? 0:F1},{thrownPos?.Z ?? 0:F1}) thrownVel=({thrownVel?.X ?? 0:F0},{thrownVel?.Y ?? 0:F0},{thrownVel?.Z ?? 0:F0}) owner={ownerValid}");
            }
            catch (Exception ex)
            {
                Server.PrintToConsole($"[CSD WEP_DROP_ERR] tick={replayTick} player={player.PlayerName} def={wd.WeaponDefIndex}: {ex.Message}");
            }
        }
    }

    private void ProcessPendingWeaponSwaps(int replayTick)
    {
        if (_pendingWeaponSwaps.Count == 0)
            return;

        for (var i = _pendingWeaponSwaps.Count - 1; i >= 0; i--)
        {
            var sw = _pendingWeaponSwaps[i];
            if (replayTick < sw.TargetTickIndex)
                continue;
            _pendingWeaponSwaps.RemoveAt(i);

            var player = FindPlayer(sw.Steam64, null);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid || pawn.WeaponServices == null)
                continue;
            var ws = pawn.WeaponServices;

            CBasePlayerWeapon? otherSame = null;
            foreach (var h in ws.MyWeapons)
            {
                var w = h.Value;
                if (w is { IsValid: true } && (int)w.Index != sw.DroppedEntityIndex &&
                    ((sw.WeaponDefIndex > 0 && GetWeaponDefIndex(w) == sw.WeaponDefIndex) ||
                     string.Equals(w.DesignerName ?? string.Empty, sw.DesignerName, StringComparison.OrdinalIgnoreCase)))
                {
                    otherSame = w;
                    break;
                }
            }

            if (otherSame == null)
            {
                var consumedGround = TryConsumeMatchingGroundWeapon(
                    pawn,
                    sw.DesignerName,
                    sw.DroppedEntityIndex,
                    sw.PickupPos,
                    sw.ExpectedItemId,
                    sw.ExpectedOrigOwner,
                    replayTick);
                if (consumedGround)
                    _consumedPickupTick[(player.SteamID, sw.WeaponDefIndex)] = replayTick;

                if (sw.IsHolstered)
                    _holsteredDropProtectActive[player.Slot] = replayTick + 8;

                player.GiveNamedItem(sw.DesignerName);
                if (sw.WeaponDefIndex > 0)
                    SyncPlayerWeaponAmmo(player, sw.WeaponDefIndex);
                if (!sw.IsHolstered)
                {
                    var curAct = ws.ActiveWeapon.Value;
                    if (curAct == null || !curAct.IsValid ||
                        (sw.WeaponDefIndex > 0 && GetWeaponDefIndex(curAct) != sw.WeaponDefIndex))
                    {
                        player.ExecuteClientCommandFromServer($"use {sw.DesignerName}");
                    }
                }
                Server.PrintToConsole(
                    $"[CSD WEP_SWAP_GIVE] tick={replayTick} player={player.PlayerName} wep={sw.DesignerName} holstered={sw.IsHolstered} consumedGround={consumedGround} active={ws.ActiveWeapon.Value?.DesignerName ?? "null"}");
            }
            else
            {
                if (sw.WeaponDefIndex > 0)
                    SyncPlayerWeaponAmmo(player, sw.WeaponDefIndex);
                if (!sw.IsHolstered)
                {
                    var curAct = ws.ActiveWeapon.Value;
                    if (curAct == null || !curAct.IsValid)
                        player.ExecuteClientCommandFromServer($"use {sw.DesignerName}");
                }
                Server.PrintToConsole(
                    $"[CSD WEP_SWAP_ALREADY] tick={replayTick} player={player.PlayerName} wep={sw.DesignerName} active={ws.ActiveWeapon.Value?.DesignerName ?? "null"}");
            }
        }
    }

    private void ProcessWeaponPickups(int replayTick)
    {
        for (var i = _recentDroppedWeaponEntities.Count - 1; i >= 0; i--)
        {
            if (replayTick - _recentDroppedWeaponEntities[i].DropTick > 24)
                _recentDroppedWeaponEntities.RemoveAt(i);
        }

        if (_script == null || _script.WeaponPickups.Count == 0)
            return;

        while (_nextWeaponPickupIdx < _script.WeaponPickups.Count &&
               _script.WeaponPickups[_nextWeaponPickupIdx].TickIndex <= replayTick)
        {
            var pk = _script.WeaponPickups[_nextWeaponPickupIdx++];
            if (pk.WeaponDefIndex <= 0 || string.IsNullOrWhiteSpace(pk.DesignerName))
                continue;
            var player = FindPlayer(pk.Steam64, null);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid)
                continue;

            if (_consumedPickupTick.TryGetValue((player.SteamID, pk.WeaponDefIndex), out var ct) &&
                Math.Abs(replayTick - ct) <= 24)
            {
                continue;
            }

            if (TryConsumeMatchingGroundWeapon(
                    pawn,
                    pk.DesignerName,
                    -1,
                    pk.Pos,
                    TryParseUlong(pk.ItemId) ?? 0UL,
                    TryParseUlong(pk.OriginalOwnerSteamId) ?? 0UL,
                    replayTick))
            {
                _weaponPickupsConsumed++;
                _consumedPickupTick[(player.SteamID, pk.WeaponDefIndex)] = replayTick;
                Server.PrintToConsole(
                    $"[CSD WEP_PICKUP_CONSUME] tick={replayTick} player={player.PlayerName} wep={pk.DesignerName} def={pk.WeaponDefIndex}");
            }
        }
    }

    private void ProcessHolsteredCosmeticSwaps(int replayTick)
    {
        if (!_active || _script == null || _weaponCosmeticTimelines.Count == 0)
            return;

        foreach (var ((sid, defIdx), entries) in _weaponCosmeticTimelines)
        {
            if (entries.Count < 2)
                continue;
            var target = ResolveCosmeticTimelineEntry(entries, replayTick);
            if (target.PhaseIndex <= 0 || replayTick < target.TickIndex + 10)
                continue;
            if (_appliedCosmeticPhase.TryGetValue((sid, defIdx), out var applied) && applied >= target.PhaseIndex)
                continue;
            if (_pendingWeaponSwaps.Any(s => string.Equals(s.Steam64, target.Steam64, StringComparison.Ordinal) && s.WeaponDefIndex == defIdx))
                continue;

            var player = FindPlayer(target.Steam64, null);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid || pawn.WeaponServices == null)
                continue;
            var ws = pawn.WeaponServices;

            CBasePlayerWeapon? owned = null;
            foreach (var h in ws.MyWeapons)
            {
                var w = h.Value;
                if (w is { IsValid: true } && GetWeaponDefIndex(w) == defIdx)
                {
                    owned = w;
                    break;
                }
            }
            if (owned == null || !owned.IsValid)
                continue;

            var act = ws.ActiveWeapon.Value;
            if (act is { IsValid: true } && (int)act.Index == (int)owned.Index)
                continue;

            _appliedCosmeticPhase[(sid, defIdx)] = target.PhaseIndex;
            var consumedGround = TryConsumeMatchingGroundWeapon(
                pawn,
                target.DesignerName,
                (int)owned.Index,
                target.PickupPos,
                TryParseUlong(target.ItemId) ?? 0UL,
                TryParseUlong(target.OriginalOwnerSteamId) ?? 0UL,
                replayTick);
            if (consumedGround)
                _consumedPickupTick[(sid, defIdx)] = replayTick;

            try
            {
                VirtualFunctions.RemovePlayerItemVirtual(ws.Handle, owned.Handle);
            }
            catch (Exception ex)
            {
                Server.PrintToConsole($"[CSD HOLSTERED_SWAP_ERR] tick={replayTick} player={player.PlayerName} wep={target.DesignerName}: {ex.Message}");
                continue;
            }

            var capPlayer = player;
            var capDesigner = target.DesignerName;
            var capDef = defIdx;
            var capPhase = target.PhaseIndex;
            Server.NextFrame(() =>
            {
                if (!_active || !IsPawnAlive(capPlayer))
                    return;
                var cp = capPlayer.PlayerPawn.Value;
                if (cp == null || !cp.IsValid || cp.WeaponServices == null)
                    return;
                var csWs = new CCSPlayer_WeaponServices(cp.WeaponServices.Handle);
                var prevNoAuto = csWs.DisableAutoDeploy;
                csWs.DisableAutoDeploy = true;
                try
                {
                    capPlayer.GiveNamedItem(capDesigner);
                }
                finally
                {
                    csWs.DisableAutoDeploy = prevNoAuto;
                }
                SyncPlayerWeaponAmmo(capPlayer, capDef);
                _holsteredSwapsApplied++;
                Server.PrintToConsole(
                    $"[CSD HOLSTERED_SWAP] tick={replayTick} player={capPlayer.PlayerName} wep={capDesigner} phase={capPhase} consumedGround={consumedGround}");
            });
        }
    }

    private bool TryConsumeMatchingGroundWeapon(
        CCSPlayerPawn pawn,
        string designerName,
        int excludeEntIdx,
        float[]? pickupPos,
        ulong expectedItemId,
        ulong expectedOrigOwner,
        int replayTick)
    {
        if (string.IsNullOrWhiteSpace(designerName) || pawn.AbsOrigin == null)
            return false;

        var pOrigin = pawn.AbsOrigin;
        var hasPickupPos = pickupPos is { Length: >= 3 };
        var refX = hasPickupPos ? pickupPos![0] : pOrigin.X;
        var refY = hasPickupPos ? pickupPos![1] : pOrigin.Y;
        var refZ = hasPickupPos ? pickupPos![2] : pOrigin.Z;

        CBasePlayerWeapon? bestGround = null;
        var bestScore = double.NegativeInfinity;

        foreach (var gw in Utilities.FindAllEntitiesByDesignerName<CBasePlayerWeapon>(designerName))
        {
            if (gw == null || !gw.IsValid || gw.OwnerEntity.IsValid || gw.AbsOrigin == null)
                continue;
            var gwIdx = (int)gw.Index;
            if (excludeEntIdx > 0 && gwIdx == excludeEntIdx)
                continue;

            var recentlyDropped = false;
            for (var ri = _recentDroppedWeaponEntities.Count - 1; ri >= 0; ri--)
            {
                var rd = _recentDroppedWeaponEntities[ri];
                if (rd.EntityIndex == gwIdx && (replayTick - rd.DropTick) <= 16)
                {
                    recentlyDropped = true;
                    break;
                }
            }
            if (recentlyDropped)
                continue;

            var dx = gw.AbsOrigin.X - refX;
            var dy = gw.AbsOrigin.Y - refY;
            var dz = gw.AbsOrigin.Z - refZ;
            var distToRef = MathF.Sqrt(dx * dx + dy * dy + dz * dz);

            var pdx = gw.AbsOrigin.X - pOrigin.X;
            var pdy = gw.AbsOrigin.Y - pOrigin.Y;
            var pdz = gw.AbsOrigin.Z - pOrigin.Z;
            var distToPawn = MathF.Sqrt(pdx * pdx + pdy * pdy + pdz * pdz);
            var effDist = MathF.Min(distToRef, distToPawn);

            var groundItemId = gw.AttributeManager?.Item?.ItemID ?? 0UL;
            var groundOrigOwner = ((ulong)gw.OriginalOwnerXuidHigh << 32) | gw.OriginalOwnerXuidLow;
            var itemMatch = expectedItemId > 0 && groundItemId == expectedItemId;
            var ownerMatch = expectedOrigOwner > 0 && groundOrigOwner == expectedOrigOwner;

            var maxAllowedDist = itemMatch ? 400.0f : (ownerMatch ? 256.0f : 180.0f);
            if (effDist > maxAllowedDist)
                continue;

            var tieDist = hasPickupPos ? distToRef : distToPawn;
            var score = (itemMatch ? 1_000_000.0 : 0.0)
                      + (ownerMatch ? 10_000.0 : 0.0)
                      - tieDist;
            if (score > bestScore)
            {
                bestScore = score;
                bestGround = gw;
            }
        }

        if (bestGround == null || !bestGround.IsValid)
            return false;

        bestGround.Remove();
        return true;
    }

    private void InitNativeCosmeticFunctions()
    {
        _nativeCosmeticsReady = false;
        try
        {
            var isLinux = RuntimeInformation.IsOSPlatform(OSPlatform.Linux);
            _fnSetAttributeByName = new MemoryFunctionWithReturn<nint, string, float, nint>(
                isLinux ? DefaultSigSetAttributeByNameLinux : DefaultSigSetAttributeByNameWin);
            _fnEconItemViewCtor = new MemoryFunctionWithReturn<nint, nint>(
                isLinux ? DefaultSigEconItemViewCtorLinux : DefaultSigEconItemViewCtorWin);
            if (!isLinux)
            {
                _fnEconItemViewDtor = new MemoryFunctionWithReturn<nint, int, nint>(DefaultSigEconItemViewDtorWin);
            }
            _nativeCosmeticsReady = !isLinux;
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD WARN] InitNativeCosmeticFunctions failed: {ex.Message}");
            _fnSetAttributeByName = null;
            _fnEconItemViewCtor = null;
            _fnEconItemViewDtor = null;
            _nativeCosmeticsReady = false;
        }
    }

    private void DisposeCosmeticItemViews()
    {
        if (_cosmeticItemViews.Count == 0)
            return;
        foreach (var ptr in _cosmeticItemViews.Values)
        {
            if (ptr == IntPtr.Zero)
                continue;
            try
            {
                _fnEconItemViewDtor?.Invoke(ptr, 0);
            }
            catch { }
            try
            {
                Marshal.FreeHGlobal(ptr);
            }
            catch { }
        }
        _cosmeticItemViews.Clear();
    }

    private static CCSPlayerController? GetPlayerFromItemServices(IntPtr itemServicesPtr)
    {
        if (itemServicesPtr == IntPtr.Zero)
            return null;
        var itemServices = new CCSPlayer_ItemServices(itemServicesPtr);
        var pawn = itemServices.Pawn.Value;
        if (pawn == null || !pawn.IsValid)
            return null;
        var ctrlEnt = pawn.Controller.Value;
        if (ctrlEnt == null || !ctrlEnt.IsValid)
            return null;
        var player = new CCSPlayerController(ctrlEnt.Handle);
        if (!player.IsValid || !player.IsBot || player.IsHLTV)
            return null;
        return player;
    }

    private static DirectorWeaponCosmeticEntry ResolveCosmeticTimelineEntry(List<DirectorWeaponCosmeticEntry> entries, int replayTick)
    {
        var chosen = entries[0];
        for (var i = 1; i < entries.Count; i++)
        {
            var gap = entries[i].TickIndex - entries[i - 1].TickIndex;
            var lead = Math.Min(4, Math.Max(0, gap / 2));
            if (replayTick + lead >= entries[i].TickIndex)
                chosen = entries[i];
            else
                break;
        }
        return chosen;
    }

    private static ulong? TryParseUlong(string? s)
        => !string.IsNullOrWhiteSpace(s) && ulong.TryParse(s.Trim(), out var v) ? v : null;

    private void RebuildGroundWeaponAlignStates()
    {
        _groundWeaponAlignStates.Clear();
        _alignedGroundEntityIndices.Clear();
        if (_script == null || _script.GroundWeaponAligns.Count == 0)
            return;
        foreach (var al in _script.GroundWeaponAligns)
        {
            if (al == null || string.IsNullOrWhiteSpace(al.DesignerName) || al.Pos.Length < 3)
                continue;
            _groundWeaponAlignStates.Add(new GroundWeaponAlignState
            {
                Align = al,
                ExpectedOrigOwner = TryParseUlong(al.OriginalOwnerSteamId) ?? 0UL,
                Done = false
            });
        }
    }

    private void ProcessGroundWeaponAligns(int replayTick)
    {
        if (_groundWeaponAlignStates.Count == 0)
            return;

        for (var i = 0; i < _groundWeaponAlignStates.Count; i++)
        {
            var st = _groundWeaponAlignStates[i];
            if (st.Done)
                continue;
            var al = st.Align;
            if (replayTick < al.TickIndex)
                break;
            if (replayTick > al.ExpireTickIndex)
            {
                st.Done = true;
                continue;
            }

            CBasePlayerWeapon? bestGw = null;
            var bestScore = double.NegativeInfinity;
            var tx = al.Pos[0];
            var ty = al.Pos[1];

            foreach (var gw in Utilities.FindAllEntitiesByDesignerName<CBasePlayerWeapon>(al.DesignerName))
            {
                if (gw == null || !gw.IsValid || gw.OwnerEntity.IsValid || gw.AbsOrigin == null)
                    continue;
                var gwIdx = (int)gw.Index;
                if (_alignedGroundEntityIndices.Contains(gwIdx))
                    continue;

                var dx = gw.AbsOrigin.X - tx;
                var dy = gw.AbsOrigin.Y - ty;
                var dist2d = MathF.Sqrt(dx * dx + dy * dy);
                if (dist2d > 280.0f)
                    continue;

                var groundOrigOwner = ((ulong)gw.OriginalOwnerXuidHigh << 32) | gw.OriginalOwnerXuidLow;
                var ownerMatch = st.ExpectedOrigOwner > 0 && groundOrigOwner == st.ExpectedOrigOwner;
                var score = (ownerMatch ? 10_000.0 : 0.0) - dist2d;
                if (score > bestScore)
                {
                    bestScore = score;
                    bestGw = gw;
                }
            }

            if (bestGw == null || !bestGw.IsValid)
                continue;

            var oldPos = bestGw.AbsOrigin;
            var oldX = oldPos?.X ?? 0f;
            var oldY = oldPos?.Y ?? 0f;
            var oldZ = oldPos?.Z ?? 0f;
            var targetPos = new Vector(al.Pos[0], al.Pos[1], al.Pos[2]);
            bestGw.Teleport(targetPos, null, new Vector(0f, 0f, -20f));
            _alignedGroundEntityIndices.Add((int)bestGw.Index);
            st.Done = true;
            _groundWeaponsAligned++;
            var matchedOwner = st.ExpectedOrigOwner > 0 &&
                ((((ulong)bestGw.OriginalOwnerXuidHigh << 32) | bestGw.OriginalOwnerXuidLow) == st.ExpectedOrigOwner);
            Server.PrintToConsole(
                $"[CSD WEP_ALIGN] tick={replayTick} wep={al.DesignerName} ent={(int)bestGw.Index} from=({oldX:F1},{oldY:F1},{oldZ:F1}) to=({al.Pos[0]:F1},{al.Pos[1]:F1},{al.Pos[2]:F1}) ownerMatch={matchedOwner}");
        }
    }

    private HookResult OnGiveNamedItemPre(DynamicHook hook)
    {
        if (!_active || _script == null)
            return HookResult.Continue;
        var hasProtect = _holsteredDropProtectActive.Count > 0;
        var hasCosmetics = _nativeCosmeticsReady && _weaponCosmeticTimelines.Count > 0;
        if (!hasProtect && !hasCosmetics)
            return HookResult.Continue;
        try
        {
            var itemSvcPtr = hook.GetParam<IntPtr>(0);
            var itemName = hook.GetParam<string>(1);
            if (string.IsNullOrWhiteSpace(itemName))
                return HookResult.Continue;
            var player = GetPlayerFromItemServices(itemSvcPtr);
            if (player == null)
                return HookResult.Continue;

            var replayTick = Math.Max(0, Server.TickCount - _liveStartTick);
            var defIdx = GetDesignerWeaponDefIndex(itemName);
            if (defIdx > 0 && _holsteredDropProtectActive.TryGetValue(player.Slot, out var protectUntil))
            {
                if (replayTick <= protectUntil)
                {
                    var ws = player.PlayerPawn.Value?.WeaponServices;
                    if (ws != null && ws.Handle != IntPtr.Zero)
                    {
                        var csWs = new CCSPlayer_WeaponServices(ws.Handle);
                        _savedAutoDeployForGive[player.Slot] = csWs.DisableAutoDeploy;
                        csWs.DisableAutoDeploy = true;
                        Server.PrintToConsole(
                            $"[CSD HOLSTER_PROTECT_PRE] tick={replayTick} player={player.PlayerName} wep={itemName} def={defIdx}");
                    }
                }
                else
                {
                    _holsteredDropProtectActive.Remove(player.Slot);
                }
            }

            if (!hasCosmetics || defIdx <= 0 ||
                !_weaponCosmeticTimelines.TryGetValue((player.SteamID, defIdx), out var timeline) || timeline.Count == 0)
                return HookResult.Continue;

            var entry = ResolveCosmeticTimelineEntry(timeline, replayTick);
            var prevView = hook.GetParam<IntPtr>(3);
            if (entry.IsStock)
            {
                hook.SetParam<IntPtr>(3, IntPtr.Zero);
                _pendingGiveCosmeticPost[player.Slot] = (defIdx, entry);
                _appliedCosmeticPhase[(player.SteamID, defIdx)] = entry.PhaseIndex;
                Server.PrintToConsole(
                    $"[CSD COSMETIC_PRE] tick={replayTick} player={player.PlayerName} wep={itemName} phase={entry.PhaseIndex} stock=True prevView=0x{prevView.ToInt64():X} newView=0x0");
            }
            else if (TryPrepareOverrideItemView(player, entry, out var viewPtr))
            {
                hook.SetParam<IntPtr>(3, viewPtr);
                _pendingGiveCosmeticPost[player.Slot] = (defIdx, entry);
                _appliedCosmeticPhase[(player.SteamID, defIdx)] = entry.PhaseIndex;
                Server.PrintToConsole(
                    $"[CSD COSMETIC_PRE] tick={replayTick} player={player.PlayerName} wep={itemName} phase={entry.PhaseIndex} pk={entry.PaintKit} wear={entry.Wear:F4} seed={entry.Seed} cname='{entry.CustomName ?? ""}' stickers={entry.Stickers.Count} prevView=0x{prevView.ToInt64():X} newView=0x{viewPtr.ToInt64():X}");
            }
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD COSMETIC_PRE_ERR] {ex.Message}");
        }
        return HookResult.Continue;
    }

    private HookResult OnGiveNamedItemPost(DynamicHook hook)
    {
        if (!_active || (_savedAutoDeployForGive.Count == 0 && _pendingGiveCosmeticPost.Count == 0))
            return HookResult.Continue;
        try
        {
            var player = GetPlayerFromItemServices(hook.GetParam<IntPtr>(0));
            if (player == null)
                return HookResult.Continue;

            if (_savedAutoDeployForGive.Remove(player.Slot, out var savedAutoDeploy))
            {
                _holsteredDropProtectActive.Remove(player.Slot);
                var ws = player.PlayerPawn.Value?.WeaponServices;
                if (ws != null && ws.Handle != IntPtr.Zero)
                    new CCSPlayer_WeaponServices(ws.Handle).DisableAutoDeploy = savedAutoDeploy;
            }

            if (!_pendingGiveCosmeticPost.Remove(player.Slot, out var ov))
                return HookResult.Continue;
            var retPtr = hook.GetReturn<IntPtr>();
            if (retPtr == IntPtr.Zero)
                return HookResult.Continue;
            var weapon = new CBasePlayerWeapon(retPtr);
            if (!weapon.IsValid)
                return HookResult.Continue;

            var origSteamId = ov.Entry.IsStock ? 0UL : (TryParseUlong(ov.Entry.OriginalOwnerSteamId) ?? player.SteamID);
            var lo = (uint)(origSteamId & 0xFFFFFFFFUL);
            var hi = (uint)(origSteamId >> 32);
            if (weapon.OriginalOwnerXuidLow != lo)
            {
                weapon.OriginalOwnerXuidLow = lo;
                Utilities.SetStateChanged(weapon, "CEconEntity", "m_OriginalOwnerXuidLow");
            }
            if (weapon.OriginalOwnerXuidHigh != hi)
            {
                weapon.OriginalOwnerXuidHigh = hi;
                Utilities.SetStateChanged(weapon, "CEconEntity", "m_OriginalOwnerXuidHigh");
            }
            _cosmeticOverridesApplied++;
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD COSMETIC_POST_ERR] {ex.Message}");
        }
        return HookResult.Continue;
    }

    private bool TryPrepareOverrideItemView(CCSPlayerController player, DirectorWeaponCosmeticEntry entry, out IntPtr viewPtr)
    {
        viewPtr = IntPtr.Zero;
        if (_fnSetAttributeByName == null || _fnEconItemViewCtor == null || entry.WeaponDefIndex <= 0)
            return false;

        var key = (player.Slot, entry.WeaponDefIndex);
        if (!_cosmeticItemViews.TryGetValue(key, out viewPtr) || viewPtr == IntPtr.Zero)
        {
            var size = Schema.GetClassSize("CEconItemView");
            if (size <= 0)
                return false;
            var alloc = Marshal.AllocHGlobal(size);
            try
            {
                _fnEconItemViewCtor.Invoke(alloc);
                viewPtr = alloc;
                _cosmeticItemViews[key] = viewPtr;
            }
            catch
            {
                Marshal.FreeHGlobal(alloc);
                viewPtr = IntPtr.Zero;
                return false;
            }
        }

        var view = new CEconItemView(viewPtr);
        var netAttrs = view.NetworkedDynamicAttributes;
        var baseAttrs = view.AttributeList;
        if (netAttrs.Handle == IntPtr.Zero || baseAttrs.Handle == IntPtr.Zero)
            return false;

        var origSteamId = TryParseUlong(entry.OriginalOwnerSteamId) ?? player.SteamID;
        var itemId = TryParseUlong(entry.ItemId) ?? 0UL;
        if (itemId == 0UL)
            itemId = _nextSyntheticItemId++;

        view.Initialized = true;
        view.ItemDefinitionIndex = (ushort)entry.WeaponDefIndex;
        view.AccountID = entry.ItemAccountId.HasValue ? (uint)entry.ItemAccountId.Value : (uint)(origSteamId & 0xFFFFFFFFUL);
        view.EntityQuality = entry.Quality ?? (entry.StattrakCounter.HasValue ? 9 : 4);
        view.ItemID = itemId;
        view.ItemIDLow = (uint)(itemId & 0xFFFFFFFFUL);
        view.ItemIDHigh = (uint)(itemId >> 32);
        view.CustomName = entry.CustomName ?? string.Empty;

        netAttrs.Attributes.RemoveAll();
        baseAttrs.Attributes.RemoveAll();

        void ApplyAttributes(CAttributeList list)
        {
            if (entry.PaintKit > 0)
            {
                _fnSetAttributeByName.Invoke(list.Handle, "set item texture prefab", entry.PaintKit);
                _fnSetAttributeByName.Invoke(list.Handle, "set item texture seed", entry.Seed);
                _fnSetAttributeByName.Invoke(list.Handle, "set item texture wear", entry.Wear);
            }
            if (entry.StattrakCounter.HasValue)
            {
                _fnSetAttributeByName.Invoke(list.Handle, "kill eater", BitConverter.Int32BitsToSingle(entry.StattrakCounter.Value));
                _fnSetAttributeByName.Invoke(list.Handle, "kill eater score type", 0f);
            }
            foreach (var s in entry.Stickers)
            {
                if (s.Slot < 0 || s.Slot > 4 || s.StickerId <= 0)
                    continue;
                var pfx = $"sticker slot {s.Slot}";
                _fnSetAttributeByName.Invoke(list.Handle, pfx + " id", BitConverter.UInt32BitsToSingle((uint)s.StickerId));
                _fnSetAttributeByName.Invoke(list.Handle, pfx + " schema", 0f);
                _fnSetAttributeByName.Invoke(list.Handle, pfx + " wear", s.Wear);
                if (s.Rotation.HasValue)
                    _fnSetAttributeByName.Invoke(list.Handle, pfx + " rotation", s.Rotation.Value);
                if (MathF.Abs(s.OffsetX) > 1e-6f)
                    _fnSetAttributeByName.Invoke(list.Handle, pfx + " offset x", s.OffsetX);
                if (MathF.Abs(s.OffsetY) > 1e-6f)
                    _fnSetAttributeByName.Invoke(list.Handle, pfx + " offset y", s.OffsetY);
                if (s.Scale.HasValue)
                    _fnSetAttributeByName.Invoke(list.Handle, pfx + " scale", s.Scale.Value);
            }
        }

        ApplyAttributes(netAttrs);
        ApplyAttributes(baseAttrs);
        return true;
    }



    private static bool MatchesWeaponDrop(CBasePlayerWeapon weapon, DirectorPlayerWeaponDrop wd)
    {
        if (wd.WeaponDefIndex > 0 && GetWeaponDefIndex(weapon) == wd.WeaponDefIndex)
            return true;
        return !string.IsNullOrWhiteSpace(wd.DesignerName) &&
               string.Equals(weapon.DesignerName ?? string.Empty, wd.DesignerName, StringComparison.OrdinalIgnoreCase);
    }

    private void UpdateWeaponDropArcTraces(int replayTick)
    {
        for (var i = _trackedWeaponDropArcs.Count - 1; i >= 0; i--)
        {
            var tr = _trackedWeaponDropArcs[i];
            var age = replayTick - tr.DropTick;
            if (age > 48)
            {
                _trackedWeaponDropArcs.RemoveAt(i);
                continue;
            }
            if (age is 5 or 15 or 30 or 45)
            {
                var ent = Utilities.GetEntityFromIndex<CBasePlayerWeapon>(tr.EntityIndex);
                if (ent != null && ent.IsValid && ent.AbsOrigin != null)
                {
                    var p = ent.AbsOrigin;
                    var v = ent.AbsVelocity;
                    Server.PrintToConsole(
                        $"[CSD WEP_DROP_ARC] +{age}t wep={tr.Name} pos=({p.X:F1},{p.Y:F1},{p.Z:F1}) vel=({v?.X ?? 0:F0},{v?.Y ?? 0:F0},{v?.Z ?? 0:F0}) own={ent.OwnerEntity.IsValid}");
                }
            }
        }
    }

    private void GuardFalseAirborne(int replayTick)
    {
        if ((_kinematicEnabled && _ktrack != null && _nativeKinematicReady) ||
            _script == null || _script.Players.Count == 0)
            return;

        foreach (var dp in _script.Players)
        {
            if (dp.GroundedRuns.Count == 0)
                continue;

            var player = FindPlayer(dp.SteamId, dp.Name);
            if (!IsPawnAlive(player))
                continue;
            var pawn = player!.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid || pawn.MoveType == MoveType_t.MOVETYPE_LADDER)
                continue;

            var onGround = (pawn.Flags & 1u) != 0;
            var gndValid = pawn.GroundEntity.IsValid;
            if (onGround && gndValid)
            {
                _lastGroundHandleBySlot[player.Slot] = pawn.GroundEntity.Raw;
                continue;
            }

            if (!IsInsideGroundedRun(dp.GroundedRuns, replayTick))
                continue;

            var vel = pawn.AbsVelocity;
            if (vel != null && MathF.Abs(vel.Z) >= 25.0f)
                continue;

            var changed = false;
            if (!onGround)
            {
                pawn.Flags |= 1u;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_fFlags");
                changed = true;
            }
            if (!gndValid && _lastGroundHandleBySlot.TryGetValue(player.Slot, out var lastGndRaw) && lastGndRaw != 0xFFFFFFFFu)
            {
                pawn.GroundEntity.Raw = lastGndRaw;
                Utilities.SetStateChanged(pawn, "CBaseEntity", "m_hGroundEntity");
                changed = true;
            }
            if (changed)
                _falseAirborneGuards++;
        }
    }

    private void SyncPlayerWeaponAmmo(CCSPlayerController? ctrl, int? onlyDefIdx = null)
    {
        if (ctrl == null || !ctrl.IsValid || !ctrl.PawnIsAlive || _script == null)
            return;
        var ws = ctrl.PlayerPawn.Value?.WeaponServices;
        if (ws == null)
            return;

        var seen = new HashSet<uint>();
        void TrySync(CBasePlayerWeapon? w)
        {
            if (w == null || !w.IsValid || !seen.Add(w.EntityHandle.Raw))
                return;
            if (IsNonFirearmDesignerName(w.DesignerName ?? string.Empty))
                return;
            var defIdx = GetWeaponDefIndex(w);
            if (onlyDefIdx.HasValue && defIdx != onlyDefIdx.Value)
                return;
            if (_latestAmmo.TryGetValue((ctrl.SteamID, defIdx), out var ammo))
                ApplyWeaponCsgoAmmo(w, ammo.Clip1, ammo.Reserve);
            else
                ApplyWeaponCsgoAmmo(w, null, null);
        }

        TrySync(ws.ActiveWeapon.Value);
        foreach (var h in ws.MyWeapons)
            TrySync(h.Value);
    }

    private static int ConvertReserveBulletsToClips(int reserveBullets, int maxClip)
    {
        if (reserveBullets <= 0) return 0;
        if (maxClip <= 1) return reserveBullets;
        return Math.Max(1, reserveBullets / maxClip);
    }

    private static int ConvertMaxReserveBulletsToClips(int maxReserveBullets, int maxClip)
    {
        if (maxReserveBullets <= 0) return 0;
        if (maxClip <= 1) return maxReserveBullets;
        return Math.Max(1, (int)Math.Ceiling((double)maxReserveBullets / maxClip));
    }

    private void ApplyWeaponCsgoAmmo(CBasePlayerWeapon weapon, int? clip1, int? reserve)
    {
        var defIdx = GetWeaponDefIndex(weapon);
        var vdata = weapon.GetVData<CCSWeaponBaseVData>();
        var reserveAsClips = vdata?.ReserveAmmoAsClips ?? false;
        var maxClipForReserve = 0;

        if (_script?.WeaponAmmoSpecs != null &&
            _script.WeaponAmmoSpecs.TryGetValue(defIdx.ToString(), out var spec))
        {
            maxClipForReserve = spec.MaxClip;
            if (vdata != null)
            {
                var targetMaxReserve = reserveAsClips
                    ? ConvertMaxReserveBulletsToClips(spec.MaxReserve, spec.MaxClip)
                    : spec.MaxReserve;
                if (!_patchedVData.ContainsKey(defIdx))
                {
                    _patchedVData[defIdx] = (vdata, vdata.MaxClip1, vdata.DefaultClip1, vdata.PrimaryReserveAmmoMax);
                    Server.PrintToConsole($"[CSD AMMO] def={defIdx} asClips={reserveAsClips} maxClip={vdata.MaxClip1}->{spec.MaxClip} maxReserve={vdata.PrimaryReserveAmmoMax}->{targetMaxReserve}");
                }
                vdata.MaxClip1 = spec.MaxClip;
                vdata.DefaultClip1 = spec.MaxClip;
                vdata.PrimaryReserveAmmoMax = targetMaxReserve;
            }
        }
        else if (vdata != null)
        {
            maxClipForReserve = vdata.MaxClip1;
        }

        if (clip1.HasValue)
        {
            weapon.Clip1 = clip1.Value;
            Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_iClip1");
        }
        if (reserve.HasValue && weapon.ReserveAmmo.Length > 0)
        {
            var targetReserve = reserveAsClips
                ? ConvertReserveBulletsToClips(reserve.Value, maxClipForReserve)
                : reserve.Value;
            weapon.ReserveAmmo[0] = targetReserve;
            Utilities.SetStateChanged(weapon, "CBasePlayerWeapon", "m_pReserveAmmo");
        }
    }

    private static bool IsKnifeDesignerName(string? name)
        => !string.IsNullOrEmpty(name) &&
           (name.Contains("knife", StringComparison.OrdinalIgnoreCase) ||
            name.Contains("bayonet", StringComparison.OrdinalIgnoreCase));

    private static bool IsNonFirearmDesignerName(string name)
        => name.Contains("knife", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("bayonet", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("grenade", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("flashbang", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("molotov", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("decoy", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("c4", StringComparison.OrdinalIgnoreCase) ||
           name.Contains("taser", StringComparison.OrdinalIgnoreCase);

    private static int GetDesignerWeaponDefIndex(string? designerName)
        => (designerName ?? string.Empty).ToLowerInvariant() switch
        {
            "weapon_deagle" => 1,
            "weapon_elite" => 2,
            "weapon_fiveseven" => 3,
            "weapon_glock" => 4,
            "weapon_ak47" => 7,
            "weapon_aug" => 8,
            "weapon_awp" => 9,
            "weapon_famas" => 10,
            "weapon_g3sg1" => 11,
            "weapon_galilar" => 13,
            "weapon_m249" => 14,
            "weapon_m4a1" => 16,
            "weapon_mac10" => 17,
            "weapon_p90" => 19,
            "weapon_mp5sd" => 23,
            "weapon_ump45" => 24,
            "weapon_xm1014" => 25,
            "weapon_bizon" => 26,
            "weapon_mag7" => 27,
            "weapon_negev" => 28,
            "weapon_sawedoff" => 29,
            "weapon_tec9" => 30,
            "weapon_hkp2000" => 32,
            "weapon_mp7" => 33,
            "weapon_mp9" => 34,
            "weapon_nova" => 35,
            "weapon_p250" => 36,
            "weapon_scar20" => 38,
            "weapon_sg556" => 39,
            "weapon_ssg08" => 40,
            "weapon_m4a1_silencer" => 60,
            "weapon_usp_silencer" => 61,
            "weapon_cz75a" => 63,
            "weapon_revolver" => 64,
            _ => -1
        };

    private static int GetWeaponDefIndex(CBasePlayerWeapon weapon)
    {
        var attrDef = weapon.AttributeManager?.Item?.ItemDefinitionIndex ?? 0;
        if (attrDef > 0) return attrDef;
        return GetDesignerWeaponDefIndex(weapon.DesignerName);
    }

    private static Vector ToVec(float[] xyz)
        => new(xyz[0], xyz[1], xyz[2]);

    private static void SyncKillerRoundStats(CCSPlayerController killerCtrl, int expectedKills, int expectedHs, bool headshot)
    {
        if (!killerCtrl.IsValid)
            return;

        var ats = killerCtrl.ActionTrackingServices;
        if (ats != null)
        {
            if (ats.NumRoundKills < expectedKills) ats.NumRoundKills = expectedKills;
            if (ats.NumRoundKillsHeadshots < expectedHs) ats.NumRoundKillsHeadshots = expectedHs;
            var minDmg = expectedKills * 100.0f;
            if (ats.TotalRoundDamageDealt < minDmg) ats.TotalRoundDamageDealt = minDmg;
            if (ats.MatchStats.Kills < expectedKills) ats.MatchStats.Kills = expectedKills;
            if (ats.MatchStats.HeadShotKills < expectedHs) ats.MatchStats.HeadShotKills = expectedHs;
            Utilities.SetStateChanged(killerCtrl, "CCSPlayerController", "m_pActionTrackingServices");
        }

        var minScore = expectedKills * 2;
        if (killerCtrl.Score < minScore)
        {
            killerCtrl.Score = minScore;
            Utilities.SetStateChanged(killerCtrl, "CCSPlayerController", "m_iScore");
        }

        var expectedByte = (byte)Math.Min(byte.MaxValue, expectedKills);
        if (killerCtrl.KillCount < expectedByte)
        {
            killerCtrl.KillCount = expectedByte;
            Utilities.SetStateChanged(killerCtrl, "CCSPlayerController", "m_nKillCount");
        }

        var rq = killerCtrl.RecentKillQueue;
        if (rq.Length > 0 && expectedKills >= 1)
        {
            var qIdx = (killerCtrl.FirstKill + expectedKills - 1) % rq.Length;
            byte code = headshot ? (byte)2 : (byte)1;
            if (rq[qIdx] != code)
            {
                rq[qIdx] = code;
                Utilities.SetStateChanged(killerCtrl, "CCSPlayerController", "m_recentKillQueue");
            }
        }
    }

    private void SyncInitialPlayersEconomyAndArmor()
    {
        if (!_armed || _script == null || _script.Players.Count == 0)
            return;

        foreach (var dp in _script.Players)
        {
            var ctrl = FindPlayer(dp.SteamId, dp.Name);
            if (ctrl == null || !ctrl.IsValid) continue;

            if (ctrl.InGameMoneyServices is { } ms)
            {
                ms.Account = dp.StartAccount;
                Utilities.SetStateChanged(ctrl, "CCSPlayerController", "m_pInGameMoneyServices");
                _expectedAccountBySlot[ctrl.Slot] = dp.StartAccount;
            }

            if (ctrl.PlayerPawn.Value is { IsValid: true } pawn)
            {
                var hp = Math.Clamp(dp.StartHealth, 1, 100);
                var arm = Math.Clamp(dp.StartArmor, 0, 100);
                _expectedHealthBySlot[ctrl.Slot] = hp;
                _expectedArmorBySlot[ctrl.Slot] = arm;
                if (pawn.Health != hp)
                {
                    pawn.Health = hp;
                    Utilities.SetStateChanged(pawn, "CBaseEntity", "m_iHealth");
                }
                if (pawn.ArmorValue != arm)
                {
                    pawn.ArmorValue = arm;
                    Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_ArmorValue");
                }
                if (pawn.ItemServices != null)
                {
                    var itemSvc = pawn.ItemServices.As<CCSPlayer_ItemServices>();
                    if (itemSvc.HasHelmet != dp.HasHelmet)
                    {
                        itemSvc.HasHelmet = dp.HasHelmet;
                        Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_pItemServices");
                    }
                    if (itemSvc.HasDefuser != dp.HasDefuser)
                    {
                        itemSvc.HasDefuser = dp.HasDefuser;
                        Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_pItemServices");
                    }
                }
            }
        }
    }

    private static bool ShouldEmitBulletImpactFx(string? weapon)
    {
        var w = NormalizeKillWeapon(weapon).ToLowerInvariant();
        if (string.IsNullOrEmpty(w))
            return false;
        return w is not ("hegrenade" or "inferno" or "molotov" or "incgrenade" or "world");
    }

    private static bool IsHeavyImpactWeapon(string? weapon)
    {
        var w = NormalizeKillWeapon(weapon).ToLowerInvariant();
        return w is "awp" or "ssg08" or "deagle" or "revolver" or "nova" or "xm1014" or "mag7" or "sawedoff" or "scar20" or "g3sg1";
    }

    private void SpawnOneShotParticle(string effectName, Vector pos, QAngle ang, int dataCp = -1, Vector? dataCpValue = null)
    {
        try
        {
            var ps = Utilities.CreateEntityByName<CParticleSystem>("info_particle_system");
            if (ps == null || !ps.IsValid)
                return;
            ps.EffectName = effectName;
            ps.StartActive = true;
            if (dataCp >= 0 && dataCpValue != null)
            {
                ps.DataCP = dataCp;
                ps.DataCPValue.X = dataCpValue.X;
                ps.DataCPValue.Y = dataCpValue.Y;
                ps.DataCPValue.Z = dataCpValue.Z;
            }
            ps.Teleport(pos, ang, new Vector(0.0f, 0.0f, 0.0f));
            ps.DispatchSpawn();
            ps.AcceptInput("Start");
            _fxSpawned++;
            var entIdx = (int)ps.Index;
            var rawHandle = ps.EntityHandle.Raw;
            AddTimer(1.5f, () =>
            {
                var e = Utilities.GetEntityFromIndex<CParticleSystem>(entIdx);
                if (e != null && e.IsValid && e.EntityHandle.Raw == rawHandle)
                    e.Remove();
            });
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD FX WARN] particle={effectName} err={ex.Message}");
        }
    }

    private void SpawnNativeImpactFeedback(
        CCSPlayerPawn victimPawn,
        CCSPlayerPawn? attackerPawn,
        string? weapon,
        bool isHeadshot,
        bool isLethal,
        int hitgroup,
        bool spawnParticles,
        bool emitSound,
        int penetrated = 0)
    {
        try
        {
            if (!victimPawn.IsValid || victimPawn.AbsOrigin == null || !ShouldEmitBulletImpactFx(weapon))
                return;

            var itemSvc = victimPawn.ItemServices?.As<CCSPlayer_ItemServices>();
            var hasHelmet = itemSvc?.HasHelmet ?? false;
            var hasArmor = victimPawn.ArmorValue > 0;

            var origin = victimPawn.AbsOrigin;
            var rawViewZ = victimPawn.ViewOffset?.Z ?? 64.0f;
            var eyeZ = rawViewZ > 10.0f ? Math.Clamp(rawViewZ, 44.0f, 66.0f) : 64.0f;
            var zOff = (isHeadshot || hitgroup == 1)
                ? (eyeZ + 1.5f)
                : hitgroup switch
                {
                    3 => eyeZ * 0.56f,
                    6 or 7 => eyeZ * 0.28f,
                    _ => eyeZ * 0.72f
                };

            var ux = 1.0f;
            var uy = 0.0f;
            if (attackerPawn is { IsValid: true, AbsOrigin: not null })
            {
                var dx = attackerPawn.AbsOrigin.X - origin.X;
                var dy = attackerPawn.AbsOrigin.Y - origin.Y;
                var horiz = MathF.Sqrt(dx * dx + dy * dy);
                if (horiz > 1.0f)
                {
                    ux = dx / horiz;
                    uy = dy / horiz;
                }
            }

            var impactPos = new Vector(origin.X + ux * 6.0f, origin.Y + uy * 6.0f, origin.Z + zOff);
            var yaw = MathF.Atan2(uy, ux) * (180.0f / MathF.PI);
            var impactAng = new QAngle(0.0f, yaw, 0.0f);

            if (spawnParticles)
            {
                if (isHeadshot || hitgroup == 1)
                {
                    if (hasHelmet && hasArmor)
                    {
                        SpawnOneShotParticle(ParticleHelmetHeadshot, impactPos, impactAng);
                        SpawnOneShotParticle(ParticleBloodFriendly, impactPos, impactAng, dataCp: 3, dataCpValue: new Vector(1.0f, 1.0f, 1.0f));
                    }
                    else
                    {
                        SpawnOneShotParticle(ParticleBloodHighVisSpray, impactPos, impactAng);
                        SpawnOneShotParticle(ParticleBloodHeavy, impactPos, impactAng);
                    }
                }
                else if (isLethal || IsHeavyImpactWeapon(weapon))
                {
                    SpawnOneShotParticle(ParticleBloodHeavy, impactPos, impactAng);
                }
                else
                {
                    SpawnOneShotParticle(ParticleBloodBasic, impactPos, impactAng);
                }

                if (isLethal && penetrated > 0)
                {
                    var wallExitPos = new Vector(origin.X + ux * 18.0f, origin.Y + uy * 18.0f, origin.Z + zOff);
                    SpawnOneShotParticle(ParticleWallbangHeavy, wallExitPos, impactAng);
                }
            }

            if (emitSound)
            {
                string soundEvent;
                if (IsKnifeDesignerName(weapon))
                {
                    soundEvent = isLethal ? "Weapon_Knife.Stab" : "Weapon_Knife.Hit";
                }
                else if (isLethal)
                {
                    soundEvent = (isHeadshot, hasHelmet, hasArmor) switch
                    {
                        (true, true, _) => "Player.DeathHeadShotArmor.Onlooker",
                        (true, false, _) => "Player.DeathHeadShot.Onlooker",
                        (false, _, true) => "Player.DeathBodyArmor.Onlooker",
                        _ => "Player.DeathBody.Onlooker"
                    };
                }
                else
                {
                    soundEvent = (isHeadshot || hitgroup == 1, hasHelmet, hasArmor) switch
                    {
                        (true, true, _) => "Player.DamageHeadShotArmor.Onlooker",
                        (true, false, _) => "Player.DamageHeadShot.Onlooker",
                        (false, _, true) => "Player.DamageBodyArmor.Onlooker",
                        _ => "Player.DamageBody.Onlooker"
                    };
                }
                victimPawn.EmitSound(soundEvent);
                _sfxEmitted++;
            }
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD FX WARN] feedback err={ex.Message}");
        }
    }

    private void ApplyHealthChange(DirectorHurt hurt, int replayTick)
    {
        var victim = FindPlayer(hurt.VictimSteam64, null);
        if (!IsPawnAlive(victim))
            return;
        var victimPawn = victim!.PlayerPawn.Value;
        if (victimPawn == null || !victimPawn.IsValid)
            return;

        var hp = Math.Clamp(hurt.Health, 1, 100);
        var armor = Math.Clamp(hurt.Armor, 0, 100);
        _expectedHealthBySlot[victim.Slot] = hp;
        _expectedArmorBySlot[victim.Slot] = armor;

        var attacker = string.IsNullOrWhiteSpace(hurt.AttackerSteam64) ? null : FindPlayer(hurt.AttackerSteam64, null);

        if (hurt.DmgHealth > 0)
        {
            SpawnNativeImpactFeedback(
                victimPawn,
                attacker?.PlayerPawn.Value,
                hurt.Weapon,
                isHeadshot: hurt.Hitgroup == 1,
                isLethal: false,
                hitgroup: hurt.Hitgroup,
                spawnParticles: true,
                emitSound: true);
        }

        if (victimPawn.IsValid)
        {
            if (victimPawn.Health != hp)
            {
                victimPawn.Health = hp;
                Utilities.SetStateChanged(victimPawn, "CBaseEntity", "m_iHealth");
            }
            if (victimPawn.ArmorValue != armor)
            {
                victimPawn.ArmorValue = armor;
                Utilities.SetStateChanged(victimPawn, "CCSPlayerPawn", "m_ArmorValue");
            }
        }

        if (attacker is { IsValid: true } && attacker.ActionTrackingServices is { } ats && hurt.DmgHealth > 0)
        {
            ats.TotalRoundDamageDealt += hurt.DmgHealth;
            Utilities.SetStateChanged(attacker, "CCSPlayerController", "m_pActionTrackingServices");
        }

        try
        {
            var ev = new EventPlayerHurt(true);
            if (ev.Handle != IntPtr.Zero)
            {
                ev.Userid = victim;
                if (attacker is { IsValid: true })
                    ev.Attacker = attacker;
                ev.Health = hp;
                ev.Armor = armor;
                ev.Weapon = NormalizeKillWeapon(hurt.Weapon);
                ev.DmgHealth = Math.Max(0, hurt.DmgHealth);
                ev.DmgArmor = Math.Max(0, hurt.DmgArmor);
                ev.Hitgroup = hurt.Hitgroup;
                ev.FireEvent(false);
            }
        }
        catch { }

        _hurtsApplied++;
        _fallbackHurts++;
        Server.PrintToConsole($"[CSD HURT] tick={replayTick} method=director_fallback {attacker?.PlayerName ?? "world"} [{NormalizeKillWeapon(hurt.Weapon)}] -> {victim.PlayerName} hp={hp} arm={armor} hg={hurt.Hitgroup}");
    }

    private static int GetWeaponKillReward(string? weapon)
    {
        var w = NormalizeKillWeapon(weapon).ToLowerInvariant();
        return w switch
        {
            "awp" => 100,
            "nova" or "xm1014" or "mag7" or "sawedoff" => 900,
            "mac10" or "mp9" or "mp7" or "mp5sd" or "ump45" or "bizon" => 600,
            "taser" => 0,
            var k when k.Contains("knife") || k.Contains("bayonet") => 1500,
            _ => 300
        };
    }

    private (PendingKill Pending, CCSPlayerPawn? KillerPawn, CCSPlayerPawn? VictimPawn, int? KillerSlotForAcc) PreparePendingKill(
        DirectorKill kill,
        CCSPlayerController? killer,
        CCSPlayerController victim,
        bool isNativeHit)
    {
        var assister = string.IsNullOrWhiteSpace(kill.AssisterSteam64)
            ? null
            : FindPlayer(kill.AssisterSteam64, null);

        var victimPawn = victim.PlayerPawn.Value;
        CaptureAndFreezeDeathAngles(victim, victimPawn);
        var killerPawn = killer?.PlayerPawn.Value;
        var distanceMeters = 0.0f;
        if (victimPawn is { IsValid: true, AbsOrigin: not null } &&
            killerPawn is { IsValid: true, AbsOrigin: not null })
        {
            distanceMeters = Dist3(killerPawn.AbsOrigin, victimPawn.AbsOrigin) * 0.0254f;
        }

        var weaponItemId = string.Empty;
        var activeWeapon = killerPawn?.WeaponServices?.ActiveWeapon.Value;
        if (activeWeapon is { IsValid: true } && activeWeapon.AttributeManager?.Item is { } econItem && econItem.ItemID > 0)
        {
            weaponItemId = econItem.ItemID.ToString();
        }

        int? killerSlotForAcc = null;
        if (killer is { IsValid: true } && killer.InGameMoneyServices is { } preMs)
        {
            var baseAccount = _expectedAccountBySlot.TryGetValue(killer.Slot, out var curAcc) ? curAcc : preMs.Account;
            var targetAccount = Math.Min(16000, Math.Max(0, baseAccount + GetWeaponKillReward(kill.Weapon)));
            _expectedAccountBySlot[killer.Slot] = targetAccount;
            killerSlotForAcc = killer.Slot;
        }

        var pending = new PendingKill(kill, killer, assister, distanceMeters, weaponItemId, isNativeHit);
        return (pending, killerPawn, victimPawn, killerSlotForAcc);
    }

    private void ScheduleKillerAccountSync(int kSlot)
    {
        Server.NextFrame(() =>
        {
            var kCtrl = Utilities.GetPlayerFromSlot(kSlot);
            if (kCtrl is { IsValid: true } &&
                _expectedAccountBySlot.TryGetValue(kSlot, out var latestAcc) &&
                kCtrl.InGameMoneyServices is { } ms &&
                ms.Account != latestAcc)
            {
                ms.Account = latestAcc;
                Utilities.SetStateChanged(kCtrl, "CCSPlayerController", "m_pInGameMoneyServices");
            }
        });
    }

    private void TriggerKill(DirectorKill kill, int replayTick)
    {
        var victim = FindPlayer(kill.VictimSteam64, kill.VictimName);
        if (victim == null || !victim.IsValid)
        {
            Server.PrintToConsole($"[CSD WARN] victim not found at tick={replayTick}: {kill.VictimName} ({kill.VictimSteam64})");
            return;
        }
        if (!IsPawnAlive(victim))
        {
            Server.PrintToConsole($"[CSD WARN] victim already dead at tick={replayTick}: {victim.PlayerName}");
            return;
        }

        var killer = FindPlayer(kill.KillerSteam64, kill.KillerName);
        var (pending, killerPawn, victimPawn, killerSlotForAcc) = PreparePendingKill(kill, killer, victim, isNativeHit: false);
        _pendingKills[victim.Slot] = pending;

        if (victimPawn is { IsValid: true, AbsOrigin: not null } &&
            killerPawn is { IsValid: true, AbsOrigin: not null })
        {
            var dx = victimPawn.AbsOrigin.X - killerPawn.AbsOrigin.X;
            var dy = victimPawn.AbsOrigin.Y - killerPawn.AbsOrigin.Y;
            var horiz = MathF.Sqrt(dx * dx + dy * dy);
            if (horiz > 1.0f)
            {
                var ux = dx / horiz;
                var uy = dy / horiz;
                var nw = NormalizeKillWeapon(kill.Weapon).ToLowerInvariant();
                var knockSpeed = nw is "awp" or "ssg08" or "deagle" or "nova" or "xm1014" or "mag7" or "sawedoff" or "revolver"
                    ? 235.0f
                    : 140.0f;
                var vz = kill.Headshot ? 85.0f : 25.0f;
                victimPawn.Teleport(null, null, new Vector(ux * knockSpeed, uy * knockSpeed, vz));
            }
        }

        if (victimPawn is { IsValid: true })
        {
            SpawnNativeImpactFeedback(
                victimPawn,
                killerPawn,
                kill.Weapon,
                kill.Headshot,
                isLethal: true,
                hitgroup: kill.Headshot ? 1 : 2,
                spawnParticles: true,
                emitSound: true,
                penetrated: kill.Penetrated);
            victimPawn.KilledByHeadshot = kill.Headshot;
            victimPawn.RagdollDamageHeadshot = kill.Headshot;
            victimPawn.RagdollDamageWeaponName = NormalizeKillWeapon(kill.Weapon);
        }

        try
        {
            var lethalHurt = new EventPlayerHurt(true);
            if (lethalHurt.Handle != IntPtr.Zero)
            {
                lethalHurt.Userid = victim;
                if (killer is { IsValid: true })
                    lethalHurt.Attacker = killer;
                lethalHurt.Health = 0;
                lethalHurt.Armor = victimPawn?.ArmorValue ?? 0;
                lethalHurt.Weapon = NormalizeKillWeapon(kill.Weapon);
                lethalHurt.DmgHealth = 100;
                lethalHurt.DmgArmor = 0;
                lethalHurt.Hitgroup = kill.Headshot ? 1 : 2;
                lethalHurt.FireEvent(false);
            }
        }
        catch { }

        _lastKillAttributed = false;
        try
        {
            _allowLethalDamageSlot = victim.Slot;
            victim.CommitSuicide(false, true);
        }
        finally
        {
            _allowLethalDamageSlot = -1;
        }

        var method = _lastKillAttributed ? "director_fallback" : "suicide_fallback";
        if (_lastKillAttributed)
            _attributedKills++;
        if (victimPawn is { IsValid: true } && victimPawn.Health > 0 && victimPawn.LifeState == 0)
        {
            _pendingKills.Remove(victim.Slot);
            Server.PrintToConsole($"[CSD WARN] victim still alive after TriggerKill tick={replayTick}: {victim.PlayerName}");
        }
        else
        {
            SyncControllerDeadState(victim);
        }

        if (killerSlotForAcc.HasValue)
            ScheduleKillerAccountSync(killerSlotForAcc.Value);

        _killsFired++;
        _fallbackKills++;
        var rk = killer?.ActionTrackingServices?.NumRoundKills ?? -1;
        var hsRk = killer?.ActionTrackingServices?.NumRoundKillsHeadshots ?? -1;
        var kc = killer is { IsValid: true } ? killer.KillCount : (byte)0;
        var rqCsv = string.Empty;
        if (killer is { IsValid: true } && killer.RecentKillQueue.Length > 0)
        {
            var vals = new byte[killer.RecentKillQueue.Length];
            killer.RecentKillQueue.CopyTo(vals);
            rqCsv = string.Join(",", vals);
        }
        Server.PrintToConsole(
            $"[CSD KILL] tick={replayTick} method={method} {killer?.PlayerName ?? kill.KillerName ?? "?"} [{NormalizeKillWeapon(kill.Weapon)}] -> {victim.PlayerName} hs={kill.Headshot} pen={kill.Penetrated} ns={kill.Noscope} smk={kill.Thrusmoke} bld={kill.Attackerblind} air={kill.Attackerinair} af={kill.Assistedflash} rk={rk} hsRk={hsRk} kc={kc} rq={rqCsv}");
    }

    private static CCSPlayerController? FindPlayer(string? steam64, string? name)
    {
        var players = Utilities.GetPlayers();
        if (!string.IsNullOrWhiteSpace(steam64) && ulong.TryParse(steam64, out var targetSid))
        {
            foreach (var p in players)
            {
                if (p is { IsValid: true } && p.SteamID == targetSid)
                    return p;
            }
        }
        if (!string.IsNullOrWhiteSpace(name))
        {
            foreach (var p in players)
            {
                if (p is { IsValid: true } && string.Equals(p.PlayerName, name, StringComparison.OrdinalIgnoreCase))
                    return p;
            }
        }
        return null;
    }

    private void ApplyZoomChange(DirectorZoomChange zc)
    {
        var player = FindPlayer(zc.Steam64, null);
        if (!IsPawnAlive(player))
            return;
        var pawn = player!.PlayerPawn.Value;
        if (pawn == null || !pawn.IsValid)
            return;
        var activeWeapon = pawn.WeaponServices?.ActiveWeapon.Value;
        if (activeWeapon == null || !activeWeapon.IsValid)
            return;
        var dName = activeWeapon.DesignerName ?? string.Empty;
        if (!dName.Contains("awp", StringComparison.OrdinalIgnoreCase) &&
            !dName.Contains("ssg08", StringComparison.OrdinalIgnoreCase) &&
            !dName.Contains("scar20", StringComparison.OrdinalIgnoreCase) &&
            !dName.Contains("g3sg1", StringComparison.OrdinalIgnoreCase) &&
            !dName.Contains("aug", StringComparison.OrdinalIgnoreCase) &&
            !dName.Contains("sg556", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        try
        {
            var targetZoom = zc.IsScoped ? Math.Clamp(zc.ZoomLevel, 1, 2) : 0;
            var gun = activeWeapon.As<CCSWeaponBaseGun>();
            if (gun != null && gun.IsValid && gun.ZoomLevel != targetZoom)
            {
                gun.ZoomLevel = targetZoom;
                Utilities.SetStateChanged(gun, "CCSWeaponBaseGun", "m_zoomLevel");
            }
            if (pawn.IsScoped != zc.IsScoped)
            {
                pawn.IsScoped = zc.IsScoped;
                Utilities.SetStateChanged(pawn, "CCSPlayerPawn", "m_bIsScoped");
            }
        }
        catch { }
    }

    private void SpawnDroppedWeapon(DirectorDroppedWeapon dw, int replayTick)
    {
        if (string.IsNullOrWhiteSpace(dw.WeaponName) || dw.Pos.Length < 3)
            return;
        Server.PrintToConsole($"[CSD DROP SKIP] tick={replayTick} weapon={dw.WeaponName} pos=({dw.Pos[0]:F1},{dw.Pos[1]:F1},{dw.Pos[2]:F1}) (bare weapon DispatchSpawn disabled on CS2/CSS v1.0.381; death drops handled natively)");
    }

    private static string SanitizeCvarText(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return string.Empty;
        var clean = raw.Replace("\"", "").Replace(";", "").Replace("\r", " ").Replace("\n", " ").Trim();
        return clean.Length > 32 ? clean[..32].Trim() : clean;
    }

    private static void SyncTeamNames(string? teamCt, string? teamT)
    {
        var ct = SanitizeCvarText(teamCt);
        var t = SanitizeCvarText(teamT);
        if (!string.IsNullOrEmpty(ct))
            Server.ExecuteCommand($"mp_teamname_1 \"{ct}\"");
        if (!string.IsNullOrEmpty(t))
            Server.ExecuteCommand($"mp_teamname_2 \"{t}\"");
    }

    private static string NormalizeKillWeapon(string? weapon)
    {
        var w = (weapon ?? string.Empty).Trim();
        return w.StartsWith("weapon_", StringComparison.OrdinalIgnoreCase) ? w[7..] : w;
    }

    private static void SyncTeamScores(int scoreCt, int scoreT)
    {
        foreach (var team in Utilities.FindAllEntitiesByDesignerName<CCSTeam>("cs_team_manager"))
        {
            if (team == null || !team.IsValid) continue;
            int? targetScore = team.TeamNum == 3 ? scoreCt : (team.TeamNum == 2 ? scoreT : null);
            if (!targetScore.HasValue) continue;
            var target = targetScore.Value;
            team.Score = target;
            team.ScoreFirstHalf = target;
            team.ScoreSecondHalf = 0;
            team.ScoreOvertime = 0;
            Utilities.SetStateChanged(team, "CTeam", "m_iScore");
            Utilities.SetStateChanged(team, "CCSTeam", "m_scoreFirstHalf");
            Utilities.SetStateChanged(team, "CCSTeam", "m_scoreSecondHalf");
            Utilities.SetStateChanged(team, "CCSTeam", "m_scoreOvertime");
        }
    }

    private static void ApplyProtectionCvars()
    {
        Server.ExecuteCommand(
            "mp_maxrounds 99; mp_halftime 0; mp_autokick 0; mp_damage_scale_ct_head 1; mp_damage_scale_ct_body 1; mp_damage_scale_t_head 1; mp_damage_scale_t_body 1; mp_friendlyfire 0; ff_damage_reduction_bullets 0; ff_damage_reduction_grenade 0; ff_damage_reduction_other 0; mp_c4timer 40; molotov_throw_detonate_time 5");
    }

    private static void RestoreDamageCvars()
    {
        Server.ExecuteCommand(
            "mp_damage_scale_ct_head 1; mp_damage_scale_ct_body 1; mp_damage_scale_t_head 1; mp_damage_scale_t_body 1; ff_damage_reduction_bullets 0.33; ff_damage_reduction_grenade 0.85; ff_damage_reduction_other 0.33; molotov_throw_detonate_time 2");
    }

    private void ResetRoundTrackingState()
    {
        _postDoneGuard = false;
        _roundEndedServerTick = -1;
        _nextKillIdx = 0;
        _nextHurtIdx = 0;
        _nextAmmoIdx = 0;
        _nextZoomIdx = 0;
        _nextDropIdx = 0;
        _nextWeaponDropIdx = 0;
        _weaponDropsFired = 0;
        _nextFireActionIdx = 0;
        _fireCooldownClamps = 0;
        _falseAirborneGuards = 0;
        _killsFired = 0;
        _attributedKills = 0;
        _nativeKills = 0;
        _fallbackKills = 0;
        _hurtsApplied = 0;
        _nativeHurts = 0;
        _fallbackHurts = 0;
        _fxSpawned = 0;
        _sfxEmitted = 0;
        _smokesSnapped = 0;
        _smokesDurationAligned = 0;
        _droppedSpawns = 0;
        _projectilesTracked = 0;
        _projectileOriginSnaps = 0;
        _allowLethalDamageSlot = -1;
        _lastKillAttributed = false;
        _nativeBombPlanted = false;
        _nativeBombDefused = false;
        _pendingKills.Clear();
        _silentClipSlaySlots.Clear();
        _clipDeadBotsCleaned = false;
        _consumedKillIndices.Clear();
        _consumedHurtIndices.Clear();
        _pendingNativeHurts.Clear();
        _consumedFireActionIndices.Clear();
        _lastFireServerTickBySteamId.Clear();
        _lastZoomServerTickBySteamId.Clear();
        _lastGroundHandleBySlot.Clear();
        _slotBySteamId.Clear();
        _kinematicPhaseLocked = false;
        _kinematicTickOffset = 0;
        _kinematicTicksApplied = 0;
        _worldGroundHandle = 0xFFFFFFFFu;
        _matchedSmokes.Clear();
        _handledSmokeEntities.Clear();
        _matchedProjectiles.Clear();
        _handledProjectileEntities.Clear();
        _activeProjectiles.Clear();
        _trackedWeaponDropArcs.Clear();
        _pendingWeaponSwaps.Clear();
        _pendingGiveCosmeticPost.Clear();
        _appliedCosmeticPhase.Clear();
        _consumedPickupTick.Clear();
        _recentDroppedWeaponEntities.Clear();
        _nextWeaponPickupIdx = 0;
        _cosmeticOverridesApplied = 0;
        _weaponPickupsConsumed = 0;
        _holsteredSwapsApplied = 0;
        _holsteredDropsFired = 0;
        _groundWeaponsAligned = 0;
        _holsteredDropProtectActive.Clear();
        _savedAutoDeployForGive.Clear();
        _frozenDeathAnglesBySlot.Clear();
        _deathAngleSnapsPrevented = 0;
        RebuildGroundWeaponAlignStates();
        _roundKillsBySlot.Clear();
        _roundHsBySlot.Clear();
        _expectedHealthBySlot.Clear();
        _expectedArmorBySlot.Clear();
        _expectedAccountBySlot.Clear();
        _latestAmmo.Clear();
    }

    private void ResetState(bool restoreDamageCvars)
    {
        _armed = false;
        _active = false;
        ResetRoundTrackingState();
        if (restoreDamageCvars)
        {
            foreach (var entry in _patchedVData.Values)
            {
                entry.VData.MaxClip1 = entry.OrigMaxClip;
                entry.VData.DefaultClip1 = entry.OrigDefaultClip;
                entry.VData.PrimaryReserveAmmoMax = entry.OrigMaxReserve;
            }
            _patchedVData.Clear();
            RestoreDamageCvars();
        }
    }

    private sealed class ActiveProjectile
    {
        public ActiveProjectile(int entityIndex, uint rawHandle, DirectorProjectile script)
        {
            EntityIndex = entityIndex;
            RawHandle = rawHandle;
            Script = script;
        }

        public int EntityIndex { get; }
        public uint RawHandle { get; }
        public DirectorProjectile Script { get; }
        public bool CountedSmoke { get; set; }
        public bool AdjustedSmokeDuration { get; set; }
        public int SmokeBloomedServerTick { get; set; } = -1;
        public bool ReleasedMolotov { get; set; }
        public bool SnappedLanding { get; set; }
        public int StuckTicks { get; set; }
        public int LastOriginSnapTick { get; set; } = -999;
    }

    private readonly record struct PendingKill(DirectorKill Kill, CCSPlayerController? Killer, CCSPlayerController? Assister, float DistanceMeters, string WeaponItemId, bool IsNativeHit = false);

    private sealed class DirectorScript
    {
        public string Map { get; set; } = string.Empty;
        public string KinematicTrack { get; set; } = string.Empty;
        public int Round { get; set; }
        public int ScoreCt { get; set; }
        public int ScoreT { get; set; }
        public string TeamNameCt { get; set; } = string.Empty;
        public string TeamNameT { get; set; } = string.Empty;
        public string SmokeDurationMode { get; set; } = string.Empty;
        public bool MatchCsgoSmokeDuration { get; set; } = true;
        public int WindowStartTick { get; set; }
        public int WindowEndTick { get; set; }
        public int Step { get; set; } = 2;
        public bool IsClipped { get; set; }
        public bool BombAlreadyPlanted { get; set; }
        public List<string> AliveAtStartNames { get; set; } = new();
        public List<DirectorPlayer> Players { get; set; } = new();
        public List<DirectorKill> Kills { get; set; } = new();
        public List<DirectorHurt> HealthChanges { get; set; } = new();
        public List<DirectorBombEvent> BombEvents { get; set; } = new();
        public List<DirectorSmoke> Smokes { get; set; } = new();
        public List<DirectorZoomChange> ZoomChanges { get; set; } = new();
        public List<DirectorPlayerWeaponDrop> PlayerWeaponDrops { get; set; } = new();
        public List<DirectorWeaponPickup> WeaponPickups { get; set; } = new();
        public List<DirectorWeaponCosmeticEntry> WeaponCosmeticTimeline { get; set; } = new();
        public List<DirectorDroppedWeapon> DroppedWeapons { get; set; } = new();
        public List<DirectorGroundWeaponAlign> GroundWeaponAligns { get; set; } = new();
        public List<DirectorProjectile> Projectiles { get; set; } = new();
        public Dictionary<string, DirectorWeaponAmmoSpec> WeaponAmmoSpecs { get; set; } = new();
        public List<DirectorAmmoChange> AmmoChanges { get; set; } = new();
        public List<DirectorFireAction> FireActions { get; set; } = new();
    }

    private sealed class DirectorFireAction
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public string Kind { get; set; } = "fire";
        public string Weapon { get; set; } = string.Empty;
    }

    private sealed class DirectorZoomChange
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public int ZoomLevel { get; set; }
        public bool IsScoped { get; set; }
    }

    private sealed class DirectorPlayerWeaponDrop
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public int WeaponDefIndex { get; set; }
        public string DesignerName { get; set; } = string.Empty;
        public float EyePitch { get; set; }
        public float EyeYaw { get; set; }
        public float[]? InitVel { get; set; }
        public bool IsSameWeaponSwap { get; set; }
        public int SwapEquipTickIndex { get; set; } = -1;
        public float[]? SwapPickupPos { get; set; }
        public string? SwapPickupOriginalOwnerSteamId { get; set; }
        public string? SwapPickupItemId { get; set; }
        public bool IsHolstered { get; set; }
    }

    private sealed class DirectorGroundWeaponAlign
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public int ExpireTickIndex { get; set; }
        public int FirstTickIndex { get; set; }
        public int WeaponDefIndex { get; set; }
        public string DesignerName { get; set; } = string.Empty;
        public float[] Pos { get; set; } = Array.Empty<float>();
        public int PaintKit { get; set; }
        public string? OriginalOwnerSteamId { get; set; }
    }

    private sealed class GroundWeaponAlignState
    {
        public DirectorGroundWeaponAlign Align { get; init; } = null!;
        public ulong ExpectedOrigOwner { get; init; }
        public bool Done { get; set; }
    }

    private sealed class PendingWeaponSwap
    {
        public string Steam64 { get; set; } = string.Empty;
        public int WeaponDefIndex { get; set; }
        public string DesignerName { get; set; } = string.Empty;
        public int DroppedEntityIndex { get; set; }
        public int TargetTickIndex { get; set; }
        public float[]? PickupPos { get; set; }
        public ulong ExpectedItemId { get; set; }
        public ulong ExpectedOrigOwner { get; set; }
        public bool IsHolstered { get; set; }
    }

    private sealed class DirectorWeaponPickup
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public int WeaponDefIndex { get; set; }
        public string DesignerName { get; set; } = string.Empty;
        public float[]? Pos { get; set; }
        public string? OriginalOwnerSteamId { get; set; }
        public string? ItemId { get; set; }
    }

    private sealed class DirectorWeaponCosmeticEntry
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public int WeaponDefIndex { get; set; }
        public string DesignerName { get; set; } = string.Empty;
        public int PhaseIndex { get; set; }
        public bool IsStock { get; set; }
        public int PaintKit { get; set; }
        public int Seed { get; set; }
        public float Wear { get; set; }
        public int? Quality { get; set; }
        public int? StattrakCounter { get; set; }
        public string? OriginalOwnerSteamId { get; set; }
        public long? ItemAccountId { get; set; }
        public string? ItemId { get; set; }
        public string? CustomName { get; set; }
        public List<DirectorWeaponStickerEntry> Stickers { get; set; } = new();
        public float[]? PickupPos { get; set; }
    }

    private sealed class DirectorWeaponStickerEntry
    {
        public int Slot { get; set; }
        public int StickerId { get; set; }
        public float Wear { get; set; }
        public float OffsetX { get; set; }
        public float OffsetY { get; set; }
        public float? Scale { get; set; }
        public float? Rotation { get; set; }
    }

    private sealed class DirectorDroppedWeapon
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string WeaponName { get; set; } = string.Empty;
        public float[] Pos { get; set; } = [];
    }

    private sealed class DirectorPlayer
    {
        public string SteamId { get; set; } = string.Empty;
        public string Name { get; set; } = string.Empty;
        public string Side { get; set; } = string.Empty;
        public int StartAccount { get; set; } = 800;
        public int StartHealth { get; set; } = 100;
        public int StartArmor { get; set; }
        public bool HasHelmet { get; set; }
        public bool HasDefuser { get; set; }
        public List<int[]> GroundedRuns { get; set; } = new();
    }

    private sealed class DirectorHurt
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string? VictimSteam64 { get; set; }
        public string? AttackerSteam64 { get; set; }
        public int Health { get; set; }
        public int Armor { get; set; }
        public int DmgHealth { get; set; }
        public int DmgArmor { get; set; }
        public string Weapon { get; set; } = string.Empty;
        public int Hitgroup { get; set; }
        public float[]? VictimPostVel { get; set; }
    }

    private sealed class DirectorBombEvent
    {
        public string Kind { get; set; } = string.Empty;
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string? PlayerSteam64 { get; set; }
        public string? PlayerName { get; set; }
        public int Site { get; set; }
        public bool HasKit { get; set; }
        public float[]? Pos { get; set; }
    }

    private sealed class DirectorWeaponAmmoSpec
    {
        public int MaxClip { get; set; }
        public int MaxReserve { get; set; }
    }

    private sealed class DirectorAmmoChange
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string Steam64 { get; set; } = string.Empty;
        public int WeaponDefIndex { get; set; }
        public int Clip1 { get; set; }
        public int Reserve { get; set; }
    }

    private sealed class DirectorKill
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public string? KillerSteam64 { get; set; }
        public string? KillerName { get; set; }
        public string? VictimSteam64 { get; set; }
        public string? VictimName { get; set; }
        public string? AssisterSteam64 { get; set; }
        public string Weapon { get; set; } = string.Empty;
        public bool Headshot { get; set; }
        public bool Noscope { get; set; }
        public bool Thrusmoke { get; set; }
        public int Penetrated { get; set; }
        public bool Attackerblind { get; set; }
        public bool Attackerinair { get; set; }
        public bool Assistedflash { get; set; }
    }

    private sealed class DirectorSmoke
    {
        public int Tick { get; set; }
        public int TickIndex { get; set; }
        public float X { get; set; }
        public float Y { get; set; }
        public float Z { get; set; }
    }

    private sealed class DirectorProjectile
    {
        public int Id { get; set; }
        public string Kind { get; set; } = string.Empty;
        public string? ThrowerSteam64 { get; set; }
        public int SpawnTick { get; set; }
        public int SpawnTickIndex { get; set; }
        public int DetonateTick { get; set; }
        public int DetonateTickIndex { get; set; }
        public int? ExpireTickIndex { get; set; }
        public int? DurationShiftTicks { get; set; }
        public string? DurationReason { get; set; }
        public int Bounces { get; set; }
        public float[] InitPos { get; set; } = [];
        public float[] InitVel { get; set; } = [];
        public float[] DetonatePos { get; set; } = [];
        public List<float[]> Points { get; set; } = new();
    }

    private void OnProbeGroundCommand(CCSPlayerController? caller, CommandInfo command)
    {
        if (command.ArgCount < 3)
        {
            command.ReplyToCommand("[CSD PROBE ERR] usage: csd_probe_ground <req.json> <res.json>");
            return;
        }

        var rawReq = command.GetArg(1).Trim().Replace('/', Path.DirectorySeparatorChar);
        var rawRes = command.GetArg(2).Trim().Replace('/', Path.DirectorySeparatorChar);
        var reqPath = Path.IsPathRooted(rawReq) ? Path.GetFullPath(rawReq) : Path.GetFullPath(rawReq, Server.GameDirectory);
        var resPath = Path.IsPathRooted(rawRes) ? Path.GetFullPath(rawRes) : Path.GetFullPath(rawRes, Server.GameDirectory);

        if (!File.Exists(reqPath))
        {
            command.ReplyToCommand($"[CSD PROBE ERR] request file not found: {reqPath}");
            return;
        }

        try
        {
            var json = File.ReadAllText(reqPath);
            var parsed = JsonSerializer.Deserialize<GroundProbeRequest>(json, JsonOpts)
                ?? throw new InvalidDataException("ground probe request deserialized to null");
            var queries = parsed.Queries ?? new List<GroundProbeQuery>();
            if (queries.Count == 0)
            {
                var emptyResp = new GroundProbeResponse { Ok = true, Total = 0, Hit = 0, Fallback = 0, ElapsedMs = 0 };
                WriteProbeResponseAtomic(resPath, emptyResp);
                Server.PrintToConsole("[CSD PROBE DONE] total=0 hit=0 fallback=0 elapsedMs=0 meanAbsDelta=0.000 maxAbsDelta=0.000");
                return;
            }

            _probeSession = new GroundProbeSession(resPath, queries, Server.TickCount);
            command.ReplyToCommand($"[CSD PROBE START] queries={queries.Count}");
        }
        catch (Exception ex)
        {
            command.ReplyToCommand($"[CSD PROBE ERR] failed to start: {ex.Message}");
        }
    }

    private void TickGroundProbe()
    {
        var session = _probeSession;
        if (session == null) return;

        if (!session.FreezeWaitDone)
        {
            var rules = Utilities.FindAllEntitiesByDesignerName<CCSGameRulesProxy>("cs_gamerules").FirstOrDefault()?.GameRules;
            if (rules != null && rules.FreezePeriod && (Server.TickCount - session.StartServerTick) < 384)
                return;
            session.FreezeWaitDone = true;
            session.BotWaitStartTick = Server.TickCount;
        }

        if (!session.SlotsInitialized)
        {
            var slots = CollectProbeBots(out var ctSpawn, out var tSpawn);
            if (slots.Count == 0)
            {
                if ((Server.TickCount - session.BotWaitStartTick) < 128)
                    return;
                FinishProbeSession(session, ok: false, error: "no alive bots");
                return;
            }
            session.Slots = slots;
            session.CtSpawn = ctSpawn;
            session.TSpawn = tSpawn;
            session.SlotsInitialized = true;
            session.LastProgressTick = Server.TickCount;
            Server.PrintToConsole($"[CSD PROBE READY] bots={slots.Count} pending={session.Pending.Count}");
        }

        // 1. Evaluate all active bot slots
        foreach (var slot in session.Slots)
        {
            if (slot.Disabled || slot.ActiveQuery == null) continue;

            var ctrl = Utilities.GetPlayerFromSlot(slot.PlayerSlot);
            var pawn = ctrl?.PlayerPawn.Value;
            if (ctrl == null || !ctrl.IsValid || pawn == null || !pawn.IsValid || pawn.AbsOrigin == null || pawn.LifeState != 0)
            {
                session.Pending.Insert(0, slot.ActiveQuery);
                slot.ActiveQuery = null;
                slot.Disabled = true;
                continue;
            }

            var elapsed = Server.TickCount - slot.LaunchTick;
            if (elapsed < 1) continue;

            var pos = pawn.AbsOrigin;
            var vel = pawn.AbsVelocity;
            var onGround = (pawn.Flags & 1u) != 0;
            var q = slot.ActiveQuery;
            var xyDrift = Hypot2D(pos.X - slot.TargetX, pos.Y - slot.TargetY);

            if (MathF.Abs(pos.Z - slot.StartZ) > 0.05f)
                session.AnyBotMovedVertically = true;

            // Stuck at StartZ: retry pass 0..10 (XY wall-nudges 2..9 before moderate vertical retry 10)
            if (!slot.RefinedOnRamp && elapsed >= 2 && MathF.Abs(pos.Z - slot.StartZ) < 0.05f)
            {
                if (slot.Pass < 10)
                {
                    slot.Pass++;
                    LaunchProbeSlot(pawn, slot, q, slot.Pass);
                    continue;
                }
                RecordProbeFallback(session, q, xyDrift, slot.Pass);
                slot.ActiveQuery = null;
                continue;
            }

            // Fell far below expected floor
            if (pos.Z < q.RefZ - 56.0f)
            {
                RecordProbeFallback(session, q, xyDrift, slot.Pass);
                slot.ActiveQuery = null;
                continue;
            }

            var minZBound = slot.Pass <= 1 ? (q.RefZ - 48.0f) : (q.RefZ - 24.0f);
            var maxZBound = slot.Pass <= 1 ? (q.RefZ + 16.0f) : (slot.Pass <= 9 ? (q.RefZ + 12.0f) : (q.RefZ + 22.0f));

            // Accept on-ground landing immediately (without waiting for vel.Z == 0 on ramps)
            if (onGround && pos.Z < slot.StartZ - 0.05f)
            {
                if (xyDrift <= 2.5f || (slot.RefinedOnRamp && xyDrift <= 6.0f))
                {
                    if (pos.Z >= minZBound && pos.Z <= maxZBound)
                    {
                        RecordProbeHit(session, q, pos.Z, xyDrift, slot.Pass);
                    }
                    else if (slot.Pass < 10)
                    {
                        slot.Pass++;
                        LaunchProbeSlot(pawn, slot, q, slot.Pass);
                        continue;
                    }
                    else
                    {
                        RecordProbeFallback(session, q, xyDrift, slot.Pass);
                    }
                    slot.ActiveQuery = null;
                    continue;
                }
                if (!slot.RefinedOnRamp && xyDrift <= 12.0f)
                {
                    var refineStartZ = pos.Z + 2.0f;
                    pawn.MoveType = MoveType_t.MOVETYPE_WALK;
                    pawn.ActualMoveType = MoveType_t.MOVETYPE_WALK;
                    Utilities.SetStateChanged(pawn, "CBaseEntity", "m_MoveType");
                    pawn.Flags &= ~1u;
                    Utilities.SetStateChanged(pawn, "CBaseEntity", "m_fFlags");
                    pawn.Teleport(new Vector(slot.TargetX, slot.TargetY, refineStartZ), new QAngle(0f, 0f, 0f), new Vector(0f, 0f, -256.0f));
                    slot.RefinedOnRamp = true;
                    slot.StartZ = refineStartZ;
                    slot.LastZ = refineStartZ;
                    slot.LaunchTick = Server.TickCount;
                    continue;
                }
                RecordProbeFallback(session, q, xyDrift, slot.Pass);
                slot.ActiveQuery = null;
                continue;
            }

            // Static settle fallback when FL_ONGROUND bit did not set promptly
            var deltaPrevZ = MathF.Abs(pos.Z - slot.LastZ);
            var settledFallback = pos.Z < slot.StartZ - 0.05f &&
                                  elapsed >= 4 &&
                                  deltaPrevZ < 0.01f &&
                                  MathF.Abs(vel.Z) < 0.5f;
            if (settledFallback)
            {
                var valid = xyDrift <= 8.0f && pos.Z >= minZBound && pos.Z <= maxZBound;
                if (valid)
                {
                    RecordProbeHit(session, q, pos.Z, xyDrift, slot.Pass);
                }
                else if (slot.Pass < 10)
                {
                    slot.Pass++;
                    LaunchProbeSlot(pawn, slot, q, slot.Pass);
                    continue;
                }
                else
                {
                    RecordProbeFallback(session, q, xyDrift, slot.Pass);
                }
                slot.ActiveQuery = null;
                continue;
            }

            // Timed out
            if (elapsed >= 9)
            {
                RecordProbeFallback(session, q, xyDrift, slot.Pass);
                slot.ActiveQuery = null;
                continue;
            }

            slot.LastZ = pos.Z;
        }

        // 2. Auto-detect bot_zombie vertical freeze after 8 ticks on the first wave
        if (!session.AnyBotMovedVertically && !session.DisabledBotZombie &&
            session.FirstWaveLaunchTick >= 0 && (Server.TickCount - session.FirstWaveLaunchTick) >= 8)
        {
            Server.PrintToConsole("[CSD PROBE] bot_zombie froze vertical physics; switching to bot_zombie 0");
            Server.ExecuteCommand("bot_zombie 0; bot_dont_shoot 1; bot_chatter off");
            session.DisabledBotZombie = true;
            session.FirstWaveLaunchTick = -1;
            for (var s = session.Slots.Count - 1; s >= 0; s--)
            {
                var sl = session.Slots[s];
                if (sl.ActiveQuery != null)
                {
                    session.Pending.Insert(0, sl.ActiveQuery);
                    sl.ActiveQuery = null;
                    sl.Pass = 0;
                }
            }
            return;
        }

        // 3. Assign free bots to spatially separated (>= 96u XY) queries
        var scanLimit = Math.Min(96, session.Pending.Count);
        foreach (var slot in session.Slots)
        {
            if (slot.Disabled || slot.ActiveQuery != null || session.Pending.Count == 0)
                continue;

            var pickedIdx = -1;
            var limit = Math.Min(scanLimit, session.Pending.Count);
            for (var i = 0; i < limit; i++)
            {
                var cand = session.Pending[i];
                var tooClose = false;
                foreach (var other in session.Slots)
                {
                    if (other.ActiveQuery == null) continue;
                    if (Hypot2D(cand.X - other.ActiveQuery.X, cand.Y - other.ActiveQuery.Y) < 96.0f)
                    {
                        tooClose = true;
                        break;
                    }
                }
                if (!tooClose)
                {
                    pickedIdx = i;
                    break;
                }
            }

            if (pickedIdx < 0)
                continue;

            var query = session.Pending[pickedIdx];
            session.Pending.RemoveAt(pickedIdx);

            var ctrl = Utilities.GetPlayerFromSlot(slot.PlayerSlot);
            var pawn = ctrl?.PlayerPawn.Value;
            if (ctrl == null || !ctrl.IsValid || pawn == null || !pawn.IsValid || pawn.LifeState != 0)
            {
                session.Pending.Insert(0, query);
                slot.Disabled = true;
                continue;
            }

            // Park any nearby idle bot before dropping onto query
            ParkIdleBotsNearTarget(session, slot, query.X, query.Y);

            slot.ActiveQuery = query;
            slot.Pass = 0;
            LaunchProbeSlot(pawn, slot, query, pass: 0);
            if (session.FirstWaveLaunchTick < 0)
                session.FirstWaveLaunchTick = Server.TickCount;
        }

        var activeCount = 0;
        var usableBots = 0;
        foreach (var slot in session.Slots)
        {
            if (!slot.Disabled) usableBots++;
            if (slot.ActiveQuery != null) activeCount++;
        }

        if (usableBots == 0 && session.Pending.Count > 0)
        {
            foreach (var q in session.Pending)
                RecordProbeFallback(session, q, 0f, 0);
            session.Pending.Clear();
        }

        if ((Server.TickCount - session.LastProgressTick) >= 64)
        {
            session.LastProgressTick = Server.TickCount;
            Server.PrintToConsole($"[CSD PROBE] done={session.Results.Count}/{session.Total} hit={session.HitCount} active={activeCount}");
        }

        if (session.Pending.Count == 0 && activeCount == 0)
        {
            foreach (var slot in session.Slots)
            {
                var ctrl = Utilities.GetPlayerFromSlot(slot.PlayerSlot);
                var pawn = ctrl?.PlayerPawn.Value;
                if (ctrl != null && ctrl.IsValid && pawn != null && pawn.IsValid && pawn.LifeState == 0)
                {
                    pawn.Teleport(slot.SpawnPos, new QAngle(0f, 0f, 0f), new Vector(0f, 0f, 0f));
                }
            }
            FinishProbeSession(session, ok: true, error: null);
        }
    }

    private static List<BotProbeSlot> CollectProbeBots(out Vector ctSpawn, out Vector tSpawn)
    {
        var slots = new List<BotProbeSlot>();
        Vector? ctPos = null;
        Vector? tPos = null;
        foreach (var p in Utilities.GetPlayers())
        {
            if (p == null || !p.IsValid || !p.IsBot) continue;
            if (p.TeamNum != 2 && p.TeamNum != 3) continue;
            var pawn = p.PlayerPawn.Value;
            if (pawn == null || !pawn.IsValid || pawn.LifeState != 0 || pawn.Health <= 0 || pawn.AbsOrigin == null) continue;
            var spawnCopy = new Vector(pawn.AbsOrigin.X, pawn.AbsOrigin.Y, pawn.AbsOrigin.Z);
            if (p.TeamNum == 3 && ctPos == null) ctPos = spawnCopy;
            if (p.TeamNum == 2 && tPos == null) tPos = spawnCopy;
            slots.Add(new BotProbeSlot(p.Slot, spawnCopy));
        }
        ctSpawn = ctPos ?? tPos ?? new Vector(0f, 0f, 0f);
        tSpawn = tPos ?? ctPos ?? new Vector(0f, 0f, 0f);
        return slots;
    }

    private static void LaunchProbeSlot(CCSPlayerPawn pawn, BotProbeSlot slot, GroundProbeQuery q, int pass)
    {
        var (targetX, targetY) = pass switch
        {
            2 => (q.X + 4.0f, q.Y),
            3 => (q.X - 4.0f, q.Y),
            4 => (q.X, q.Y + 4.0f),
            5 => (q.X, q.Y - 4.0f),
            6 => (q.X + 8.0f, q.Y),
            7 => (q.X - 8.0f, q.Y),
            8 => (q.X, q.Y + 8.0f),
            9 => (q.X, q.Y - 8.0f),
            _ => (q.X, q.Y)
        };
        var startZ = pass switch
        {
            0 => q.Crouched ? (q.RefZ + 10.0f) : (q.RefZ + 16.0f),
            1 => q.RefZ + 4.0f,
            <= 5 => q.RefZ + 12.0f,
            <= 9 => q.RefZ + 14.0f,
            _ => q.RefZ + 26.0f
        };
        var dropVelZ = pass switch
        {
            1 => -480.0f,
            10 => -800.0f,
            _ => -640.0f
        };

        pawn.MoveType = MoveType_t.MOVETYPE_WALK;
        pawn.ActualMoveType = MoveType_t.MOVETYPE_WALK;
        Utilities.SetStateChanged(pawn, "CBaseEntity", "m_MoveType");
        pawn.Flags &= ~1u;
        Utilities.SetStateChanged(pawn, "CBaseEntity", "m_fFlags");
        pawn.Teleport(new Vector(targetX, targetY, startZ), new QAngle(0f, 0f, 0f), new Vector(0f, 0f, dropVelZ));

        slot.TargetX = targetX;
        slot.TargetY = targetY;
        slot.RefinedOnRamp = false;
        slot.StartZ = startZ;
        slot.LastZ = startZ;
        slot.LaunchTick = Server.TickCount;
    }

    private static void ParkIdleBotsNearTarget(GroundProbeSession session, BotProbeSlot assigningSlot, float targetX, float targetY)
    {
        foreach (var idle in session.Slots)
        {
            if (idle == assigningSlot || idle.Disabled || idle.ActiveQuery != null) continue;
            var ctrl = Utilities.GetPlayerFromSlot(idle.PlayerSlot);
            var pawn = ctrl?.PlayerPawn.Value;
            if (ctrl == null || !ctrl.IsValid || pawn == null || !pawn.IsValid || pawn.AbsOrigin == null || pawn.LifeState != 0) continue;
            var cur = pawn.AbsOrigin;
            if (Hypot2D(cur.X - targetX, cur.Y - targetY) >= 96.0f) continue;

            var parkPos = PickFarthestSpawn(session, targetX, targetY);
            pawn.Teleport(parkPos, null, new Vector(0f, 0f, 0f));
        }
    }

    private static float Hypot2D(float dx, float dy) => MathF.Sqrt((dx * dx) + (dy * dy));

    private static Vector PickFarthestSpawn(GroundProbeSession session, float newTargetX, float newTargetY)
    {
        float MinDistToActive(Vector cand)
        {
            var minD = Hypot2D(cand.X - newTargetX, cand.Y - newTargetY);
            foreach (var sl in session.Slots)
            {
                if (sl.ActiveQuery == null) continue;
                var d = Hypot2D(cand.X - sl.ActiveQuery.X, cand.Y - sl.ActiveQuery.Y);
                if (d < minD) minD = d;
            }
            return minD;
        }
        return MinDistToActive(session.CtSpawn) >= MinDistToActive(session.TSpawn)
            ? session.CtSpawn
            : session.TSpawn;
    }

    private static void RecordProbeHit(GroundProbeSession session, GroundProbeQuery q, float hitZ, float xyDrift, int pass)
    {
        var rz = MathF.Round(hitZ, 3);
        var rdelta = MathF.Round(hitZ - q.RefZ, 3);
        session.Results[q.Key] = new GroundProbeResult
        {
            Hit = true,
            Z = rz,
            Delta = rdelta,
            XyDrift = MathF.Round(xyDrift, 2),
            Pass = pass
        };
        session.HitCount++;
        var absD = MathF.Abs(rdelta);
        session.SumAbsDelta += absD;
        if (absD > session.MaxAbsDelta) session.MaxAbsDelta = absD;
    }

    private static void RecordProbeFallback(GroundProbeSession session, GroundProbeQuery q, float xyDrift, int pass)
    {
        session.Results[q.Key] = new GroundProbeResult
        {
            Hit = false,
            Z = MathF.Round(q.RefZ, 3),
            Delta = 0f,
            XyDrift = MathF.Round(xyDrift, 2),
            Pass = pass
        };
        session.FallbackCount++;
    }

    private void FinishProbeSession(GroundProbeSession session, bool ok, string? error)
    {
        var elapsedMs = (long)Math.Max(0.0, (DateTime.UtcNow - session.StartUtc).TotalMilliseconds);
        var resp = new GroundProbeResponse
        {
            Ok = ok,
            Total = session.Total,
            Hit = session.HitCount,
            Fallback = session.FallbackCount,
            ElapsedMs = elapsedMs,
            Results = session.Results
        };
        try
        {
            WriteProbeResponseAtomic(session.ResPath, resp);
        }
        catch (Exception ex)
        {
            Server.PrintToConsole($"[CSD PROBE ERR] failed writing response: {ex.Message}");
            _probeSession = null;
            return;
        }

        if (!ok)
        {
            Server.PrintToConsole($"[CSD PROBE ERR] {error ?? "failed"} total={session.Total} hit={session.HitCount} fallback={session.FallbackCount}");
        }
        else
        {
            var meanAbs = session.HitCount > 0 ? (session.SumAbsDelta / session.HitCount) : 0f;
            Server.PrintToConsole($"[CSD PROBE DONE] total={session.Total} hit={session.HitCount} fallback={session.FallbackCount} elapsedMs={elapsedMs} meanAbsDelta={meanAbs:F3} maxAbsDelta={session.MaxAbsDelta:F3}");
        }
        _probeSession = null;
    }

    private static void WriteProbeResponseAtomic(string resPath, GroundProbeResponse resp)
    {
        var dir = Path.GetDirectoryName(resPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);
        var json = JsonSerializer.Serialize(resp, new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase
        });
        var tmp = resPath + ".tmp";
        File.WriteAllText(tmp, json);
        File.Move(tmp, resPath, overwrite: true);
    }

    private sealed class BotProbeSlot
    {
        public BotProbeSlot(int playerSlot, Vector spawnPos)
        {
            PlayerSlot = playerSlot;
            SpawnPos = spawnPos;
        }
        public int PlayerSlot { get; }
        public Vector SpawnPos { get; }
        public bool Disabled { get; set; }
        public GroundProbeQuery? ActiveQuery { get; set; }
        public int Pass { get; set; }
        public int LaunchTick { get; set; }
        public float TargetX { get; set; }
        public float TargetY { get; set; }
        public bool RefinedOnRamp { get; set; }
        public float StartZ { get; set; }
        public float LastZ { get; set; }
    }

    private sealed class GroundProbeSession
    {
        public GroundProbeSession(string resPath, List<GroundProbeQuery> queries, int startServerTick)
        {
            ResPath = resPath;
            Pending = new List<GroundProbeQuery>(queries);
            Total = queries.Count;
            StartServerTick = startServerTick;
            StartUtc = DateTime.UtcNow;
        }
        public string ResPath { get; }
        public List<GroundProbeQuery> Pending { get; }
        public int Total { get; }
        public int StartServerTick { get; }
        public DateTime StartUtc { get; }
        public bool FreezeWaitDone { get; set; }
        public int BotWaitStartTick { get; set; }
        public bool SlotsInitialized { get; set; }
        public List<BotProbeSlot> Slots { get; set; } = new();
        public Vector CtSpawn { get; set; } = new(0f, 0f, 0f);
        public Vector TSpawn { get; set; } = new(0f, 0f, 0f);
        public bool AnyBotMovedVertically { get; set; }
        public bool DisabledBotZombie { get; set; }
        public int FirstWaveLaunchTick { get; set; } = -1;
        public int LastProgressTick { get; set; }
        public int HitCount { get; set; }
        public int FallbackCount { get; set; }
        public double SumAbsDelta { get; set; }
        public float MaxAbsDelta { get; set; }
        public Dictionary<string, GroundProbeResult> Results { get; } = new();
    }

    private sealed class GroundProbeRequest
    {
        public List<GroundProbeQuery> Queries { get; set; } = new();
    }

    private sealed class GroundProbeQuery
    {
        public string Key { get; set; } = string.Empty;
        public float X { get; set; }
        public float Y { get; set; }
        public float RefZ { get; set; }
        public bool Crouched { get; set; }
    }

    private sealed class GroundProbeResponse
    {
        public bool Ok { get; set; }
        public int Total { get; set; }
        public int Hit { get; set; }
        public int Fallback { get; set; }
        public long ElapsedMs { get; set; }
        public Dictionary<string, GroundProbeResult> Results { get; set; } = new();
    }

    private sealed class GroundProbeResult
    {
        public bool Hit { get; set; }
        public float Z { get; set; }
        public float Delta { get; set; }
        public float XyDrift { get; set; }
        public int Pass { get; set; }
    }

    private readonly record struct KinematicSample(
        float X, float Y, float Z,
        float Vx, float Vy, float Vz,
        float DuckAmount, byte FlagsByte)
    {
        public bool OnGround => (FlagsByte & 1) != 0;
        public bool Ducked => (FlagsByte & 2) != 0;
        public bool Ducking => (FlagsByte & 4) != 0;
        public bool IsLadder => (FlagsByte & 8) != 0;
        public bool IsAlive => (FlagsByte & 16) != 0;
    }

    private sealed class KinematicPlayerTrack
    {
        public KinematicPlayerTrack(ulong steamId, string steamIdStr, string nameHint, int firstTick, KinematicSample[] samples)
        {
            SteamId = steamId;
            SteamIdStr = steamIdStr;
            NameHint = nameHint;
            FirstTick = firstTick;
            Samples = samples;
        }
        public ulong SteamId { get; }
        public string SteamIdStr { get; }
        public string NameHint { get; }
        public int FirstTick { get; }
        public KinematicSample[] Samples { get; }

        public bool TryGetSample(int tickIndex, out KinematicSample sample)
        {
            var idx = tickIndex - FirstTick;
            if ((uint)idx < (uint)Samples.Length)
            {
                sample = Samples[idx];
                return true;
            }
            sample = default;
            return false;
        }
    }

    private sealed class KinematicTrackData
    {
        public KinematicTrackData(int tickCount, List<KinematicPlayerTrack> players)
        {
            TickCount = tickCount;
            Players = players;
        }
        public int TickCount { get; }
        public List<KinematicPlayerTrack> Players { get; }
    }
}

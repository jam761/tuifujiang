-- SPDX-License-Identifier: GPL-3.0-or-later

-- 《22血战·推副将》模式专属三维胜率统计与未来 AI 跑局双桶持久化模块
local tfj_stats = {}

tfj_stats.HUMAN_BUCKET = "tfj_stats_human_v1"
tfj_stats.AISIM_BUCKET = "tfj_stats_aisim_v1"
tfj_stats.SCHEMA_VERSION = 1

--- 判断当前运行环境是否为官方默认统计服务器（果酱的3v3血战服）
--- 说明：FreeKill 服务端在沙箱化之前已将 freekill.server.config.json 读取至全局 ServerConfig；
--- 任何服主也可通过 ServerConfig.tfjEnableStats = true/false 显式覆盖默认行为。
---@return boolean
function tfj_stats.isHomeServer()
  local cfg = rawget(_G, "ServerConfig")
  if type(cfg) ~= "table" then
    return false
  end
  if type(cfg.tfjEnableStats) == "boolean" then
    return cfg.tfjEnableStats
  end
  local desc = type(cfg.description) == "string" and cfg.description or ""
  local motd = type(cfg.motd) == "string" and cfg.motd or ""
  local combined = desc .. "\n" .. motd
  if string.find(combined, "果酱的3v3血战", 1, true) or string.find(combined, "206755775", 1, true) then
    return true
  end
  return false
end

--- 判断本局是否允许写入胜率统计数据（开源友好：第三方服务器默认关闭，绝不写入无关数据）
---@param room Room?
---@param isAiSim? boolean
---@return boolean
function tfj_stats.isStatsEnabled(room, isAiSim)
  if isAiSim == true then
    return true
  end
  local policy = room and room:getSettings("tfjStatsPolicy") or "tfj_stats_auto"
  if policy == "tfj_stats_on" then
    return true
  elseif policy == "tfj_stats_off" then
    return false
  end
  return tfj_stats.isHomeServer()
end

--- 判断当前运行环境是否支持无警告的 GlobalSaveState 持久化
--- 特别说明：单机内置非 freekill-asio 服务端中 room.room 存在但无 getGlobalSaveState，
--- 若直接调用会触发引擎 qWarning，此处预先拦截并静默返回 false。
---@param room Room?
---@return boolean
function tfj_stats.canPersist(room)
  if not room then
    return false
  end
  if type(room.getGlobalSaveState) ~= "function" or type(room.saveGlobalState) ~= "function" then
    return false
  end
  if room.room ~= nil then
    if type(room.room.getGlobalSaveState) ~= "function" or type(room.room.saveGlobalState) ~= "function" then
      return false
    end
  end
  return true
end

local function ensurePoolTable(pools, key)
  if type(pools[key]) ~= "table" then
    pools[key] = {}
  end
  local p = pools[key]
  p.matches = tonumber(p.matches) or 0
  p.cool_wins = tonumber(p.cool_wins) or 0
  p.warm_wins = tonumber(p.warm_wins) or 0
  if type(p.generals) ~= "table" then
    p.generals = {}
  end
end

--- 规范化统计桶 JSON Schema
---@param raw any
---@return table
function tfj_stats.ensureBucketSchema(raw)
  local state = (type(raw) == "table") and raw or {}
  state.schema_version = tfj_stats.SCHEMA_VERSION
  state.updated_at = tonumber(state.updated_at) or os.time()
  if type(state.pools) ~= "table" then
    state.pools = {}
  end
  ensurePoolTable(state.pools, "official")
  ensurePoolTable(state.pools, "free")
  return state
end

local function ensureEntry(entries, gname)
  if type(entries[gname]) ~= "table" then
    entries[gname] = {
      appear = true,
      kept_main = false,
      pushed_deputy = false,
      main_debut = false,
      main_debut_team = nil,
      deputy_bind = false,
      deputy_team = nil,
    }
  end
  return entries[gname]
end

--- 开局抽完传牌池后初始化本局统计跟踪器
---@param room Room
---@param drawnGenerals string[]
function tfj_stats.initMatch(room, drawnGenerals)
  if not room then return end
  room:setTag("tfj_stats_recorded", false)
  local startTs = (type(room._mock_now) == "number") and room._mock_now or os.time()
  room:setTag("tfj_match_start_ts", startTs)

  local entries = {}
  for _, gn in ipairs(drawnGenerals or {}) do
    if type(gn) == "string" and gn ~= "" then
      ensureEntry(entries, gn)
    end
  end
  room:setTag("tfj_match_stats", { entries = entries })
end

--- 选将结束（合并共享池前）记录每位玩家的自留主将、首发主将、备选与获派副将
---@param room Room
---@param records table[] @ { team = "cool"|"warm", first_main = string, reserves = string[], deputy = string }
function tfj_stats.recordInitialSelections(room, records)
  if not room or type(records) ~= "table" then return end
  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" or type(tracker.entries) ~= "table" then
    tracker = { entries = {} }
  end
  local entries = tracker.entries

  for _, rec in ipairs(records) do
    local team = rec.team
    if type(rec.first_main) == "string" and rec.first_main ~= "" then
      local e = ensureEntry(entries, rec.first_main)
      e.kept_main = true
      e.main_debut = true
      e.main_debut_team = team
    end
    for _, rg in ipairs(rec.reserves or {}) do
      if type(rg) == "string" and rg ~= "" then
        local e = ensureEntry(entries, rg)
        e.kept_main = true
      end
    end
    if type(rec.deputy) == "string" and rec.deputy ~= "" then
      local e = ensureEntry(entries, rec.deputy)
      e.pushed_deputy = true
      e.deputy_bind = true
      e.deputy_team = team
    end
  end

  room:setTag("tfj_match_stats", tracker)
end

--- 阵亡换将新主将实际登场时登记 main_debut（未登场的备选将不计入登场胜率）
---@param room Room
---@param team "cool"|"warm"
---@param generalName string
function tfj_stats.recordMainDebut(room, team, generalName)
  if not room or type(generalName) ~= "string" or generalName == "" then return end
  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" or type(tracker.entries) ~= "table" then
    tracker = { entries = {} }
  end
  local e = ensureEntry(tracker.entries, generalName)
  e.main_debut = true
  e.main_debut_team = team
  room:setTag("tfj_match_stats", tracker)
end

local function ensureGeneralCounters(generalsMap, gname)
  if type(generalsMap[gname]) ~= "table" then
    generalsMap[gname] = {
      appear = 0,
      kept_main = 0,
      pushed_deputy = 0,
      main_debut = 0,
      main_win = 0,
      deputy_bind = 0,
      deputy_win = 0,
    }
  end
  local g = generalsMap[gname]
  g.appear = tonumber(g.appear) or 0
  g.kept_main = tonumber(g.kept_main) or 0
  g.pushed_deputy = tonumber(g.pushed_deputy) or 0
  g.main_debut = tonumber(g.main_debut) or 0
  g.main_win = tonumber(g.main_win) or 0
  g.deputy_bind = tonumber(g.deputy_bind) or 0
  g.deputy_win = tonumber(g.deputy_win) or 0
  return g
end

--- 对局结束时执行准入判定并将统计数据增量累加至对应桶
---@param room Room
---@param winPlayers ServerPlayer[]?
---@param forceAiSim? boolean
---@return boolean saved
---@return string? bucketKey
---@return string? poolKey
function tfj_stats.recordMatchFinish(room, winPlayers, forceAiSim)
  if not room then
    return false
  end
  if room:getTag("tfj_stats_recorded") then
    return false
  end
  room:setTag("tfj_stats_recorded", true)

  if type(winPlayers) ~= "table" or #winPlayers == 0 then
    return false
  end

  local firstWinner = winPlayers[1]
  if not firstWinner or type(firstWinner.role) ~= "string" then
    return false
  end
  local winTeam = string.sub(firstWinner.role, 1, 4) == "cool" and "cool" or "warm"

  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" or type(tracker.entries) ~= "table" then
    return false
  end

  if room:getSettings("enableFreeAssign") then
    return false
  end

  local isAiSim = (forceAiSim == true)
    or (room:getSettings("tfjAiSimMode") == true)
    or (room:getTag("tfj_ai_sim_mode") == true)

  if not tfj_stats.isStatsEnabled(room, isAiSim) then
    return false
  end

  if not isAiSim then
    local now = (type(room._mock_now) == "number") and room._mock_now or os.time()
    local startTs = room.start_time or room:getTag("tfj_match_start_ts") or now
    if (now - startTs) < 60 then
      return false
    end

    local humans = 0
    for _, p in ipairs(room.players or {}) do
      if p.id and p.id > 0 then
        humans = humans + 1
      end
    end
    local cmd1v1 = room:getSettings("tfjCommand1v1") and true or false
    if not (humans == 4 or (cmd1v1 and humans == 2)) then
      return false
    end
  end

  if not tfj_stats.canPersist(room) then
    return false
  end

  local bucketKey = isAiSim and tfj_stats.AISIM_BUCKET or tfj_stats.HUMAN_BUCKET
  local poolKey = (room:getTag("tfj_using_official_pool") == true) and "official" or "free"

  local state = tfj_stats.ensureBucketSchema(room:getGlobalSaveState(bucketKey))
  local poolData = state.pools[poolKey]
  poolData.matches = poolData.matches + 1
  if winTeam == "cool" then
    poolData.cool_wins = poolData.cool_wins + 1
  else
    poolData.warm_wins = poolData.warm_wins + 1
  end

  for gname, e in pairs(tracker.entries) do
    local g = ensureGeneralCounters(poolData.generals, gname)
    if e.appear then g.appear = g.appear + 1 end
    if e.kept_main then g.kept_main = g.kept_main + 1 end
    if e.pushed_deputy then g.pushed_deputy = g.pushed_deputy + 1 end
    if e.main_debut then
      g.main_debut = g.main_debut + 1
      if e.main_debut_team == winTeam then
        g.main_win = g.main_win + 1
      end
    end
    if e.deputy_bind then
      g.deputy_bind = g.deputy_bind + 1
      if e.deputy_team == winTeam then
        g.deputy_win = g.deputy_win + 1
      end
    end
  end

  state.updated_at = (type(room._mock_now) == "number") and room._mock_now or os.time()
  room:saveGlobalState(bucketKey, state)
  return true, bucketKey, poolKey
end

--- 计算单个武将的 3 项核心派生指标（推副率 / 主将登场胜率 / 副将佩戴胜率）
---@param g table
---@return table
function tfj_stats.computeGeneralMetrics(g)
  local appear = tonumber(g and g.appear) or 0
  local kept_main = tonumber(g and g.kept_main) or 0
  local pushed_deputy = tonumber(g and g.pushed_deputy) or 0
  local main_debut = tonumber(g and g.main_debut) or 0
  local main_win = tonumber(g and g.main_win) or 0
  local deputy_bind = tonumber(g and g.deputy_bind) or 0
  local deputy_win = tonumber(g and g.deputy_win) or 0

  return {
    appear = appear,
    kept_main = kept_main,
    pushed_deputy = pushed_deputy,
    main_debut = main_debut,
    main_win = main_win,
    deputy_bind = deputy_bind,
    deputy_win = deputy_win,
    push_rate = appear > 0 and (pushed_deputy / appear) or 0,
    main_win_rate = main_debut > 0 and (main_win / main_debut) or 0,
    deputy_win_rate = deputy_bind > 0 and (deputy_win / deputy_bind) or 0,
  }
end

return tfj_stats

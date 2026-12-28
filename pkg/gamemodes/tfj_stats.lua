-- SPDX-License-Identifier: GPL-3.0-or-later

-- 《22血战·推副将》模式专属全维度胜率统计与未来 AI 跑局三层持久化模块（Schema v2）
-- 第一层（uid=0）：全服聚合大盘桶（tfj_stats_human_v1 / tfj_stats_aisim_v1）
-- 第二层（uid=0）：每 100 局一页的对局明细分片（tfj_match_meta_v1 + tfj_match_log_v1_<page> / aisim 独立）
-- 第三层（uid=player.id）：真人玩家个人生涯存档（tfj_player_stats_v1，含最近 30 局环形战绩流）
local tfj_stats = {}

tfj_stats.HUMAN_BUCKET = "tfj_stats_human_v1"
tfj_stats.AISIM_BUCKET = "tfj_stats_aisim_v1"
tfj_stats.HUMAN_META_KEY = "tfj_match_meta_v1"
tfj_stats.HUMAN_LOG_PREFIX = "tfj_match_log_v1_"
tfj_stats.AISIM_META_KEY = "tfj_aisim_meta_v1"
tfj_stats.AISIM_LOG_PREFIX = "tfj_aisim_log_v1_"
tfj_stats.PLAYER_STATS_KEY = "tfj_player_stats_v1"

tfj_stats.SCHEMA_VERSION = 2
tfj_stats.LOG_PAGE_SIZE = 100
tfj_stats.PLAYER_RECENT_LIMIT = 30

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

--- 判断当前房间运行环境是否支持无警告的 GlobalSaveState 持久化
--- 单机内置非 freekill-asio 服务端中 room.room 存在但无 getGlobalSaveState，预先静默拦截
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

--- 判断当前真人玩家对象是否支持无警告的个人存档持久化
---@param player ServerPlayer?
---@return boolean
function tfj_stats.canPersistPlayer(player)
  if not player or not player.id or player.id <= 0 then
    return false
  end
  if type(player.getGlobalSaveState) ~= "function" or type(player.saveGlobalState) ~= "function" then
    return false
  end
  if player._splayer ~= nil then
    if type(player._splayer.getGlobalSaveState) ~= "function" or type(player._splayer.saveGlobalState) ~= "function" then
      return false
    end
  end
  return true
end

local function ensureSeatStatsMap(tbl)
  local map = (type(tbl) == "table") and tbl or {}
  for i = 1, 4 do
    local k = tostring(i)
    if type(map[k]) ~= "table" then
      map[k] = { matches = 0, wins = 0, deaths = 0, borrows = 0 }
    else
      map[k].matches = tonumber(map[k].matches) or 0
      map[k].wins = tonumber(map[k].wins) or 0
      map[k].deaths = tonumber(map[k].deaths) or 0
      map[k].borrows = tonumber(map[k].borrows) or 0
    end
  end
  return map
end

local function ensurePoolTable(pools, key)
  if type(pools[key]) ~= "table" then
    pools[key] = {}
  end
  local p = pools[key]
  p.matches = tonumber(p.matches) or 0
  p.last_match_id = tonumber(p.last_match_id) or 0
  p.last_match_time = type(p.last_match_time) == "string" and p.last_match_time or ""
  p.total_duration = tonumber(p.total_duration) or 0
  p.min_duration = tonumber(p.min_duration) or 0
  p.max_duration = tonumber(p.max_duration) or 0
  p.cool_wins = tonumber(p.cool_wins) or 0
  p.warm_wins = tonumber(p.warm_wins) or 0
  p.total_cool_deaths = tonumber(p.total_cool_deaths) or 0
  p.total_warm_deaths = tonumber(p.total_warm_deaths) or 0
  p.command_1v1_matches = tonumber(p.command_1v1_matches) or 0
  p.free_team_matches = tonumber(p.free_team_matches) or 0
  if type(p.variants) ~= "table" then
    p.variants = {}
  end
  p.seat_stats = ensureSeatStatsMap(p.seat_stats)
  if type(p.generals) ~= "table" then
    p.generals = {}
  end
end

--- 规范化全服聚合大盘桶 JSON Schema（v2，完全兼容 v1 旧数据）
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
      is_starter = false,
      debut_seat = 0,
      main_debut_team = nil,
      deputy_bind = false,
      deputy_team = nil,
    }
  end
  return entries[gname]
end

local function ensureSeatTracker(seats, seat)
  local k = tostring(seat or 0)
  if type(seats[k]) ~= "table" then
    seats[k] = {
      seat = seat or 0,
      pid = 0,
      name = "",
      team = "",
      role = "",
      starter = "",
      reserves = {},
      debut_mains = {},
      end_main = "",
      deputy = "",
      pushed_out = "",
      deaths = 0,
      borrows = 0,
    }
  end
  return seats[k]
end

--- 开局抽完传牌池后初始化本局统计跟踪器
---@param room Room
---@param drawnGenerals string[]
---@param poolSize? integer
function tfj_stats.initMatch(room, drawnGenerals, poolSize)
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
  room:setTag("tfj_match_stats", {
    pool_size = tonumber(poolSize) or 0,
    entries = entries,
    seats = {},
  })
end

--- 选将结束（合并共享池前）记录每位玩家的自留主将、首发主将、备选、佩戴副将及推出去向
---@param room Room
---@param records table[]
function tfj_stats.recordInitialSelections(room, records)
  if not room or type(records) ~= "table" then return end
  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" then
    tracker = { pool_size = 0, entries = {}, seats = {} }
  end
  tracker.entries = tracker.entries or {}
  tracker.seats = tracker.seats or {}

  for idx, rec in ipairs(records) do
    local team = rec.team
    local seat = rec.seat or idx
    local st = ensureSeatTracker(tracker.seats, seat)
    st.seat = seat
    st.pid = rec.pid or st.pid or 0
    st.name = rec.screen_name or st.name or tostring(st.pid)
    st.team = team or st.team or ""
    st.role = rec.role or st.role or ""
    st.starter = rec.first_main or ""
    st.reserves = type(rec.reserves) == "table" and table.simpleClone(rec.reserves) or {}
    st.debut_mains = {}
    if type(rec.first_main) == "string" and rec.first_main ~= "" then
      table.insert(st.debut_mains, rec.first_main)
      local e = ensureEntry(tracker.entries, rec.first_main)
      e.kept_main = true
      e.main_debut = true
      e.is_starter = true
      e.debut_seat = seat
      e.main_debut_team = team
    end
    st.end_main = rec.first_main or ""
    st.deputy = rec.deputy or ""
    st.pushed_out = rec.pushed_deputy_out or ""

    for _, rg in ipairs(rec.reserves or {}) do
      if type(rg) == "string" and rg ~= "" then
        local e = ensureEntry(tracker.entries, rg)
        e.kept_main = true
      end
    end
    if type(rec.deputy) == "string" and rec.deputy ~= "" then
      local e = ensureEntry(tracker.entries, rec.deputy)
      e.pushed_deputy = true
      e.deputy_bind = true
      e.deputy_team = team
    end
  end

  room:setTag("tfj_match_stats", tracker)
end

--- 记录某座位阵亡次数
---@param room Room
---@param seat integer
function tfj_stats.recordSeatDeath(room, seat)
  if not room or not seat or seat <= 0 then return end
  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" then return end
  tracker.seats = tracker.seats or {}
  local st = ensureSeatTracker(tracker.seats, seat)
  st.deaths = (tonumber(st.deaths) or 0) + 1
  room:setTag("tfj_match_stats", tracker)
end

--- 阵亡换将新主将实际登场时登记 main_debut、座位与借命次数
---@param room Room
---@param team "cool"|"warm"
---@param generalName string
---@param seat? integer
---@param isBorrow? boolean
function tfj_stats.recordMainDebut(room, team, generalName, seat, isBorrow)
  if not room or type(generalName) ~= "string" or generalName == "" then return end
  local tracker = room:getTag("tfj_match_stats")
  if type(tracker) ~= "table" then
    tracker = { pool_size = 0, entries = {}, seats = {} }
  end
  tracker.entries = tracker.entries or {}
  tracker.seats = tracker.seats or {}

  local e = ensureEntry(tracker.entries, generalName)
  e.main_debut = true
  e.main_debut_team = team
  if seat and seat > 0 then
    if not e.debut_seat or e.debut_seat == 0 then
      e.debut_seat = seat
    end
    local st = ensureSeatTracker(tracker.seats, seat)
    table.insert(st.debut_mains, generalName)
    st.end_main = generalName
    if isBorrow then
      st.borrows = (tonumber(st.borrows) or 0) + 1
    end
  end

  room:setTag("tfj_match_stats", tracker)
end

local function ensureGeneralCounters(generalsMap, gname)
  if type(generalsMap[gname]) ~= "table" then
    generalsMap[gname] = {}
  end
  local g = generalsMap[gname]
  local intKeys = {
    "appear", "kept_main", "pushed_deputy",
    "main_debut", "main_win",
    "deputy_bind", "deputy_win",
    "starter_count", "starter_win",
    "reserve_debut", "reserve_win",
    "unused_reserve", "unused_reserve_win",
    "survive_count",
  }
  for _, k in ipairs(intKeys) do
    g[k] = tonumber(g[k]) or 0
  end
  if type(g.seat_debut) ~= "table" then
    g.seat_debut = { ["1"] = 0, ["2"] = 0, ["3"] = 0, ["4"] = 0 }
  else
    for i = 1, 4 do
      local sk = tostring(i)
      g.seat_debut[sk] = tonumber(g.seat_debut[sk]) or 0
    end
  end
  return g
end

local function ensurePlayerStatsSchema(raw, uid, screenName)
  local ps = (type(raw) == "table") and raw or {}
  ps.schema_version = tfj_stats.SCHEMA_VERSION
  ps.uid = uid
  ps.screen_name = screenName or ps.screen_name or tostring(uid)
  ps.updated_at = tonumber(ps.updated_at) or 0
  ps.last_play_time = type(ps.last_play_time) == "string" and ps.last_play_time or ""
  ps.matches = tonumber(ps.matches) or 0
  ps.wins = tonumber(ps.wins) or 0
  ps.losses = tonumber(ps.losses) or 0
  ps.total_duration = tonumber(ps.total_duration) or 0
  ps.win_streak = tonumber(ps.win_streak) or 0
  ps.max_win_streak = tonumber(ps.max_win_streak) or 0
  ps.command_1v1_matches = tonumber(ps.command_1v1_matches) or 0
  ps.command_1v1_wins = tonumber(ps.command_1v1_wins) or 0
  ps.cool_matches = tonumber(ps.cool_matches) or 0
  ps.cool_wins = tonumber(ps.cool_wins) or 0
  ps.warm_matches = tonumber(ps.warm_matches) or 0
  ps.warm_wins = tonumber(ps.warm_wins) or 0
  ps.total_deaths = tonumber(ps.total_deaths) or 0
  ps.borrow_count = tonumber(ps.borrow_count) or 0
  ps.seats = ensureSeatStatsMap(ps.seats)
  if type(ps.generals) ~= "table" then
    ps.generals = {}
  end
  if type(ps.recent_matches) ~= "table" then
    ps.recent_matches = {}
  end
  return ps
end

local function ensurePlayerGeneralEntry(pGens, gname)
  if type(pGens[gname]) ~= "table" then
    pGens[gname] = {
      main_debut = 0,
      main_win = 0,
      deputy_bind = 0,
      deputy_win = 0,
      pushed_out = 0,
      pushed_out_win = 0,
    }
  end
  local g = pGens[gname]
  g.main_debut = tonumber(g.main_debut) or 0
  g.main_win = tonumber(g.main_win) or 0
  g.deputy_bind = tonumber(g.deputy_bind) or 0
  g.deputy_win = tonumber(g.deputy_win) or 0
  g.pushed_out = tonumber(g.pushed_out) or 0
  g.pushed_out_win = tonumber(g.pushed_out_win) or 0
  return g
end

local function appendMatchLog(room, isAiSim, record)
  local metaKey = isAiSim and tfj_stats.AISIM_META_KEY or tfj_stats.HUMAN_META_KEY
  local logPrefix = isAiSim and tfj_stats.AISIM_LOG_PREFIX or tfj_stats.HUMAN_LOG_PREFIX

  local meta = room:getGlobalSaveState(metaKey)
  if type(meta) ~= "table" then meta = {} end
  local nextId = (tonumber(meta.last_id) or 0) + 1
  local page = tonumber(meta.page) or 1
  if page < 1 then page = 1 end

  record.id = nextId
  local pageKey = logPrefix .. tostring(page)
  local list = room:getGlobalSaveState(pageKey)
  if type(list) ~= "table" then list = {} end
  if #list >= tfj_stats.LOG_PAGE_SIZE then
    page = page + 1
    pageKey = logPrefix .. tostring(page)
    list = room:getGlobalSaveState(pageKey)
    if type(list) ~= "table" then list = {} end
  end

  table.insert(list, record)
  room:saveGlobalState(pageKey, list)

  meta.last_id = nextId
  meta.page = page
  meta.page_size = tfj_stats.LOG_PAGE_SIZE
  room:saveGlobalState(metaKey, meta)
  return nextId
end

local function updatePersonalStats(room, matchRecord, winTeam, cmd1v1)
  local seats = matchRecord.seats or {}
  for _, p in ipairs(room.players or {}) do
    if tfj_stats.canPersistPlayer(p) then
      local seatInfo = seats[p.seat] or nil
      if seatInfo then
        local screenName = (p._splayer and type(p._splayer.getScreenName) == "function")
          and p._splayer:getScreenName() or seatInfo.name
        local ps = ensurePlayerStatsSchema(p:getGlobalSaveState(tfj_stats.PLAYER_STATS_KEY), p.id, screenName)
        local won = (seatInfo.team == winTeam)

        ps.updated_at = matchRecord.end_ts
        ps.last_play_time = matchRecord.time
        ps.matches = ps.matches + 1
        ps.total_duration = ps.total_duration + matchRecord.duration
        ps.total_deaths = ps.total_deaths + (tonumber(seatInfo.deaths) or 0)
        ps.borrow_count = ps.borrow_count + (tonumber(seatInfo.borrows) or 0)

        if won then
          ps.wins = ps.wins + 1
          ps.win_streak = ps.win_streak + 1
          if ps.win_streak > ps.max_win_streak then
            ps.max_win_streak = ps.win_streak
          end
        else
          ps.losses = ps.losses + 1
          ps.win_streak = 0
        end

        if cmd1v1 then
          ps.command_1v1_matches = ps.command_1v1_matches + 1
          if won then ps.command_1v1_wins = ps.command_1v1_wins + 1 end
        end

        if seatInfo.team == "cool" then
          ps.cool_matches = ps.cool_matches + 1
          if won then ps.cool_wins = ps.cool_wins + 1 end
        else
          ps.warm_matches = ps.warm_matches + 1
          if won then ps.warm_wins = ps.warm_wins + 1 end
        end

        local sk = tostring(seatInfo.seat)
        if ps.seats[sk] then
          ps.seats[sk].matches = ps.seats[sk].matches + 1
          if won then ps.seats[sk].wins = ps.seats[sk].wins + 1 end
        end

        -- 个人武将档案：按本局实际登场主将去重计 1 次
        local seenDebut = {}
        for _, gm in ipairs(seatInfo.debut_mains or {}) do
          if type(gm) == "string" and gm ~= "" and not seenDebut[gm] then
            seenDebut[gm] = true
            local pg = ensurePlayerGeneralEntry(ps.generals, gm)
            pg.main_debut = pg.main_debut + 1
            if won then pg.main_win = pg.main_win + 1 end
          end
        end
        if type(seatInfo.deputy) == "string" and seatInfo.deputy ~= "" then
          local pg = ensurePlayerGeneralEntry(ps.generals, seatInfo.deputy)
          pg.deputy_bind = pg.deputy_bind + 1
          if won then pg.deputy_win = pg.deputy_win + 1 end
        end
        if type(seatInfo.pushed_out) == "string" and seatInfo.pushed_out ~= "" then
          local pg = ensurePlayerGeneralEntry(ps.generals, seatInfo.pushed_out)
          pg.pushed_out = pg.pushed_out + 1
          if won then pg.pushed_out_win = pg.pushed_out_win + 1 end
        end

        -- 最近 30 局战绩流（头部插入，尾部截断）
        table.insert(ps.recent_matches, 1, {
          id = matchRecord.id,
          time = matchRecord.time,
          duration = matchRecord.duration,
          pool = matchRecord.pool,
          seat = seatInfo.seat,
          team = seatInfo.team,
          win = won,
          starter = seatInfo.starter,
          debut_mains = seatInfo.debut_mains,
          deputy = seatInfo.deputy,
          pushed_out = seatInfo.pushed_out,
          score = matchRecord.score,
          command_1v1 = cmd1v1,
        })
        while #ps.recent_matches > tfj_stats.PLAYER_RECENT_LIMIT do
          table.remove(ps.recent_matches)
        end

        p:saveGlobalState(tfj_stats.PLAYER_STATS_KEY, ps)
      end
    end
  end
end

--- 对局结束时执行准入判定并将数据落入三层持久化结构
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

  local now = (type(room._mock_now) == "number") and room._mock_now or os.time()
  local startTs = room.start_time or room:getTag("tfj_match_start_ts") or now
  local duration = math.max(0, now - startTs)

  local humans = 0
  for _, p in ipairs(room.players or {}) do
    if p.id and p.id > 0 then
      humans = humans + 1
    end
  end
  local cmd1v1 = room:getSettings("tfjCommand1v1") and true or false
  local freeTeam = room:getSettings("tfjFreeTeam") and true or false

  if not isAiSim then
    if duration < 60 then
      return false
    end
    if not (humans == 4 or (cmd1v1 and humans == 2)) then
      return false
    end
  end

  if not tfj_stats.canPersist(room) then
    return false
  end

  local ownerKey = (room:getSettings("tfjReserveOwner") == "tfj_owner_shared") and "shared" or "personal"
  local deployRaw = room:getSettings("tfjDeployMethod")
  local deployKey = (deployRaw == "tfj_deploy_marshal") and "marshal" or ((deployRaw == "tfj_deploy_self") and "self" or "fixed")
  local variantKey = ownerKey .. "_" .. deployKey
  local rsvCfg = room:getSettings("tfjReserveCount") or "tfj_rsv_2"
  local timeStr = os.date("%Y-%m-%d %H:%M:%S", now)
  local coolDeaths = tonumber(room:getTag("tfj_deaths_cool")) or 0
  local warmDeaths = tonumber(room:getTag("tfj_deaths_warm")) or 0

  -- 整理 1~4 号位明细快照
  local seatsArray = {}
  local survivedSet = {}
  for _, p in ipairs(room.players or {}) do
    local sIdx = p.seat or 0
    if sIdx > 0 then
      local st = ensureSeatTracker(tracker.seats or {}, sIdx)
      st.seat = sIdx
      if st.pid == 0 then st.pid = p.id or 0 end
      if st.team == "" then
        st.team = (type(p.role) == "string" and string.sub(p.role, 1, 4) == "cool") and "cool" or "warm"
      end
      if st.role == "" then st.role = p.role or "" end
      if type(p.general) == "string" and p.general ~= "" then
        st.end_main = p.general
        if not p.dead then
          survivedSet[p.general] = true
        end
      end
      seatsArray[sIdx] = {
        seat = st.seat,
        pid = st.pid,
        name = st.name,
        team = st.team,
        role = st.role,
        starter = st.starter,
        reserves = st.reserves or {},
        debut_mains = st.debut_mains or {},
        end_main = st.end_main,
        deputy = st.deputy,
        pushed_out = st.pushed_out,
        deaths = tonumber(st.deaths) or 0,
        borrows = tonumber(st.borrows) or 0,
      }
    end
  end

  local bucketKey = isAiSim and tfj_stats.AISIM_BUCKET or tfj_stats.HUMAN_BUCKET
  local poolKey = (room:getTag("tfj_using_official_pool") == true) and "official" or "free"

  -- 第二层：写入 100 局分片对局明细日志，取得唯一递增 matchId
  local matchRecord = {
    id = 0,
    time = timeStr,
    start_ts = startTs,
    end_ts = now,
    duration = duration,
    win_team = winTeam,
    score = { warmDeaths, coolDeaths },
    pool = poolKey,
    pool_size = tonumber(tracker.pool_size) or 0,
    human_num = humans,
    command_1v1 = cmd1v1,
    free_team = freeTeam,
    variant = variantKey,
    rsv_cfg = rsvCfg,
    seats = seatsArray,
  }
  local matchId = appendMatchLog(room, isAiSim, matchRecord)

  -- 第一层：增量更新全服聚合大盘桶
  local state = tfj_stats.ensureBucketSchema(room:getGlobalSaveState(bucketKey))
  local poolData = state.pools[poolKey]
  poolData.matches = poolData.matches + 1
  poolData.last_match_id = matchId
  poolData.last_match_time = timeStr
  poolData.total_duration = poolData.total_duration + duration
  if poolData.min_duration == 0 or duration < poolData.min_duration then
    poolData.min_duration = duration
  end
  if duration > poolData.max_duration then
    poolData.max_duration = duration
  end
  if winTeam == "cool" then
    poolData.cool_wins = poolData.cool_wins + 1
  else
    poolData.warm_wins = poolData.warm_wins + 1
  end
  poolData.total_cool_deaths = poolData.total_cool_deaths + coolDeaths
  poolData.total_warm_deaths = poolData.total_warm_deaths + warmDeaths
  if cmd1v1 then
    poolData.command_1v1_matches = poolData.command_1v1_matches + 1
  end
  if freeTeam then
    poolData.free_team_matches = poolData.free_team_matches + 1
  end
  poolData.variants[variantKey] = (tonumber(poolData.variants[variantKey]) or 0) + 1

  for i = 1, 4 do
    local sInfo = seatsArray[i]
    local sk = tostring(i)
    if sInfo and poolData.seat_stats[sk] then
      poolData.seat_stats[sk].matches = poolData.seat_stats[sk].matches + 1
      if sInfo.team == winTeam then
        poolData.seat_stats[sk].wins = poolData.seat_stats[sk].wins + 1
      end
      poolData.seat_stats[sk].deaths = poolData.seat_stats[sk].deaths + (sInfo.deaths or 0)
      poolData.seat_stats[sk].borrows = poolData.seat_stats[sk].borrows + (sInfo.borrows or 0)
    end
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
      if e.is_starter then
        g.starter_count = g.starter_count + 1
        if e.main_debut_team == winTeam then
          g.starter_win = g.starter_win + 1
        end
      else
        g.reserve_debut = g.reserve_debut + 1
        if e.main_debut_team == winTeam then
          g.reserve_win = g.reserve_win + 1
        end
      end
      if e.debut_seat and e.debut_seat >= 1 and e.debut_seat <= 4 then
        local dk = tostring(e.debut_seat)
        g.seat_debut[dk] = (g.seat_debut[dk] or 0) + 1
      end
    elseif e.kept_main then
      g.unused_reserve = g.unused_reserve + 1
      -- 未登场备选将随主将阵营记录 unused_reserve_win（若可从座位追踪到）
      for _, sInfo in ipairs(seatsArray) do
        if sInfo and table.contains(sInfo.reserves or {}, gname) and sInfo.team == winTeam then
          g.unused_reserve_win = g.unused_reserve_win + 1
          break
        end
      end
    end
    if e.deputy_bind then
      g.deputy_bind = g.deputy_bind + 1
      if e.deputy_team == winTeam then
        g.deputy_win = g.deputy_win + 1
      end
    end
    if survivedSet[gname] then
      g.survive_count = g.survive_count + 1
    end
  end

  state.updated_at = now
  room:saveGlobalState(bucketKey, state)

  -- 第三层：仅真人有效局更新每位真人玩家的个人生涯存档（uid = player.id）
  if not isAiSim then
    updatePersonalStats(room, matchRecord, winTeam, cmd1v1)
  end

  return true, bucketKey, poolKey
end

--- 计算单个武将的核心派生指标（供统计页与未来 AI 分析脚本直接消费）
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
  local starter_count = tonumber(g and g.starter_count) or 0
  local starter_win = tonumber(g and g.starter_win) or 0
  local reserve_debut = tonumber(g and g.reserve_debut) or 0
  local reserve_win = tonumber(g and g.reserve_win) or 0
  local unused_reserve = tonumber(g and g.unused_reserve) or 0
  local survive_count = tonumber(g and g.survive_count) or 0

  return {
    appear = appear,
    kept_main = kept_main,
    pushed_deputy = pushed_deputy,
    main_debut = main_debut,
    main_win = main_win,
    deputy_bind = deputy_bind,
    deputy_win = deputy_win,
    starter_count = starter_count,
    starter_win = starter_win,
    reserve_debut = reserve_debut,
    reserve_win = reserve_win,
    unused_reserve = unused_reserve,
    survive_count = survive_count,
    push_rate = appear > 0 and (pushed_deputy / appear) or 0,
    main_win_rate = main_debut > 0 and (main_win / main_debut) or 0,
    deputy_win_rate = deputy_bind > 0 and (deputy_win / deputy_bind) or 0,
    starter_win_rate = starter_count > 0 and (starter_win / starter_count) or 0,
    reserve_win_rate = reserve_debut > 0 and (reserve_win / reserve_debut) or 0,
  }
end

return tfj_stats

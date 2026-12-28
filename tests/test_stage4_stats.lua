-- SPDX-License-Identifier: GPL-3.0-or-later
-- 阶段 4 自动化回归测试：三维胜率统计双桶持久化、准入拦截与单机零警告兼容

local files = {
  "init.lua",
  "pkg/gamemodes/tfj_dup_skill.lua",
  "pkg/gamemodes/tfj_pool.lua",
  "pkg/gamemodes/tfj_stats.lua",
  "pkg/gamemodes/tfj_util.lua",
  "pkg/gamemodes/tfj_mode.lua",
  "pkg/gamemodes/rule_skills/tfj_rule.lua",
}

for _, path in ipairs(files) do
  local chunk, err = loadfile(path)
  assert(chunk, "Syntax error in " .. path .. ": " .. tostring(err))
end
print("[PASS] 1/7 All Stage 4 Lua files compiled cleanly.")

function string:startsWith(prefix) return string.sub(self, 1, #prefix) == prefix end
function string:split(sep)
  local ret, pos = {}, 1
  while true do
    local s, e = string.find(self, sep, pos, true)
    if not s then table.insert(ret, string.sub(self, pos)); break end
    table.insert(ret, string.sub(self, pos, s - 1))
    pos = e + 1
  end
  return ret
end
function table.simpleClone(t)
  local r = {}
  for k, v in pairs(t) do r[k] = v end
  return r
end
function table.contains(t, v)
  for _, x in ipairs(t) do if x == v then return true end end
  return false
end
function table.indexOf(t, v)
  for i, x in ipairs(t) do if x == v then return i end end
  return -1
end
function table.removeOne(t, v)
  local idx = table.indexOf(t, v)
  if idx > 0 then table.remove(t, idx); return true end
  return false
end
function table.slice(t, from, to)
  local r = {}
  for i = from, to - 1 do if t[i] ~= nil then table.insert(r, t[i]) end end
  return r
end
function table.map(t, fn)
  local r = {}
  for i, v in ipairs(t) do r[i] = fn(v) end
  return r
end
function table.filter(t, fn)
  local r = {}
  for _, v in ipairs(t) do if fn(v) then table.insert(r, v) end end
  return r
end
function table.insertTable(t, src)
  for _, v in ipairs(src) do table.insert(t, v) end
end

local function makeClass(name, base)
  local cls = { name = name, _base = base }
  cls.__index = cls
  if base then setmetatable(cls, { __index = base }) end
  function cls:subclass(subname) return makeClass(subname, self) end
  function cls:new(...)
    local obj = setmetatable({}, self)
    if obj.initialize then obj:initialize(...) end
    return obj
  end
  function cls:isInstanceOf(target)
    local c = getmetatable(self)
    while c do
      if c == target then return true end
      c = c._base
    end
    return false
  end
  return cls
end

Util = { DummyTable = {}, NameMapper = function(g) return g.name end }
General = { Male = 1, Female = 2 }
Player = {
  Hand = 1, Equip = 2, Judge = 3, Special = 4,
  NotActive = 8, PhaseNone = 9,
  WeaponSlot = "WeaponSlot", ArmorSlot = "ArmorSlot",
  OffensiveRideSlot = "OffensiveRideSlot", DefensiveRideSlot = "DefensiveRideSlot",
  TreasureSlot = "TreasureSlot", JudgeSlot = "JudgeSlot",
}
Card = { DrawPile = 1, PlayerHand = 2 }
Skill = { Lord = "lord", AttachedKingdom = "attached_kingdom" }
TriggerData = makeClass("TriggerData")
TriggerEvent = makeClass("TriggerEvent")
TriggerSkill = makeClass("TriggerSkill")
function TriggerSkill:initialize(name) self.name = name; self.related_skills = {} end
function TriggerSkill:getSkeleton() return self.skeleton end
function TriggerSkill:hasTag(tag) return self.skeleton and table.contains(self.skeleton.tags or {}, tag) end
DrawInitialData = makeClass("DrawInitialData")
function DrawInitialData:initialize(spec) for k, v in pairs(spec or {}) do self[k] = v end end
GameEvent = { Round = 1, Turn = 2, Phase = 3, Damage = 4, LoseHp = 5, Death = 6 }

GameLogic = makeClass("GameLogic")
function GameLogic:initialize(room)
  self.room = room
  self.event_recorder = {}
  self.triggered = {}
end
function GameLogic:getCurrentEvent() return nil end
function GameLogic:trigger() end

Package = makeClass("Package")
Package.SpecialPack = 3
function Package:initialize(name, tp) self.name = name; self.type = tp; self.skill_skels = {}; self.game_modes = {} end
function Package:loadSkillSkelsByPath() table.insert(self.skill_skels, dofile("pkg/gamemodes/rule_skills/tfj_rule.lua")) end
function Package:addGameMode(gm) table.insert(self.game_modes, gm) end

local SkillSkeleton = makeClass("SkillSkeleton")
function SkillSkeleton:initialize(spec)
  self.name = spec.name; self.tags = spec.tags or {}; self.effect_spec_list = {}; self.aux_spec_list = {}; self.effects = {}
end
function SkillSkeleton:addEffect(key, data, attr)
  table.insert(self.effect_spec_list, { key, attr or {}, data or {} }); return self
end
function SkillSkeleton:createSkill()
  local main = TriggerSkill:new(self.name)
  main.skeleton = self; main.related_skills = {}; self.effects = { main }
  for _, spec in ipairs(self.effect_spec_list) do
    local k, _, d = spec[1], spec[2], spec[3]
    local eff = TriggerSkill:new(self.name .. "_eff")
    eff.event = k; eff.skeleton = self; eff.can_refresh = d.can_refresh; eff.on_refresh = d.on_refresh; eff.global = d.global
    table.insert(main.related_skills, eff); table.insert(self.effects, eff)
  end
  return main
end
function SkillSkeleton:createAuxSkills() return {} end

local postLoadFuncs = {}
Fk = {
  skills = {}, skill_skels = {}, generals = {}, packages = {},
  game_mode_disabled = { tuifujiang = { "king_bloodybattle" } },
  translations = { zh_CN = {} }, qml_marks = {}, game_modes = {},
}
function Fk:loadTranslationTable(t, lang)
  lang = lang or "zh_CN"
  self.translations[lang] = self.translations[lang] or {}
  for k, v in pairs(t) do self.translations[lang][k] = v end
end
function Fk:translate(k, lang) return (self.translations[lang or "zh_CN"] and self.translations[lang or "zh_CN"][k]) or k end
function Fk:addSkill(sk)
  local _ = self.skills[sk.name]; self.skills[sk.name] = sk
  for _, sub in ipairs(sk.related_skills or {}) do self:addSkill(sub) end
end
function Fk:addQmlMark(spec) self.qml_marks[spec.name] = spec end
function Fk:addPostLoadFunc(fn) table.insert(postLoadFuncs, fn) end
function Fk:addGameEvent(name, _, cb)
  GameEvent[name] = { create = function(_, data) return { data = data, exec = function(s) s.room = RoomInstance; return true, cb(s) end } end }
end
function Fk:getAllGenerals()
  local arr = {}; for _, g in pairs(self.generals) do table.insert(arr, g) end; return arr
end
function Fk:getKingdomMap() return {} end
function Fk:filterCard() end
function Fk:currentRoom() return RoomInstance end
function Fk:qWarning(msg) error("Unexpected qWarning: " .. tostring(msg)) end

fk = {
  CreateSkill = function(spec) return SkillSkeleton:new(spec) end,
  CreateGameMode = function(spec)
    local gm = table.simpleClone(spec)
    gm.getWinner = spec.winner_getter; gm.friendEnemyJudge = spec.friend_enemy_judge
    Fk.game_modes[gm.name] = gm; return gm
  end,
  DrawNCards = "DrawNCards", DrawInitialCards = "DrawInitialCards", AfterDrawInitialCards = "AfterDrawInitialCards",
  BeforeGameOverJudge = "BeforeGameOverJudge", BuryVictim = "BuryVictim", GameStart = "GameStart",
  GamePrepared = "GamePrepared", GameFinished = "GameFinished", ReasonJustMove = 1, ReasonDraw = 2,
}

package.preload["packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"] = function() return dofile("pkg/gamemodes/tfj_dup_skill.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_pool"] = function() return dofile("pkg/gamemodes/tfj_pool.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_stats"] = function() return dofile("pkg/gamemodes/tfj_stats.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_util"] = function() return dofile("pkg/gamemodes/tfj_util.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_mode"] = function() return dofile("pkg/gamemodes/tfj_mode.lua") end

local kingGens, freeNames = {}, {}
local function addGen(name)
  local g = {
    name = name, trueName = name, kingdom = "wei", gender = General.Male,
    maxHp = 4, hp = 4, shield = 0, hidden = false, total_hidden = false,
    getSkillNameList = function() return {} end,
  }
  Fk.generals[name] = g; return g
end
for i = 1, 20 do table.insert(kingGens, addGen("king_btl__s" .. i)) end
for i = 1, 20 do table.insert(freeNames, addGen("free__s" .. i).name) end
Fk.packages["king_bloodybattle"] = { name = "king_bloodybattle", game_modes_whitelist = { "hx__3v3_mode" }, generals = kingGens }

local extList = dofile("init.lua")
local mode = extList[1].game_modes[1]
local ruleSkill = extList[1].skill_skels[1]:createSkill()
for _, fn in ipairs(postLoadFuncs) do fn() end
local effGameFinished
for _, eff in ipairs(ruleSkill.related_skills) do
  assert(not eff.global, "Rule skill must never set global = true!")
  if eff.event == fk.GameFinished then effGameFinished = eff end
end
assert(effGameFinished ~= nil, "tfj_rule must register fk.GameFinished effect!")

local tfj_stats = require "packages.tuifujiang.pkg.gamemodes.tfj_stats"

-- 深拷贝用于模拟 JSON 持久化隔离
local function deepCopy(v)
  if type(v) ~= "table" then return v end
  local r = {}
  for k, x in pairs(v) do r[k] = deepCopy(x) end
  return r
end

local fakeDb = {}
local fakePlayerDb = {}
local function makeRoom(settings, ids, startTs, nowTs, hasAsio)
  local ps = {}
  for _, id in ipairs(ids) do
    local pid = id
    table.insert(ps, {
      id = pid,
      _splayer = {
        id = pid,
        getScreenName = function() return "P" .. tostring(pid) end,
        getGlobalSaveState = hasAsio == false and nil or function() end,
        saveGlobalState = hasAsio == false and nil or function() end,
      },
      role = "", seat = 0, phase = Player.NotActive,
      general = "", deputyGeneral = "", gender = 1, kingdom = "wei", maxHp = 4, hp = 4, shield = 0,
      dead = false, surrendered = false, rest = 0, tag = {}, mark = {}, player_skills = {},
      skillUsedHistory = {}, hand = {}, hasSkill = function() return false end,
      addCards = function() end, setSkillUseHistory = function() end, setCardUseHistory = function() end,
      bury = function() end, reset = function() end,
      getGlobalSaveState = function(self, k)
        fakePlayerDb[self.id] = fakePlayerDb[self.id] or {}
        return deepCopy(fakePlayerDb[self.id][k] or {})
      end,
      saveGlobalState = function(self, k, v)
        fakePlayerDb[self.id] = fakePlayerDb[self.id] or {}
        fakePlayerDb[self.id][k] = deepCopy(v)
      end,
      isFriend = function(self, o) return mode:friendEnemyJudge(self, o) end,
      getEnemies = function(self) return table.filter(RoomInstance.players, function(o) return not mode:friendEnemyJudge(self, o) end) end,
    })
  end
  local r = {
    players = ps, alive_players = table.simpleClone(ps),
    general_pile = table.simpleClone(freeNames),
    tags = {}, banners = {}, logs = {},
    start_time = startTs, _mock_now = nowTs,
    settings = { _game = {}, _mode = settings or {} },
    room = hasAsio == false and {} or { getGlobalSaveState = function() end, saveGlobalState = function() end },
    getSettings = function(self, k) return self.settings._mode[k] end,
    getTag = function(self, k) return self.tags[k] end,
    setTag = function(self, k, v) self.tags[k] = v end,
    getBanner = function(self, k) return self.banners[k] end,
    setBanner = function(self, k, v) if v == 0 then self.banners[k] = nil else self.banners[k] = v end end,
    shuffleTable = function() end,
    arrangeSeats = function(self, list) self.players = list; self.alive_players = table.simpleClone(list); for i, p in ipairs(list) do p.seat = i end end,
    setCurrent = function() end, setPlayerProperty = function(_, p, k, v) p[k] = v end,
    broadcastProperty = function() end, sendLog = function() end,
    findGeneral = function(self, g) table.removeOne(self.general_pile, g) end,
    askToChooseKingdom = function() end,
    getGlobalSaveState = function(_, k) return deepCopy(fakeDb[k] or {}) end,
    saveGlobalState = function(_, k, v) fakeDb[k] = deepCopy(v) end,
    gameOver = function() end,
  }
  for _, p in ipairs(ps) do p.room = r end
  return r
end

Request = {
  new = function(_, targets, cmd)
    local req = {
      targets = targets, cmd = cmd, data = {}, defaults = {}, results = {},
      setData = function(self, p, d) self.data[p.id] = d end,
      setDefaultReply = function(self, p, d) self.defaults[p.id] = d end,
      ask = function(self)
        if cmd == "AskForGeneral" then
          for _, p in ipairs(self.targets) do self.results[p.id] = { self.data[p.id][1][1] } end
        elseif cmd == "CustomDialog" then
          for _, p in ipairs(self.targets) do self.results[p.id] = table.simpleClone(self.data[p.id].component.prop.generals) end
        end
      end,
      getResult = function(self, p) return self.results[p.id] end,
    }
    return req
  end,
}

-- 测试 2：4 真人 + >=60s + 王者之战推荐池 -> 仅在果酱服默认开启写入 Schema v2 三层存档
ServerConfig = { description = "果酱的3v3血战服", motd = "qq群：206755775" }
assert(tfj_stats.isHomeServer() == true)
fakeDb = {}
fakePlayerDb = {}
RoomInstance = makeRoom({}, { 1, 2, 3, 4 }, 1000, 1120, true)
local lg = mode.logic():new(RoomInstance)
RoomInstance.logic = lg
lg:assignRoles(); lg:adjustSeats(); lg:chooseGenerals()

-- 模拟冷方 1 号位实际换将登场 1 名备选将（借命=true），冷方 1 号位终局存活
local p1 = RoomInstance.players[1]
local p1Rsv = p1.tag["tfj_reserve"]
local debutSwapGen = p1Rsv[1]
local neverDebutGen = p1Rsv[2]
tfj_stats.recordSeatDeath(RoomInstance, 1)
tfj_stats.recordMainDebut(RoomInstance, "cool", debutSwapGen, 1, true)
p1.general = debutSwapGen
p1.dead = false
RoomInstance:setTag("tfj_deaths_cool", 1)
RoomInstance:setTag("tfj_deaths_warm", 5)

-- 通过规则技能触发 GameFinished（冷方胜）
local winCool = { RoomInstance.players[1], RoomInstance.players[3] }
assert(effGameFinished.can_refresh(nil, fk.GameFinished, nil, p1, { players = winCool }))
effGameFinished.on_refresh(nil, fk.GameFinished, nil, p1, { players = winCool })

local humanState = fakeDb[tfj_stats.HUMAN_BUCKET]
assert(humanState and humanState.schema_version == 2 and humanState.pools.official.matches == 1)
assert(humanState.pools.official.cool_wins == 1 and humanState.pools.official.warm_wins == 0)
assert(humanState.pools.official.total_duration == 120 and humanState.pools.official.min_duration == 120 and humanState.pools.official.max_duration == 120)
assert(humanState.pools.official.seat_stats["1"].wins == 1 and humanState.pools.official.seat_stats["1"].deaths == 1 and humanState.pools.official.seat_stats["1"].borrows == 1)
local gens = humanState.pools.official.generals
local appearSum, keptSum, pushSum, debutSum, mainWinSum, depBindSum, depWinSum = 0, 0, 0, 0, 0, 0, 0
for _, g in pairs(gens) do
  appearSum = appearSum + g.appear
  keptSum = keptSum + g.kept_main
  pushSum = pushSum + g.pushed_deputy
  debutSum = debutSum + g.main_debut
  mainWinSum = mainWinSum + g.main_win
  depBindSum = depBindSum + g.deputy_bind
  depWinSum = depWinSum + g.deputy_win
end
assert(appearSum == 16 and keptSum == 12 and pushSum == 4 and depBindSum == 4)
assert(debutSum == 5, "Only 4 starters + 1 swapped general should count as main_debut! got " .. debutSum)
assert(mainWinSum == 3, "Cool team has 2 starters + 1 swapped general = 3 main wins! got " .. mainWinSum)
assert(depWinSum == 2, "Cool team has 2 bound deputies = 2 deputy wins! got " .. depWinSum)
assert(gens[debutSwapGen].main_debut == 1 and gens[debutSwapGen].reserve_debut == 1 and gens[debutSwapGen].survive_count == 1)
assert(gens[neverDebutGen].main_debut == 0 and gens[neverDebutGen].unused_reserve == 1 and gens[neverDebutGen].unused_reserve_win == 1)

-- 校验第二层：对局明细分片 tfj_match_meta_v1 / tfj_match_log_v1_1
local meta = fakeDb[tfj_stats.HUMAN_META_KEY]
local log1 = fakeDb[tfj_stats.HUMAN_LOG_PREFIX .. "1"]
assert(meta and meta.last_id == 1 and meta.page == 1)
assert(log1 and #log1 == 1 and log1[1].duration == 120 and log1[1].win_team == "cool")
assert(#log1[1].seats == 4 and log1[1].seats[1].pid == p1.id and log1[1].seats[1].pushed_out ~= "")

-- 校验第三层：玩家个人生涯存档 tfj_player_stats_v1
local p1Stat = fakePlayerDb[p1.id] and fakePlayerDb[p1.id][tfj_stats.PLAYER_STATS_KEY]
assert(p1Stat and p1Stat.matches == 1 and p1Stat.wins == 1 and p1Stat.win_streak == 1 and p1Stat.max_win_streak == 1)
assert(p1Stat.cool_matches == 1 and p1Stat.cool_wins == 1 and p1Stat.borrow_count == 1 and #p1Stat.recent_matches == 1)
assert(p1Stat.generals[debutSwapGen].main_debut == 1 and p1Stat.generals[debutSwapGen].main_win == 1)
print("[PASS] 2/7 Schema v2 (overview + match log shard + player stats) recorded accurately.")

-- 测试 3：共享备选池 + 自由将池 -> 写入 human/free，kept_main 仍正确统计 12 人
RoomInstance = makeRoom({ tfjReserveOwner = "tfj_owner_shared", tfjPoolMode = "tfj_pool_free" }, { 1, 2, 3, 4 }, 2000, 2200, true)
local lgF = mode.logic():new(RoomInstance)
RoomInstance.logic = lgF
lgF:assignRoles(); lgF:adjustSeats(); lgF:chooseGenerals()
local winWarm = { RoomInstance.players[2], RoomInstance.players[4] }
local okF, bF, pF = tfj_stats.recordMatchFinish(RoomInstance, winWarm, false)
assert(okF and bF == tfj_stats.HUMAN_BUCKET and pF == "free")
assert(fakeDb[tfj_stats.HUMAN_BUCKET].pools.free.matches == 1)
assert(fakeDb[tfj_stats.HUMAN_BUCKET].pools.free.warm_wins == 1)
local keptFree = 0
for _, g in pairs(fakeDb[tfj_stats.HUMAN_BUCKET].pools.free.generals) do keptFree = keptFree + g.kept_main end
assert(keptFree == 12, "Shared pool mode must still count all 12 kept_main generals!")
print("[PASS] 3/7 Shared reserve + free pool recorded accurately under human/free.")

-- 测试 4：统率模式 2 真人 + 2 AI (>=60s) 合法计入 human 桶
RoomInstance = makeRoom({ tfjCommand1v1 = true }, { 1, 2, -1, -2 }, 3000, 3100, true)
local lgC = mode.logic():new(RoomInstance)
RoomInstance.logic = lgC
lgC:assignRoles(); lgC:adjustSeats(); lgC:chooseGenerals()
local okC = tfj_stats.recordMatchFinish(RoomInstance, { RoomInstance.players[1] }, false)
assert(okC == true, "Command 1v1 with 2 humans >= 60s must be counted!")
assert(fakeDb[tfj_stats.HUMAN_BUCKET].pools.official.matches == 2)
print("[PASS] 4/7 Command 1v1 (2 humans + 2 AI >=60s) counted correctly.")

-- 测试 5：无效局拦截（<60s / 非统率2真人 / 平局 / 自由选将 / 重复触发）
local beforeMatches = fakeDb[tfj_stats.HUMAN_BUCKET].pools.official.matches
local function tryBlocked(settings, ids, sTs, nTs, winners)
  local r = makeRoom(settings, ids, sTs, nTs, true)
  tfj_stats.initMatch(r, { "king_btl__s1" })
  local ok = tfj_stats.recordMatchFinish(r, winners, false)
  assert(ok == false, "Invalid match must be rejected!")
end
local dummyW = { { role = "cool_marshal" } }
tryBlocked({}, { 1, 2, 3, 4 }, 1000, 1059, dummyW) -- 时长 59s
tryBlocked({}, { 1, 2, -1, -2 }, 1000, 1200, dummyW) -- 非统率 2 真人
tryBlocked({}, { 1, 2, 3, 4 }, 1000, 1200, {}) -- 平局
tryBlocked({ enableFreeAssign = true }, { 1, 2, 3, 4 }, 1000, 1200, dummyW) -- 自由点将
-- 重复触发
assert(tfj_stats.recordMatchFinish(RoomInstance, { RoomInstance.players[1] }, false) == false)
assert(fakeDb[tfj_stats.HUMAN_BUCKET].pools.official.matches == beforeMatches)
print("[PASS] 5/7 All invalid matches (<60s, non-1v1 bots, draw, freeAssign, duplicate trigger) blocked.")

-- 测试 6：开源友好开关（陌生服默认关闭不写库、手动开启/关闭、ServerConfig.tfjEnableStats 覆盖）与单机非 asio 静默跳过
ServerConfig = { description = "某第三方测试服", motd = "欢迎来玩" }
assert(tfj_stats.isHomeServer() == false)
RoomInstance = makeRoom({}, { 1, 2, 3, 4 }, 1000, 1200, true)
tfj_stats.initMatch(RoomInstance, { "king_btl__s1" })
assert(tfj_stats.recordMatchFinish(RoomInstance, dummyW, false) == false, "Third-party server must default stats OFF!")

-- 陌生服手动选择 tfj_stats_on 或配置 ServerConfig.tfjEnableStats = true 可开启
RoomInstance = makeRoom({ tfjStatsPolicy = "tfj_stats_on" }, { 1, 2, 3, 4 }, 1000, 1200, true)
tfj_stats.initMatch(RoomInstance, { "king_btl__s1" })
assert(tfj_stats.recordMatchFinish(RoomInstance, dummyW, false) == true, "Manual tfj_stats_on must allow stats on third-party server!")

ServerConfig = { description = "果酱的3v3血战服", motd = "qq群：206755775" }
RoomInstance = makeRoom({ tfjStatsPolicy = "tfj_stats_off" }, { 1, 2, 3, 4 }, 1000, 1200, true)
tfj_stats.initMatch(RoomInstance, { "king_btl__s1" })
assert(tfj_stats.recordMatchFinish(RoomInstance, dummyW, false) == false, "Manual tfj_stats_off must disable stats even on home server!")

ServerConfig = { description = "其他服", tfjEnableStats = true }
assert(tfj_stats.isHomeServer() == true, "ServerConfig.tfjEnableStats = true must override auto detection!")
ServerConfig = { description = "某第三方测试服" } -- 恢复陌生服环境验证下面 AI 模拟桶不受限制

RoomInstance = makeRoom({}, { 1, 2, 3, 4 }, 1000, 1200, false)
tfj_stats.initMatch(RoomInstance, { "king_btl__s1" })
assert(tfj_stats.canPersist(RoomInstance) == false)
assert(tfj_stats.recordMatchFinish(RoomInstance, dummyW, false) == false)
print("[PASS] 6/7 Stats server-detection/policy switch & local non-asio silent skip verified.")

-- 测试 7：AI 加速模拟桶（0 真人、0 秒、陌生服也允许）隔离写入 aisim 桶 & 派生指标精确计算
for round = 1, 2 do
  RoomInstance = makeRoom({ tfjAiSimMode = true }, { -1, -2, -3, -4 }, 5000, 5000, true)
  local lgAI = mode.logic():new(RoomInstance)
  RoomInstance.logic = lgAI
  lgAI:assignRoles(); lgAI:adjustSeats(); lgAI:chooseGenerals()
  local winners = (round == 1) and { RoomInstance.players[1] } or { RoomInstance.players[2] }
  local okAI, bAI = tfj_stats.recordMatchFinish(RoomInstance, winners, false)
  assert(okAI and bAI == tfj_stats.AISIM_BUCKET)
end
assert(fakeDb[tfj_stats.HUMAN_BUCKET].pools.official.matches == beforeMatches, "AI sim must NOT pollute human bucket!")
assert(fakeDb[tfj_stats.AISIM_BUCKET].pools.official.matches == 2)
local metrics = tfj_stats.computeGeneralMetrics({
  appear = 10, kept_main = 7, pushed_deputy = 3,
  main_debut = 4, main_win = 3, deputy_bind = 3, deputy_win = 1,
})
assert(math.abs(metrics.push_rate - 0.3) < 1e-9)
assert(math.abs(metrics.main_win_rate - 0.75) < 1e-9)
assert(math.abs(metrics.deputy_win_rate - (1 / 3)) < 1e-9)

-- 测试 100 局日志自动分片（page 1 -> page 2）与个人最近 30 局环形截断
ServerConfig = { description = "果酱的3v3血战服", motd = "qq群：206755775" }
fakeDb[tfj_stats.HUMAN_META_KEY] = { last_id = 100, page = 1, page_size = 100 }
local fullPage = {}
for i = 1, 100 do fullPage[i] = { id = i } end
fakeDb[tfj_stats.HUMAN_LOG_PREFIX .. "1"] = fullPage
fakePlayerDb[99] = { [tfj_stats.PLAYER_STATS_KEY] = { recent_matches = {} } }
for i = 1, 30 do table.insert(fakePlayerDb[99][tfj_stats.PLAYER_STATS_KEY].recent_matches, { id = i }) end
RoomInstance = makeRoom({}, { 99, 2, 3, 4 }, 6000, 6100, true)
local lgShard = mode.logic():new(RoomInstance)
RoomInstance.logic = lgShard
lgShard:assignRoles(); lgShard:adjustSeats(); lgShard:chooseGenerals()
assert(tfj_stats.recordMatchFinish(RoomInstance, { RoomInstance.players[1] }, false) == true)
assert(fakeDb[tfj_stats.HUMAN_META_KEY].page == 2 and fakeDb[tfj_stats.HUMAN_META_KEY].last_id == 101)
assert(#fakeDb[tfj_stats.HUMAN_LOG_PREFIX .. "2"] == 1)
assert(#fakePlayerDb[99][tfj_stats.PLAYER_STATS_KEY].recent_matches == 30)
assert(fakePlayerDb[99][tfj_stats.PLAYER_STATS_KEY].recent_matches[1].id == 101)

print("[PASS] 7/7 AI sim isolation, derived metrics, 100-match sharding & 30-match player ring cap verified.")
print("ALL_STAGE4_TESTS_PASSED")

-- SPDX-License-Identifier: GPL-3.0-or-later
-- 阶段 3 自动化回归测试：变体选项矩阵、王者之战推荐将池白名单动态解锁与血战钩子桥接

local files = {
  "init.lua",
  "pkg/gamemodes/tfj_dup_skill.lua",
  "pkg/gamemodes/tfj_pool.lua",
  "pkg/gamemodes/tfj_util.lua",
  "pkg/gamemodes/tfj_mode.lua",
  "pkg/gamemodes/rule_skills/tfj_rule.lua",
}

for _, path in ipairs(files) do
  local chunk, err = loadfile(path)
  assert(chunk, "Syntax error in " .. path .. ": " .. tostring(err))
end
print("[PASS] 1/7 All Stage 3 Lua files compiled cleanly.")

-- 基础工具函数
function string:startsWith(prefix)
  return string.sub(self, 1, #prefix) == prefix
end
function string:split(sep)
  local ret, pos = {}, 1
  while true do
    local s, e = string.find(self, sep, pos, true)
    if not s then
      table.insert(ret, string.sub(self, pos))
      break
    end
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
  for i = from, to - 1 do
    if t[i] ~= nil then table.insert(r, t[i]) end
  end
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
function DrawInitialData:initialize(spec)
  for k, v in pairs(spec or {}) do self[k] = v end
end
GameEvent = { Round = 1, Turn = 2, Phase = 3, Damage = 4, LoseHp = 5, Death = 6 }

local function makeMockEvent(evType, parent)
  return {
    event = evType,
    parent = parent,
    cleaners = {},
    addCleaner = function(self, fn) table.insert(self.cleaners, fn) end,
    findParent = function(self, t, includeSelf)
      local cur = includeSelf and self or self.parent
      while cur do
        if cur.event == t then return cur end
        cur = cur.parent
      end
      return nil
    end,
    runCleaners = function(self)
      for _, fn in ipairs(self.cleaners) do fn() end
      self.cleaners = {}
    end,
  }
end

GameLogic = makeClass("GameLogic")
function GameLogic:initialize(room)
  self.room = room
  self.event_recorder = {}
  self.triggered = {}
  self.current_event = nil
end
function GameLogic:getCurrentEvent() return self.current_event end
function GameLogic:trigger(ev, target, data)
  table.insert(self.triggered, { ev = ev, target = target, data = data })
end

Package = makeClass("Package")
Package.SpecialPack = 3
function Package:initialize(name, tp)
  self.name = name; self.type = tp; self.skill_skels = {}; self.game_modes = {}
end
function Package:loadSkillSkelsByPath()
  table.insert(self.skill_skels, dofile("pkg/gamemodes/rule_skills/tfj_rule.lua"))
end
function Package:addGameMode(gm) table.insert(self.game_modes, gm) end

local SkillSkeleton = makeClass("SkillSkeleton")
function SkillSkeleton:initialize(spec)
  self.name = spec.name
  self.tags = spec.tags or {}
  self.effect_spec_list = {}
  self.aux_spec_list = {}
  self.effects = {}
end
function SkillSkeleton:addEffect(key, data, attr)
  table.insert(self.effect_spec_list, { key, attr or {}, data or {} })
  return self
end
function SkillSkeleton:createSkill()
  local main = TriggerSkill:new(self.name)
  main.skeleton = self
  main.related_skills = {}
  self.effects = { main }
  for _, spec in ipairs(self.effect_spec_list) do
    local k, _, d = spec[1], spec[2], spec[3]
    local eff = TriggerSkill:new(self.name .. "_eff")
    eff.event = k
    eff.skeleton = self
    eff.can_refresh = d.can_refresh
    eff.on_refresh = d.on_refresh
    eff.card_visible = d.card_visible
    eff.global = d.global
    table.insert(main.related_skills, eff)
    table.insert(self.effects, eff)
  end
  return main
end
function SkillSkeleton:createAuxSkills() return {} end

local postLoadFuncs = {}
Fk = {
  skills = {},
  skill_skels = {},
  generals = {},
  packages = {},
  game_mode_disabled = {
    tuifujiang = { "king_bloodybattle", "bloodybattle_generals" },
  },
  translations = { zh_CN = {} },
  qml_marks = {},
  mini_games = {},
  game_modes = {},
}
function Fk:addMiniGame(spec) self.mini_games[spec.name] = spec end
json = { encode = function() return "{}" end }
function Fk:loadTranslationTable(t, lang)
  lang = lang or "zh_CN"
  self.translations[lang] = self.translations[lang] or {}
  for k, v in pairs(t) do self.translations[lang][k] = v end
end
function Fk:translate(k, lang)
  lang = lang or "zh_CN"
  return (self.translations[lang] and self.translations[lang][k]) or k
end
function Fk:addSkill(sk)
  local _ = self.skills[sk.name]
  self.skills[sk.name] = sk
  for _, sub in ipairs(sk.related_skills or {}) do self:addSkill(sub) end
end
function Fk:addQmlMark(spec) self.qml_marks[spec.name] = spec end
function Fk:addPostLoadFunc(fn) table.insert(postLoadFuncs, fn) end
function Fk:addGameEvent(name, _, cb)
  GameEvent[name] = {
    create = function(_, data)
      return {
        data = data,
        exec = function(evSelf)
          evSelf.room = RoomInstance
          return true, cb(evSelf)
        end,
      }
    end,
  }
end
function Fk:getAllGenerals()
  local arr = {}
  for _, g in pairs(self.generals) do table.insert(arr, g) end
  return arr
end
function Fk:getKingdomMap() return {} end
function Fk:filterCard() end
function Fk:currentRoom() return RoomInstance end
function Fk:qWarning(msg) print("[WARN] " .. tostring(msg)) end

fk = {
  CreateSkill = function(spec) return SkillSkeleton:new(spec) end,
  CreateGameMode = function(spec)
    local gm = table.simpleClone(spec)
    gm.getWinner = spec.winner_getter
    gm.friendEnemyJudge = spec.friend_enemy_judge
    Fk.game_modes[gm.name] = gm
    return gm
  end,
  DrawNCards = "DrawNCards",
  DrawInitialCards = "DrawInitialCards",
  AfterDrawInitialCards = "AfterDrawInitialCards",
  BeforeGameOverJudge = "BeforeGameOverJudge",
  BuryVictim = "BuryVictim",
  GameStart = "GameStart",
  GamePrepared = "GamePrepared",
  GameFinished = "GameFinished",
  Player_Online = 1,
  ReasonJustMove = 1,
  ReasonDraw = 2,
}

-- 模拟 bloodybattle 的 hxfs 与王者之战/血战专属白名单限制子包
local mockHX = { BloodyBattleSwap = "MOCK_HX_BLOODY_BATTLE_SWAP" }
package.preload["packages.bloodybattle.hxfs"] = function() return mockHX end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"] = function() return dofile("pkg/gamemodes/tfj_dup_skill.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_pool"] = function() return dofile("pkg/gamemodes/tfj_pool.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_stats"] = function() return dofile("pkg/gamemodes/tfj_stats.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_util"] = function() return dofile("pkg/gamemodes/tfj_util.lua") end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_mode"] = function() return dofile("pkg/gamemodes/tfj_mode.lua") end
package.preload["ui_emu.preferences"] = function()
  local function node(t) return function(spec) spec._type = t; return spec end end
  return {
    PreferenceGroup = node("PreferenceGroup"),
    ComboRow = node("ComboRow"),
    SwitchRow = node("SwitchRow"),
    SpinRow = node("SpinRow"),
  }
end

-- 构造 24 名王者之战武将 + 24 名自由池武将
local kingGenerals = {}
local freePoolNames = {}
local function makeGen(name)
  local g = {
    name = name,
    trueName = name,
    kingdom = "wei",
    gender = General.Male,
    maxHp = 4,
    hp = 4,
    shield = 0,
    hidden = false,
    total_hidden = false,
    getSkillNameList = function() return {} end,
  }
  Fk.generals[name] = g
  return g
end

for i = 1, 24 do
  local g = makeGen("king_btl__g" .. i)
  table.insert(kingGenerals, g)
end
table.insert(kingGenerals, makeGen("king_btl__daqiao"))
table.insert(kingGenerals, makeGen("king_btl__xuhuang"))
for i = 1, 24 do
  local g = makeGen("free__g" .. i)
  table.insert(freePoolNames, g.name)
end

Fk.packages["king_bloodybattle"] = {
  name = "king_bloodybattle",
  game_modes_whitelist = { "hx__3v3_mode" },
  generals = kingGenerals,
}
Fk.packages["bloodybattle_generals"] = {
  name = "bloodybattle_generals",
  game_modes_whitelist = { "hx__3v3_mode" },
  generals = {},
}
Fk.packages["bloodybattle_3v3_cards"] = {
  name = "bloodybattle_3v3_cards",
  game_modes_whitelist = { "hx__3v3_mode" },
  cards = {},
}
if type(Fk.game_mode_disabled["tuifujiang"]) == "table" then
  table.insert(Fk.game_mode_disabled["tuifujiang"], "bloodybattle_3v3_cards")
end

-- 加载扩展并执行 postLoad
local extList = dofile("init.lua")
local ext = extList[1]
local mode = ext.game_modes[1]
local ruleSkill = ext.skill_skels[1]:createSkill()
for _, fn in ipairs(postLoadFuncs) do fn() end

-- 断言 2：白名单自动解锁（含血战3v3卡牌包）& ui_settings 注册
assert(table.contains(Fk.packages["king_bloodybattle"].game_modes_whitelist, "tuifujiang"),
  "king_bloodybattle whitelist must include tuifujiang after postLoad!")
assert(table.contains(Fk.packages["bloodybattle_generals"].game_modes_whitelist, "tuifujiang"),
  "bloodybattle_generals whitelist must include tuifujiang after postLoad!")
assert(table.contains(Fk.packages["bloodybattle_3v3_cards"].game_modes_whitelist, "tuifujiang"),
  "bloodybattle_3v3_cards whitelist must include tuifujiang after postLoad!")
assert(not table.contains(Fk.game_mode_disabled["tuifujiang"], "king_bloodybattle"),
  "king_bloodybattle must be removed from game_mode_disabled[tuifujiang]!")
assert(not table.contains(Fk.game_mode_disabled["tuifujiang"], "bloodybattle_generals"),
  "bloodybattle_generals must be removed from game_mode_disabled[tuifujiang]!")
assert(not table.contains(Fk.game_mode_disabled["tuifujiang"], "bloodybattle_3v3_cards"),
  "bloodybattle_3v3_cards must be removed from game_mode_disabled[tuifujiang]!")
assert(mode.ui_settings and #mode.ui_settings == 4,
  "ui_settings should expose 4 categorized groups!")
local totalControls = 0
for _, grp in ipairs(mode.ui_settings) do
  totalControls = totalControls + #grp
end
assert(totalControls == 10, "ui_settings should expose 10 controls across 4 groups!")
print("[PASS] 2/8 Dynamic whitelist unlock & 4-group ui_settings (10 controls) verified.")

-- 构造房间与玩家工厂
local function makePlayer(id)
  return {
    id = id,
    _splayer = { id = id },
    serverplayer = { getState = function() return fk.Player_Online end },
    doNotify = function(self, cmd, data)
      self.notifies = self.notifies or {}
      table.insert(self.notifies, { cmd = cmd, data = data })
    end,
    role = "",
    seat = 0,
    phase = Player.NotActive,
    general = "",
    deputyGeneral = "",
    gender = 1,
    kingdom = "wei",
    maxHp = 4,
    hp = 4,
    shield = 0,
    dead = false,
    surrendered = false,
    rest = 0,
    tag = {},
    mark = {},
    player_skills = {},
    skillUsedHistory = {},
    hand = {},
    buddies = {},
    controller = nil,
    room = nil,
    getMark = function(self, k) return self.mark[k] or 0 end,
    hasSkill = function() return false end,
    addCards = function(self, _, ids) table.insertTable(self.hand, ids) end,
    setSkillUseHistory = function() end,
    setCardUseHistory = function() end,
    bury = function(self) self.hand = {}; self.mark = {} end,
    reset = function() end,
    addBuddy = function(self, other)
      if not table.contains(self.buddies, other.id) then table.insert(self.buddies, other.id) end
    end,
    isBuddy = function(self, other) return table.contains(self.buddies, other.id) end,
    setInitController = function(self, sp) self.controller = sp end,
    isFriend = function(self, other) return mode:friendEnemyJudge(self, other) end,
    getEnemies = function(self)
      return table.filter(RoomInstance.players, function(o) return not mode:friendEnemyJudge(self, o) end)
    end,
  }
end

local lastMoveNotifies = {}
local customRequests = {}
local function makeRoom(settings, ids)
  local ps = {}
  for _, id in ipairs(ids) do table.insert(ps, makePlayer(id)) end
  local pile = {}
  for i = 1, 100 do pile[i] = i end
  local r = {
    players = ps,
    alive_players = table.simpleClone(ps),
    general_pile = table.simpleClone(freePoolNames),
    disabled_generals = settings.disabledGenerals or {},
    draw_pile = pile,
    tags = {},
    banners = {},
    logs = {},
    timeout = 15,
    settings = { _game = { luckTime = 5, generalTimeout = 15 }, _mode = settings },
    current = ps[1],
    over_winners = nil,
    getSettings = function(self, k)
      if self.settings._mode[k] ~= nil then return self.settings._mode[k] end
      if self.settings._game[k] ~= nil then return self.settings._game[k] end
      return nil
    end,
    getTag = function(self, k) return self.tags[k] end,
    setTag = function(self, k, v) self.tags[k] = v end,
    getBanner = function(self, k) return self.banners[k] end,
    setBanner = function(self, k, v)
      if string.sub(k, 1, 1) == "@" then assert(v ~= nil, "Banner cannot be cleared with nil") end
      if v == 0 then self.banners[k] = nil else self.banners[k] = v end
    end,
    shuffleTable = function() end,
    random = function(_, n) return 1 end,
    arrangeSeats = function(self, list)
      self.players = list
      self.alive_players = table.simpleClone(list)
      for i, p in ipairs(list) do p.seat = i end
    end,
    setCurrent = function(self, p) self.current = p end,
    setPlayerProperty = function(_, p, k, v) p[k] = v end,
    setPlayerMark = function(self, p, k, v)
      p.mark[k] = v
      self.mark_history = self.mark_history or {}
      table.insert(self.mark_history, { pid = p.id, seat = p.seat, key = k, val = v })
    end,
    broadcastProperty = function() end,
    sendLog = function(self, l) table.insert(self.logs, l) end,
    findGeneral = function(self, g) table.removeOne(self.general_pile, g) end,
    askToChooseKingdom = function() end,
    askToChoice = function(_, _, params) return params.choices[1] end,
    resumePlayerArea = function() end,
    revivePlayer = function(self, p)
      p.dead = false; p.hp = p.maxHp
      if not table.contains(self.alive_players, p) then table.insert(self.alive_players, p) end
    end,
    getNCards = function(self, n) return table.slice(self.draw_pile, 1, n + 1) end,
    getCardArea = function(_, card)
      if type(card) == "table" and card._area then return card._area end
      return Card.DrawPile
    end,
    getCardOwner = function(_, card) return card._owner end,
    shuffleDrawPile = function() end,
    notifyMoveCards = function(_, _, moves) table.insertTable(lastMoveNotifies, moves) end,
    setCardArea = function() end,
    syncDrawPile = function() end,
    handleAddLoseSkills = function() end,
    gameOver = function(self, w) self.over_winners = w end,
  }
  for _, p in ipairs(ps) do p.room = r end
  return r
end

local draftCount = 0
local swapReqHandler = nil
local freeTeamReplies = {}
Request = {
  new = function(_, targets, cmd)
    local req = {
      targets = targets, cmd = cmd, data = {}, defaults = {}, results = {},
      setData = function(self, p, d) self.data[p.id] = d end,
      setDefaultReply = function(self, p, d) self.defaults[p.id] = d end,
      ask = function(self)
        table.insert(customRequests, self)
        if cmd == "AskForGeneral" then
          if self.focus_text == "tfj_draft_focus" then
            draftCount = draftCount + 1
            for _, p in ipairs(self.targets) do self.results[p.id] = { self.data[p.id][1][1] } end
          elseif self.focus_text == "tfj_choose_swap_focus" and swapReqHandler then
            swapReqHandler(self)
          else
            for _, p in ipairs(self.targets) do
              local pool = self.data[p.id][1]
              self.results[p.id] = { pool[1] }
            end
          end
        elseif cmd == "AskForChoices" and self.focus_text == "tfj_free_team_focus" then
          for _, p in ipairs(self.targets) do
            self.results[p.id] = { freeTeamReplies[p.id] or "tfj_team_random" }
          end
        elseif cmd == "CustomDialog" then
          for _, p in ipairs(self.targets) do
            local orig = self.data[p.id].component.prop.generals
            local rev = {}
            for i = #orig, 1, -1 do table.insert(rev, orig[i]) end
            self.results[p.id] = rev
          end
        end
      end,
      getResult = function(self, p) return self.results[p.id] end,
    }
    return req
  end,
}

local tfj_pool = require "packages.tuifujiang.pkg.gamemodes.tfj_pool"
local tfj = require "packages.tuifujiang.pkg.gamemodes.tfj_util"

-- 断言 3：默认推荐将池仅抽王者之战（剔除单禁将）& 切换自由将池
RoomInstance = makeRoom({ disabledGenerals = { "king_btl__g1" } }, { 1, 2, 3, 4 })
local kingPick = tfj.getGenerals(RoomInstance, 16)
assert(tfj_pool.isOfficialPool(RoomInstance) == true)
assert(not table.contains(kingPick, "king_btl__g1"), "Disabled general must be excluded from king pool!")
for _, gn in ipairs(kingPick) do
  assert(gn:startsWith("king_btl__"), "Default pool must draw exclusively from king_bloodybattle! got " .. gn)
end
RoomInstance.settings._mode.tfjPoolMode = "tfj_pool_free"
local freePick = tfj.getGenerals(RoomInstance, 16)
assert(tfj_pool.isOfficialPool(RoomInstance) == false)
for _, gn in ipairs(freePick) do
  assert(gn:startsWith("free__"), "Free pool mode must draw from room.general_pile!")
end
print("[PASS] 3/7 Default king_bloodybattle pool (with disabled filtering) & free pool switch verified.")

-- 断言 4：动态备选数 tfj_rsv_1（每人 3 张、2 轮传牌、第 3 杀判胜）与 tfj_rsv_3（每人 5 张、4 轮传牌）
draftCount = 0
RoomInstance = makeRoom({ tfjReserveCount = "tfj_rsv_1" }, { 1, 2, 3, 4 })
local logic1 = mode.logic():new(RoomInstance)
RoomInstance.logic = logic1
logic1:assignRoles(); logic1:adjustSeats(); logic1:chooseGenerals()
assert(draftCount == 2, "tfj_rsv_1 must run 2 draft rounds! got " .. draftCount)
assert(tfj.getTeamReserveCount(RoomInstance, "cool") == 2)
assert(tfj.getTeamReserveCount(RoomInstance, "warm") == 2)

draftCount = 0
RoomInstance = makeRoom({ tfjReserveCount = "tfj_rsv_3" }, { 1, 2, 3, 4 })
local logic3 = mode.logic():new(RoomInstance)
RoomInstance.logic = logic3
logic3:assignRoles(); logic3:adjustSeats(); logic3:chooseGenerals()
assert(draftCount == 4, "tfj_rsv_3 must run 4 draft rounds! got " .. draftCount)
assert(tfj.getTeamReserveCount(RoomInstance, "cool") == 6)
assert(tfj.getTeamReserveCount(RoomInstance, "warm") == 6)
print("[PASS] 4/7 Dynamic reserve counts (tfj_rsv_1 & tfj_rsv_3) verified.")

-- 断言 5：阵营共享 + 固定排将 & 血战 HX.BloodyBattleSwap 钩子桥接 + BloodyBattleSwap 摸牌名
lastMoveNotifies = {}
RoomInstance = makeRoom({
  tfjReserveOwner = "tfj_owner_shared",
  tfjDeployMethod = "tfj_deploy_fixed",
}, { 1, 2, 3, 4 })
local logicS = mode.logic():new(RoomInstance)
RoomInstance.logic = logicS
logicS:assignRoles(); logicS:adjustSeats(); logicS:chooseGenerals()
local coolShared = RoomInstance:getTag("tfj_shared_reserve_cool")
assert(#coolShared == 4, "Shared cool reserve must hold 4 generals!")
local coolBanner = RoomInstance:getBanner("@[private]&tfj_cool_rsv")
assert(coolBanner and #coolBanner.value == 4 and #coolBanner.players == 2,
  "Shared banner must be visible to both teammates only!")
assert(RoomInstance:getBanner("@[private]&tfj_rsv_1") == nil, "Personal banners must be cleared in shared mode!")

local effDrawInit, effBeforeGO, effBury, effVis
for _, eff in ipairs(ruleSkill.related_skills) do
  if eff.event == fk.DrawInitialCards then effDrawInit = eff end
  if eff.event == fk.BeforeGameOverJudge then effBeforeGO = eff end
  if eff.event == fk.BuryVictim then effBury = eff end
  if eff.event == "visibility" then effVis = eff end
end
-- 首发触发 HX.BloodyBattleSwap
logicS.event_recorder[GameEvent.Turn] = {}
effDrawInit.on_refresh(nil, fk.DrawInitialCards, RoomInstance.players[1], RoomInstance.players[1], { num = 4 })
local sawDebutHX = false
for _, tr in ipairs(logicS.triggered) do
  if tr.ev == mockHX.BloodyBattleSwap then sawDebutHX = true end
end
assert(sawDebutHX, "Initial debut must bridge HX.BloodyBattleSwap!")

-- 阵亡按共享固定顺序弹出队首并触发 HX.BloodyBattleSwap + BloodyBattleSwap 摸牌 skillName
local expectedFirst = coolShared[1]
local v = RoomInstance.players[1]
v.dead = true
logicS.triggered = {}
local dEv = makeMockEvent(GameEvent.Damage, nil)
logicS.current_event = makeMockEvent(GameEvent.Death, dEv)
RoomInstance.current = RoomInstance.players[2]
effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, v, v, {})
effBury.on_refresh(nil, fk.BuryVictim, v, v, { damage = true })
dEv:runCleaners()
assert(v.general == expectedFirst, "Shared fixed deploy must pop first general from shared queue!")
local sawSwapHX = false
for _, tr in ipairs(logicS.triggered) do
  if tr.ev == mockHX.BloodyBattleSwap then sawSwapHX = true end
end
assert(sawSwapHX, "Swap debut must bridge HX.BloodyBattleSwap!")
assert(lastMoveNotifies[#lastMoveNotifies].skillName == "BloodyBattleSwap",
  "Swap initial draw must use skillName='BloodyBattleSwap' for Zishu compatibility!")
print("[PASS] 5/7 Shared+fixed deploy, private team banner & HX.BloodyBattleSwap bridge verified.")

-- 断言 6：阵营共享+主帅选将 & 个人备选+本人选将（含借命选将）
local chosenByMarshal = nil
swapReqHandler = function(req)
  local p = req.targets[1]
  local pool = req.data[p.id][1]
  chosenByMarshal = { chooser = p.id, pick = pool[#pool] }
  req.results[p.id] = { pool[#pool] }
end
RoomInstance = makeRoom({
  tfjReserveOwner = "tfj_owner_shared",
  tfjDeployMethod = "tfj_deploy_marshal",
}, { 1, 2, 3, 4 })
local logicSM = mode.logic():new(RoomInstance)
RoomInstance.logic = logicSM
logicSM:assignRoles(); logicSM:adjustSeats(); logicSM:chooseGenerals()
local vanguard = RoomInstance.players[3]
vanguard.dead = true
RoomInstance.current = RoomInstance.players[2]
local dEv2 = makeMockEvent(GameEvent.Damage, nil)
logicSM.current_event = makeMockEvent(GameEvent.Death, dEv2)
effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, vanguard, vanguard, {})
effBury.on_refresh(nil, fk.BuryVictim, vanguard, vanguard, { damage = true })
dEv2:runCleaners()
assert(chosenByMarshal and chosenByMarshal.chooser == RoomInstance.players[1].id,
  "Shared+marshal deploy must ask cool_marshal (seat 1) to choose!")
assert(vanguard.general == chosenByMarshal.pick)

-- 个人备选 + 本人选将（借命）
local chosenBorrow = nil
swapReqHandler = function(req)
  local p = req.targets[1]
  local pool = req.data[p.id][1]
  chosenBorrow = { chooser = p.id, pick = pool[2] }
  req.results[p.id] = { pool[2] }
end
RoomInstance = makeRoom({
  tfjReserveOwner = "tfj_owner_personal",
  tfjDeployMethod = "tfj_deploy_self",
}, { 1, 2, 3, 4 })
local logicPS = mode.logic():new(RoomInstance)
RoomInstance.logic = logicPS
logicPS:assignRoles(); logicPS:adjustSeats(); logicPS:chooseGenerals()
local p1 = RoomInstance.players[1]
local p3 = RoomInstance.players[3]
p1.tag["tfj_reserve"] = {}
p3.tag["tfj_reserve"] = { "king_btl__g10", "king_btl__g11" }
p1.dead = true
RoomInstance.current = RoomInstance.players[2]
local dEv3 = makeMockEvent(GameEvent.Damage, nil)
logicPS.current_event = makeMockEvent(GameEvent.Death, dEv3)
effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, p1, p1, {})
effBury.on_refresh(nil, fk.BuryVictim, p1, p1, { damage = true })
dEv3:runCleaners()
assert(chosenBorrow and chosenBorrow.chooser == p1.id and p1.general == "king_btl__g11",
  "Personal+self borrow must ask dying player to pick from teammate's reserve!")
print("[PASS] 6/7 Shared+marshal & personal+self (borrow) selection modes verified.")

-- 断言 7：队友通牌(仅查看visibility)、统率模式(关手气卡/控AI/主帅看AI备选)与自由选队
RoomInstance = makeRoom({
  tfjBuddyHand = "tfj_buddy_view",
  tfjCommand1v1 = true,
  tfjFreeTeam = true,
}, { 1, 2, -1, -2 })
freeTeamReplies = { [1] = "tfj_team_a", [2] = "tfj_team_a" }
local logicV = mode.logic():new(RoomInstance)
RoomInstance.logic = logicV
assert(RoomInstance.settings._game.luckTime == 0, "Command 1v1 must disable luckTime!")
logicV:assignRoles(); logicV:adjustSeats()
assert(RoomInstance.players[1]:isFriend(RoomInstance.players[3]), "Cool team check")
assert(mode:friendEnemyJudge(RoomInstance.players[1], RoomInstance.players[3]))
-- 两个真人选同一队 tfj_team_a 必定同队（1 和 3）
assert(RoomInstance.players[1].id > 0 and RoomInstance.players[3].id > 0,
  "Both humans choosing tfj_team_a must be placed in the same team (seats 1 & 3)!")

-- 验证仅查看模式下“非统率 AI”情况：toChoose == true 返回 false
RoomInstance.settings._mode.tfjCommand1v1 = false
local visCard = { _owner = RoomInstance.players[3], _area = Card.PlayerHand }
assert(effVis.card_visible(nil, RoomInstance.players[1], visCard, true) == false,
  "Buddy view mode must hide teammate cards during toChoose!")
assert(effVis.card_visible(nil, RoomInstance.players[1], visCard, false) == nil)

-- 统率模式 2 真人 + 2 AI：未开自由选队时两名真人必定各自坐上 1 号与 2 号主帅位，且控 AI 队友
RoomInstance = makeRoom({ tfjCommand1v1 = true }, { 1, 2, -1, -2 })
local logicC = mode.logic():new(RoomInstance)
RoomInstance.logic = logicC
logicC:assignRoles(); logicC:adjustSeats(); logicC:chooseGenerals()
assert(RoomInstance.players[1].id > 0 and RoomInstance.players[2].id > 0,
  "Command 1v1 must assign both humans to marshal seats (1 & 2)!")
assert(RoomInstance.players[3].controller ~= nil and RoomInstance.players[4].controller ~= nil,
  "Command 1v1 must attach human marshals as controllers for bot vanguards!")
local aiBanner = RoomInstance:getBanner("@[private]&tfj_rsv_3")
assert(aiBanner and table.contains(aiBanner.players, RoomInstance.players[1].id),
  "Human marshal must be able to view controlled AI vanguard's personal reserve!")
print("[PASS] 7/8 Buddy visibility, command 1v1 & free team selection verified.")

-- 断言 8：自定义时长覆盖、大乔/徐晃默认剔除、选将座次标牌与全部文字提示座次
customRequests = {}
RoomInstance = makeRoom({
  tfjMoreTimeout = 90,
  tfjMoreGeneralTimeout = 180,
}, { 1, 2, 3, 4 })
local logicT = mode.logic():new(RoomInstance)
RoomInstance.logic = logicT
assert(RoomInstance.timeout == 90, "tfjMoreTimeout=90 must override default timeout=15!")
assert(RoomInstance.settings._game.generalTimeout == 180, "tfjMoreGeneralTimeout=180 must override default generalTimeout=15!")

-- 低于默认值时不覆盖
local lowRoom = makeRoom({ tfjMoreTimeout = 5, tfjMoreGeneralTimeout = 10 }, { 1, 2, 3, 4 })
mode.logic():new(lowRoom)
assert(lowRoom.timeout == 15, "tfjMoreTimeout below default must not lower timeout!")
assert(lowRoom.settings._game.generalTimeout == 15, "tfjMoreGeneralTimeout below default must not lower generalTimeout!")

-- 验证大乔与徐晃在推荐将池中被自动剔除
local tfj_pool = require "packages.tuifujiang.pkg.gamemodes.tfj_pool"
local cand = tfj_pool.getCandidateGenerals(RoomInstance, 16)
assert(not table.contains(cand, "king_btl__daqiao"), "king_btl__daqiao must be excluded from recommended pool!")
assert(not table.contains(cand, "king_btl__xuhuang"), "king_btl__xuhuang must be excluded from recommended pool!")

-- 验证选将全流程的超时值、右下角 @tfj_seat 标牌挂起与清除，以及文字提示/盲排弹窗座次
logicT:assignRoles(); logicT:adjustSeats(); logicT:chooseGenerals()

local seatMarksSet = 0
local seatMarksCleared = 0
for _, mh in ipairs(RoomInstance.mark_history or {}) do
  if mh.key == "@tfj_seat" then
    if mh.val == "seat#" .. tostring(mh.seat) then seatMarksSet = seatMarksSet + 1 end
    if mh.val == 0 then seatMarksCleared = seatMarksCleared + 1 end
  end
end
assert(seatMarksSet == 4, "All 4 players must receive @tfj_seat mark during general selection!")
assert(seatMarksCleared == 4, "All 4 players must have @tfj_seat cleared after general selection!")
for _, p in ipairs(RoomInstance.players) do
  assert(p:getMark("@tfj_seat") == 0, "@tfj_seat must be 0 after chooseGenerals!")
end

local sawDraftSeat, sawPushSeat, sawOrderSeat = false, false, false
for _, r in ipairs(customRequests) do
  assert(r.timeout == 180, "Selection requests must use custom general timeout=180!")
  if r.focus_text == "tfj_draft_focus" then
    local p1 = RoomInstance.players[1]
    local prompt = r.data[p1.id][6]
    assert(string.find(prompt, ":::seat#1:", 1, true), "Draft prompt must include current seat#1!")
    sawDraftSeat = true
  elseif r.focus_text == "tfj_assign_deputy_focus" then
    local p1 = RoomInstance.players[1]
    local prompt = r.data[p1.id][6]
    assert(string.find(prompt, ":::seat#1:seat#2", 1, true), "Assign deputy prompt must include self seat#1 and next seat#2!")
    sawPushSeat = true
  elseif r.focus_text == "tfj_arrange_mains_focus" then
    local p1 = RoomInstance.players[1]
    local prop = r.data[p1.id].component.prop
    assert(type(prop.seatText) == "string" and prop.seatText ~= "", "TfjOrderBox prop must include seatText!")
    sawOrderSeat = true
  end
end
assert(sawDraftSeat and sawPushSeat and sawOrderSeat, "Must verify seat hints in draft, push deputy and blind order!")
print("[PASS] 8/9 Custom timeout, Daqiao/Xuhuang banlist & seat hints (mark + prompt + order box) verified.")

-- 断言 9：实时选队 MiniGame（加入 / 满员提示自动换边 / 确定锁定 / 取消反悔 / 离开 / 全员确认完成）
assert(Fk.mini_games["tfj_team_select"] ~= nil, "tfj_team_select MiniGame must be registered!")
local mgSpec = Fk.mini_games["tfj_team_select"]
assert(mgSpec.qml_path == "packages/tuifujiang/qml/TfjTeamSelect", "MiniGame qml_path mismatch!")

local mgRoom = makeRoom({ tfjFreeTeam = true }, { 1, 2, 3, 4 })
mgRoom.askToMiniGame = function(self, players, params)
  assert(params.game_type == "tfj_team_select", "Must invoke tfj_team_select MiniGame!")
  local p1, p2, p3, p4 = players[1], players[2], players[3], players[4]
  -- p1、p2 加入队伍1
  mgSpec.update_func(p1, { "join", "team_a" })
  mgSpec.update_func(p2, { "join", "team_a" })
  local st = self:getTag("tfj_team_select_state")
  assert(#st.team_a == 2 and st.side_by_player["1"] == "team_a" and st.side_by_player["2"] == "team_a")
  -- p3 尝试加入已满的队伍1 → 自动提示满员并切到队伍2
  mgSpec.update_func(p3, { "join", "team_a" })
  assert(st.side_by_player["3"] == "team_b" and st.message ~= "" and st.message_to == 3,
    "Full team_a must redirect p3 to team_b with toast message!")
  -- p1 点击确认后无法切队；取消确认后可离开再切回
  mgSpec.update_func(p1, { "ready" })
  assert(st.ready["1"] == true)
  mgSpec.update_func(p1, { "join", "team_b" })
  assert(st.side_by_player["1"] == "team_a", "Ready player must not switch team before unready!")
  mgSpec.update_func(p1, { "unready" })
  assert(st.ready["1"] == false)
  mgSpec.update_func(p1, { "leave" })
  assert(st.side_by_player["1"] == nil, "Unready player can leave team!")
  mgSpec.update_func(p1, { "join", "team_a" })
  -- p4 加入队伍2，模拟 p4 突然掉线（通过真实字段 p._splayer:getState() 返回非在线）
  mgSpec.update_func(p4, { "join", "team_b" })
  p4._splayer = { getState = function() return 0 end }
  mgSpec.update_func(p1, { "ready" })
  mgSpec.update_func(p2, { "ready" })
  assert(st.phase == "select", "Must stay in select phase while online human p3 is not ready!")
  mgSpec.update_func(p3, { "ready" })
  assert(st.phase == "done", "Must transition to done immediately when all ONLINE humans confirm (ignoring offline p4 via _splayer)!")
end
RoomInstance = mgRoom
local logicMG = mode.logic():new(mgRoom)
mgRoom.logic = logicMG
logicMG:assignRoles(); logicMG:adjustSeats()
assert(mgRoom.players[1]:isFriend(mgRoom.players[3]) and mgRoom.players[2]:isFriend(mgRoom.players[4]))
local function findById(arr, id)
  for _, x in ipairs(arr) do if x.id == id then return x end end
  return nil
end
local p1Obj = findById(mgRoom.players, 1)
local p2Obj = findById(mgRoom.players, 2)
local p3Obj = findById(mgRoom.players, 3)
local p4Obj = findById(mgRoom.players, 4)
assert(p1Obj:isFriend(p2Obj) and p3Obj:isFriend(p4Obj) and not p1Obj:isFriend(p3Obj),
  "Team select MiniGame must group (p1,p2) vs (p3,p4)!")
print("[PASS] 9/9 Interactive team select MiniGame (join/full/ready/unready/leave/done) verified.")
print("ALL_STAGE3_TESTS_PASSED")

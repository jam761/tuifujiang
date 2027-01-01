-- SPDX-License-Identifier: GPL-3.0-or-later
-- 阶段 2 MVP 自动化校验脚本（使用 FreeKill 自带 lua54.dll 执行）

local files = {
  "init.lua",
  "pkg/gamemodes/tfj_dup_skill.lua",
  "pkg/gamemodes/tfj_util.lua",
  "pkg/gamemodes/tfj_mode.lua",
  "pkg/gamemodes/rule_skills/tfj_rule.lua",
}

-- ============================================================
-- 第一部分：原生 Lua 5.4 语法编译校验
-- ============================================================
for _, path in ipairs(files) do
  local chunk, err = loadfile(path)
  assert(chunk, "Syntax error in " .. path .. ": " .. tostring(err))
end
print("[PASS] 1/7 All Lua source files compiled cleanly under Lua 5.4.")

-- ============================================================
-- 第二部分：轻量级 Mock FreeKill v0.5.27 引擎环境
-- ============================================================
function string:startsWith(prefix)
  return string.sub(self, 1, #prefix) == prefix
end

function string:split(sep)
  local ret = {}
  local pos = 1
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
  for _, x in ipairs(t) do
    if x == v then return true end
  end
  return false
end

function table.indexOf(t, v)
  for i, x in ipairs(t) do
    if x == v then return i end
  end
  return -1
end

function table.removeOne(t, v)
  local idx = table.indexOf(t, v)
  if idx > 0 then
    table.remove(t, idx)
    return true
  end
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
  for _, v in ipairs(t) do
    if fn(v) then table.insert(r, v) end
  end
  return r
end

function table.insertTable(t, src)
  for _, v in ipairs(src) do table.insert(t, v) end
end

local function makeClass(name, base)
  local cls = { name = name, _base = base }
  cls.__index = cls
  if base then
    setmetatable(cls, { __index = base })
  end
  function cls:subclass(subname)
    return makeClass(subname, self)
  end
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

Util = {
  DummyTable = {},
  NameMapper = function(g) return g.name end,
}

General = { Male = 1, Female = 2, Bigender = 3, Agender = 4 }
Player = {
  Hand = 1, Equip = 2, Judge = 3, Special = 4,
  NotActive = 8, PhaseNone = 9,
  WeaponSlot = "WeaponSlot", ArmorSlot = "ArmorSlot",
  OffensiveRideSlot = "OffensiveRideSlot", DefensiveRideSlot = "DefensiveRideSlot",
  TreasureSlot = "TreasureSlot", JudgeSlot = "JudgeSlot",
}
Card = { DrawPile = 1, PlayerHand = 2 }
Skill = {
  NotFrequent = 1, Compulsory = 2, Limited = 3, Wake = 4,
  Lord = "lord", AttachedKingdom = "attached_kingdom",
  Switch = "switch", Rhyme = "rhyme",
}

TriggerData = makeClass("TriggerData")
TriggerEvent = makeClass("TriggerEvent")
TriggerSkill = makeClass("TriggerSkill")
function TriggerSkill:initialize(name)
  self.name = name
  self.related_skills = {}
end
function TriggerSkill:getSkeleton() return self.skeleton end
function TriggerSkill:hasTag(tag)
  return self.skeleton and table.contains(self.skeleton.tags or {}, tag)
end
function TriggerSkill:triggerable() return true end
function TriggerSkill:doCost()
  self._fired_count = (self._fired_count or 0) + 1
end

DrawInitialData = makeClass("DrawInitialData")
function DrawInitialData:initialize(spec)
  for k, v in pairs(spec or {}) do self[k] = v end
end

local registeredGameEvents = {}
GameEvent = {
  Round = 1, Turn = 2, Phase = 3, Damage = 4, LoseHp = 5, Death = 6,
}

local function makeMockEvent(evType, parent)
  return {
    event = evType,
    parent = parent,
    cleaners = {},
    shutdown_called = false,
    addCleaner = function(self, fn) table.insert(self.cleaners, fn) end,
    shutdown = function(self) self.shutdown_called = true end,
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
  self.name = name
  self.type = tp
  self.skill_skels = {}
  self.game_modes = {}
end
function Package:loadSkillSkelsByPath(path)
  local rule = dofile("pkg/gamemodes/rule_skills/tfj_rule.lua")
  table.insert(self.skill_skels, rule)
end
function Package:addGameMode(gm)
  table.insert(self.game_modes, gm)
end

local SkillSkeleton = makeClass("SkillSkeleton")
function SkillSkeleton:initialize(spec)
  self.name = spec.name
  self.tags = spec.tags or {}
  self.attached_equip = spec.attached_equip
  self.attached_kingdom = spec.attached_kingdom or {}
  self.attached_skill_name = spec.attached_skill_name
  self.derived_piles = spec.derived_piles
  self.mode_skill = spec.mode_skill
  self.extra = spec.extra or {}
  self.related_skills = spec.related_skills or {}
  self.add_skills = spec.add_skills or {}
  self.mute = spec.mute
  self.no_indicate = spec.no_indicate
  self.anim_type = spec.anim_type
  self.audio_index = spec.audio_index
  self.dynamicName = spec.dynamic_name
  self.dynamicDesc = spec.dynamic_desc
  self.max_use_time = {}
  self.max_branches_use_time = spec.max_branches_use_time
  self.effect_spec_list = {}
  self.aux_spec_list = {}
  self.ai_strategies = {}
  self.effects = {}
  self.visible = string.sub(self.name, 1, 1) ~= "#"
end
function SkillSkeleton:addEffect(key, data, attr)
  table.insert(self.effect_spec_list, { key, attr or {}, data or {} })
  return self
end
function SkillSkeleton:createSkill()
  local main = TriggerSkill:new(self.name)
  main.skeleton = self
  main.visible = string.sub(self.name, 1, 1) ~= "#"
  main.hasTag = function(s, tag) return table.contains(self.tags or {}, tag) end
  main.getSkeleton = function() return self end
  main.related_skills = {}
  self.effects = { main }
  for _, spec in ipairs(self.effect_spec_list) do
    local k, _, d = spec[1], spec[2], spec[3]
    local eff = TriggerSkill:new(self.name .. "_eff")
    eff.event = k
    eff.skeleton = self
    eff.spec = d
    eff.can_refresh = d.can_refresh
    eff.on_refresh = d.on_refresh
    eff.global = d.global
    table.insert(main.related_skills, eff)
    table.insert(self.effects, eff)
  end
  return main
end
function SkillSkeleton:createAuxSkills()
  return {}
end

local postLoadFuncs = {}
Fk = {
  skills = {},
  skill_skels = {},
  generals = {},
  translations = { zh_CN = {} },
  qml_marks = {},
  game_modes = {},
  ReasonJustMove = 1,
  ReasonDraw = 2,
  GameStart = "GameStart",
  GamePrepared = "GamePrepared",
  GameFinished = "GameFinished",
  DrawNCards = "DrawNCards",
  DrawInitialCards = "DrawInitialCards",
  AfterDrawInitialCards = "AfterDrawInitialCards",
  BeforeGameOverJudge = "BeforeGameOverJudge",
  BuryVictim = "BuryVictim",
}
function Fk:loadTranslationTable(t, lang)
  lang = lang or "zh_CN"
  self.translations[lang] = self.translations[lang] or {}
  for k, v in pairs(t) do self.translations[lang][k] = v end
end
function Fk:translate(k, lang)
  lang = lang or "zh_CN"
  local t = self.translations[lang]
  return (t and t[k]) or k
end
function Fk:addSkill(sk)
  -- 还原真实 lua/core/engine.lua:37：写入前先读取 self.skills[sk.name]，验证元表重入锁不会栈溢出
  local _ = self.skills[sk.name]
  self.skills[sk.name] = sk
  for _, sub in ipairs(sk.related_skills or {}) do
    self:addSkill(sub)
  end
end
function Fk:addQmlMark(spec)
  self.qml_marks[spec.name] = spec
end
function Fk:addPostLoadFunc(fn)
  table.insert(postLoadFuncs, fn)
end
function Fk:addGameEvent(name, _, cb)
  registeredGameEvents[name] = cb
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
function Fk:getKingdomMap(k)
  if k == "god" then return { "wei", "shu", "wu", "qun" } end
  return {}
end
function Fk:filterCard() end
function Fk:qWarning(msg) print("[WARN] " .. tostring(msg)) end

fk = {
  CreateSkill = function(spec) return SkillSkeleton:new(spec) end,
  CreateGameMode = function(spec)
    local gm = table.simpleClone(spec)
    gm.getWinner = spec.winner_getter
    gm.friendEnemyJudge = spec.friend_enemy_judge
    gm.deathRewardAndPunish = spec.reward_punish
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
  ReasonJustMove = 1,
  ReasonDraw = 2,
}

-- 将 packages.tuifujiang.* 映射到当前工作目录
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"] = function()
  return dofile("pkg/gamemodes/tfj_dup_skill.lua")
end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_pool"] = function()
  return dofile("pkg/gamemodes/tfj_pool.lua")
end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_stats"] = function()
  return dofile("pkg/gamemodes/tfj_stats.lua")
end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_util"] = function()
  return dofile("pkg/gamemodes/tfj_util.lua")
end
package.preload["packages.tuifujiang.pkg.gamemodes.tfj_mode"] = function()
  return dofile("pkg/gamemodes/tfj_mode.lua")
end

-- 注册测试技能与 16 名测试武将（含异构同名 ma_chao_v1 / ma_chao_v2，以及同名技能 yiji / #yiji_sub / jianxiong）
local function regSkill(name, tr, tags, ev)
  local skel = fk.CreateSkill { name = name, tags = tags or {} }
  if ev then skel:addEffect(ev, {}) end
  Fk:loadTranslationTable({ [name] = tr, [":" .. name] = tr .. "描述" })
  Fk.skill_skels[name] = skel
  Fk:addSkill(skel:createSkill())
end
regSkill("yiji", "遗计")
regSkill("#yiji_sub", "遗计隐藏")
regSkill("jianxiong", "奸雄")
regSkill("lazy_client_test", "客户端懒加载测试")
regSkill("lord_skill", "护驾", { Skill.Lord })
regSkill("start_boom", "开局爆发", {}, fk.GameStart)

for i = 1, 16 do
  local gname = "gen_" .. i
  local tname = "tgen_" .. i
  local skills = { "start_boom" }
  local kingdom, gender, maxHp, hp, shield = "wei", General.Male, 4, 4, 0
  if i == 1 then
    gname, tname = "ma_chao_v1", "machao"
    skills = { "yiji", "#yiji_sub" }
    kingdom, gender, maxHp, hp, shield = "wei", General.Male, 4, 4, 0
  elseif i == 2 then
    gname, tname = "ma_chao_v2", "machao"
    skills = { "yiji", "#yiji_sub", "lord_skill" }
    kingdom, gender, maxHp, hp, shield = "qun", General.Female, 3, 2, 2
  elseif i == 3 then
    skills = { "jianxiong" }
  end
  Fk.generals[gname] = {
    name = gname,
    trueName = tname,
    kingdom = kingdom,
    gender = gender,
    maxHp = maxHp,
    hp = hp,
    shield = shield,
    hidden = false,
    total_hidden = false,
    getSkillNameList = function(self, includeLord)
      local r = {}
      for _, s in ipairs(skills) do
        local sk = Fk.skills[s]
        if includeLord or not (sk and sk:hasTag(Skill.Lord)) then
          table.insert(r, s)
        end
      end
      return r
    end,
  }
end

-- 加载扩展入口并执行 postLoad
local extList = dofile("init.lua")
local ext = extList[1]
local mode = ext.game_modes[1]
local ruleSkel = ext.skill_skels[1]
local ruleSkill = ruleSkel:createSkill()
for _, fn in ipairs(postLoadFuncs) do fn() end

-- 断言：规则技能绝不允许设置 global = true
for _, eff in ipairs(ruleSkill.related_skills) do
  assert(not eff.global, "Rule skill MUST NOT have global = true!")
end
print("[PASS] 2/7 Rule skill isolation verified (zero global=true effects).")

-- 构造 Mock 玩家与房间
local function makePlayer(id)
  return {
    id = id,
    role = "",
    seat = 0,
    phase = Player.NotActive,
    general = "",
    deputyGeneral = "",
    gender = 0,
    kingdom = "",
    maxHp = 0,
    hp = 0,
    shield = 0,
    dead = false,
    surrendered = false,
    rest = 0,
    tag = {},
    mark = {},
    player_skills = {},
    skillUsedHistory = {},
    hand = {},
    buried = false,
    room = nil,
    getMark = function(self, k) return self.mark[k] or 0 end,
    setMark = function(self, k, v) self.mark[k] = v end,
    hasSkill = function(self, s)
      local name = type(s) == "table" and s.name or s
      for _, ps in ipairs(self.player_skills) do
        if ps.name == name then return true end
      end
      return false
    end,
    addCards = function(self, _, ids) table.insertTable(self.hand, ids) end,
    setSkillUseHistory = function(self, sn, num, scope)
      if num == nil and scope == nil then
        if sn == "" or sn == nil then
          self.skillUsedHistory = {}
        else
          self.skillUsedHistory[sn] = nil
        end
        return
      end
      assert(scope, "scope is required when num is provided")
      self.skillUsedHistory[sn] = num or 0
    end,
    setCardUseHistory = function() end,
    bury = function(self)
      self.buried = true
      self.hand = {}
      -- 对齐真实 freekill-core ServerPlayer:throwAllMarks：仅清除不含 -noclear 的标记
      for k in pairs(self.mark) do
        if type(k) ~= "string" or not string.find(k, "-noclear", 1, true) then
          self.mark[k] = nil
        end
      end
      self.skillUsedHistory = {}
    end,
    reset = function() end,
    isFriend = function(self, other)
      return mode:friendEnemyJudge(self, other)
    end,
    getEnemies = function(self)
      return table.filter(RoomInstance.players, function(o)
        return not mode:friendEnemyJudge(self, o)
      end)
    end,
  }
end

local players = { makePlayer(1), makePlayer(2), makePlayer(-1), makePlayer(-2) }
local allPool = {}
for k, _ in pairs(Fk.generals) do table.insert(allPool, k) end
table.sort(allPool)

local drawPile = {}
for i = 1, 80 do drawPile[i] = i end

RoomInstance = {
  players = players,
  alive_players = table.simpleClone(players),
  general_pile = table.simpleClone(allPool),
  draw_pile = drawPile,
  tags = {},
  banners = {},
  logs = {},
  over_winners = nil,
  current = players[1],
  getSettings = function(_, k)
    if k == "gameMode" then return "tuifujiang" end
    if k == "generalTimeout" then return 30 end
    if k == "NoSameGeneral" then return false end
    return nil
  end,
  getTag = function(self, k) return self.tags[k] end,
  setTag = function(self, k, v) self.tags[k] = v end,
  getBanner = function(self, k) return self.banners[k] end,
  setBanner = function(self, k, v)
    if string.sub(k, 1, 1) == "@" then
      assert(v ~= nil, "Banner '" .. k .. "' MUST NOT be cleared with nil; use 0 instead!")
    end
    if v == 0 then
      self.banners[k] = nil
    else
      self.banners[k] = v
    end
  end,
  shuffleTable = function(_, t) end, -- 固定顺序便于确定性断言
  arrangeSeats = function(self, list)
    self.players = list
    self.alive_players = table.simpleClone(list)
    for i, p in ipairs(list) do p.seat = i end
  end,
  setCurrent = function(self, p) self.current = p end,
  setPlayerProperty = function(_, p, k, v) p[k] = v end,
  setPlayerMark = function(_, p, k, v) p.mark[k] = v end,
  broadcastProperty = function() end,
  sendLog = function(self, log) table.insert(self.logs, log) end,
  findGeneral = function(self, g) table.removeOne(self.general_pile, g) end,
  askToChooseKingdom = function() end,
  askToChoice = function(_, _, params) return params.choices[1] end,
  resumePlayerArea = function() end,
  revivePlayer = function(self, p)
    p.dead = false
    p.hp = p.maxHp
    if not table.contains(self.alive_players, p) then
      table.insert(self.alive_players, p)
    end
  end,
  getNCards = function(self, n)
    -- 还原真实 ltk/server/room.lua:326：仅 slice，不移除 draw_pile 元素
    return table.slice(self.draw_pile, 1, n + 1)
  end,
  getCardArea = function(self, id)
    return Card.DrawPile
  end,
  shuffleDrawPile = function() end,
  notifyMoveCards = function() end,
  setCardArea = function() end,
  syncDrawPile = function() end,
  handleAddLoseSkills = function(_, player, skillNames)
    local list = type(skillNames) == "string" and skillNames:split("|") or skillNames
    for _, sn in ipairs(list) do
      if sn ~= "" then
        if string.sub(sn, 1, 1) == "-" then
          local act = string.sub(sn, 2)
          for i = #player.player_skills, 1, -1 do
            if player.player_skills[i].name == act then
              table.remove(player.player_skills, i)
            end
          end
        else
          local sk = Fk.skills[sn]
          if sk and not player:hasSkill(sn) then
            table.insert(player.player_skills, sk)
          end
        end
      end
    end
  end,
  gameOver = function(self, winners)
    self.over_winners = winners
  end,
}
for _, p in ipairs(players) do p.room = RoomInstance end

-- Mock Request：确定性返回首张/末张并记录传牌历史
local draftRoundSeen = 0
local lastAssignCalled = false
Request = {
  new = function(_, targets, cmd)
    local req = {
      targets = targets,
      cmd = cmd,
      data = {},
      defaults = {},
      results = {},
      ask = function(self)
        if cmd == "AskForGeneral" and self.focus_text == "tfj_draft_focus" then
          draftRoundSeen = draftRoundSeen + 1
          for _, p in ipairs(self.targets) do
            self.results[p.id] = { self.data[p.id][1][1] }
          end
        elseif cmd == "AskForGeneral" and self.focus_text == "tfj_assign_deputy_focus" then
          lastAssignCalled = true
          for _, p in ipairs(self.targets) do
            local pool = self.data[p.id][1]
            self.results[p.id] = { pool[#pool] }
          end
        elseif cmd == "CustomDialog" then
          -- 故意反转盲排顺序验证客户端自定义排序生效
          for _, p in ipairs(self.targets) do
            local orig = self.data[p.id].component.prop.generals
            self.results[p.id] = { orig[3], orig[2], orig[1] }
          end
        end
      end,
      getResult = function(self, p) return self.results[p.id] end,
      setData = function(self, p, d) self.data[p.id] = d end,
      setDefaultReply = function(self, p, d) self.defaults[p.id] = d end,
    }
    return req
  end,
}

-- 启动模式 Logic
local logic = mode.logic():new(RoomInstance)
RoomInstance.logic = logic
logic:assignRoles()
logic:adjustSeats()

-- 断言 3：13 vs 24 交错座次与敌友判定
assert(RoomInstance.players[1].role == "cool_marshal")
assert(RoomInstance.players[2].role == "warm_marshal")
assert(RoomInstance.players[3].role == "cool_vanguard")
assert(RoomInstance.players[4].role == "warm_vanguard")
assert(RoomInstance.players[1]:isFriend(RoomInstance.players[3]))
assert(RoomInstance.players[2]:isFriend(RoomInstance.players[4]))
assert(not RoomInstance.players[1]:isFriend(RoomInstance.players[2]))
assert(not RoomInstance.players[2]:isFriend(RoomInstance.players[3]))
print("[PASS] 3/7 Seat order (1,3 cool vs 2,4 warm) and friend/enemy judge verified.")

-- 执行选将流程
logic:chooseGenerals()
logic:broadcastGeneral()
logic:attachSkillToPlayers()

assert(draftRoundSeen == 3, "Must execute exactly 3 draft rounds")
assert(lastAssignCalled, "Must execute deputy assignment phase")
assert(#RoomInstance.general_pile == 0, "All 16 drawn generals must be removed from pile")

-- 断言 4：个人备选私有 Banner 仅本人可见，公开比分板准确
local score = RoomInstance:getBanner("@[tfj_score]")
assert(score[1] == 0 and score[2] == 4 and score[3] == 0 and score[4] == 4)
assert(Fk.qml_marks["tfj_score"].how_to_show("tfj_score", score):find("余4将"))
for seat = 1, 4 do
  local b = RoomInstance:getBanner("@[private]&tfj_rsv_" .. seat)
  assert(b and #b.value == 2 and #b.players == 1 and b.players[1] == RoomInstance.players[seat].id)
end
print("[PASS] 4/7 Draft (3 rounds) + assign deputy + blind order + private banners verified.")

-- 断言 5：属性严格随主将 & 双同名技能镜像克隆（开局 + 隐藏子技能 + 中途动态获技）
local tfj = require "packages.tuifujiang.pkg.gamemodes.tfj_util"
local pTest = RoomInstance.players[1]
pTest.tag["tfj_deputy"] = "ma_chao_v2"
pTest.tag["tfj_deputy_base_skills"] = tfj.extractDeputyBaseSkills("ma_chao_v2")
assert(not table.contains(pTest.tag["tfj_deputy_base_skills"], "lord_skill"), "Lord skill must be excluded")
tfj.applyMainAndDeputy(RoomInstance, pTest, "ma_chao_v1", "ma_chao_v2", false)

assert(pTest.maxHp == 4 and pTest.hp == 4 and pTest.kingdom == "wei" and pTest.gender == General.Male and pTest.shield == 0,
  "Attributes must strictly follow main general only!")
assert(pTest:hasSkill("yiji") and pTest:hasSkill("tfj_dup__yiji"),
  "Duplicate skill 'yiji' must coexist as 'yiji' and 'tfj_dup__yiji'!")
assert(pTest:hasSkill("#yiji_sub") and pTest:hasSkill("#tfj_dup__yiji_sub"),
  "Hidden duplicate skill must retain leading '#'!")
assert(Fk.skills["#tfj_dup__yiji_sub"].visible == false, "Hidden dup skill must stay invisible!")
assert(Fk:translate("tfj_dup__yiji", "zh_CN") == "遗计(副)", "Dup skill translation mismatch!")

-- 模拟客户端首次读取未注册的镜像技能（验证 Engine:addSkill 先读后写时重入保护生效、不发生 C stack overflow）
assert(rawget(Fk.skills, "tfj_dup__lazy_client_test") == nil)
local lazySk = Fk.skills["tfj_dup__lazy_client_test"]
assert(lazySk ~= nil and lazySk.name == "tfj_dup__lazy_client_test",
  "Client lazy-loading dup skill via __index must succeed without stack overflow!")

-- 中途动态获技重定向（副将原名持有 jianxiong，主将中途获技 jianxiong）
pTest.tag["tfj_deputy"] = "gen_3"
pTest.tag["tfj_deputy_base_skills"] = tfj.extractDeputyBaseSkills("gen_3")
tfj.applyMainAndDeputy(RoomInstance, pTest, "gen_4", "gen_3", false)
assert(pTest:hasSkill("jianxiong") and not pTest:hasSkill("tfj_dup__jianxiong"))
RoomInstance:handleAddLoseSkills(pTest, "jianxiong")
assert(pTest:hasSkill("jianxiong") and pTest:hasSkill("tfj_dup__jianxiong"),
  "Mid-game acquired duplicate skill must trigger hook and clone tfj_dup__jianxiong!")
-- 移除主将技能时保留原名归还副将侧
RoomInstance:handleAddLoseSkills(pTest, "-jianxiong")
assert(pTest:hasSkill("jianxiong") and not pTest:hasSkill("tfj_dup__jianxiong"),
  "Removing one copy must remove dup copy and keep base name intact!")
print("[PASS] 5/7 Main-only attributes & dual duplicate-skill cloning/hook verified.")

-- 断言 6：规则技能先后手修正与回合内死亡终止
local p1 = RoomInstance.players[1]
local p4 = RoomInstance.players[4]
local effDrawN, effDrawInit, effBeforeGO, effBury
for _, eff in ipairs(ruleSkill.related_skills) do
  if eff.event == fk.DrawNCards then effDrawN = eff end
  if eff.event == fk.DrawInitialCards then effDrawInit = eff end
  if eff.event == fk.BeforeGameOverJudge then effBeforeGO = eff end
  if eff.event == fk.BuryVictim then effBury = eff end
end
logic.event_recorder[GameEvent.Turn] = { {} }
local dn = { n = 2 }
assert(effDrawN.can_refresh(nil, fk.DrawNCards, p1, p1, dn))
effDrawN.on_refresh(nil, fk.DrawNCards, p1, p1, dn)
assert(dn.n == 1, "Seat 1 must draw 1 fewer card on first turn")

logic.event_recorder[GameEvent.Turn] = {}
local di = { num = 4 }
assert(effDrawInit.can_refresh(nil, fk.DrawInitialCards, p4, p4, di))
effDrawInit.on_refresh(nil, fk.DrawInitialCards, p4, p4, di)
assert(di.num == 5, "Seat 4 must start with 5 cards")
print("[PASS] 6/7 First-turn draw -1 and seat-4 initial hand +1 verified.")

-- 断言 7：阵亡换将、跨命刷新（含 -noclear 技能标记清除与独立 GameStart 事件）、压底借命、AOE 双死与第 5 杀判胜
local p3 = RoomInstance.players[3]
p1.tag["tfj_reserve"] = { "gen_5", "gen_6" }
p3.tag["tfj_reserve"] = { "gen_7", "gen_8" }
p1.tag["tfj_deputy"] = "gen_3"
p1.tag["tfj_deputy_base_skills"] = tfj.extractDeputyBaseSkills("gen_3")
RoomInstance:setTag("tfj_deaths_cool", 0)
RoomInstance:setTag("tfj_pending_swaps_cool", 0)
p1.skillUsedHistory["jianxiong"] = 1
RoomInstance:setPlayerMark(p1, "_tfj_first_turn_draw-noclear", 1)
RoomInstance:setPlayerMark(p1, "@fake_wake-noclear", 1)
RoomInstance:setPlayerMark(p1, "_deputy_stack-noclear", 3)

local gameStartCostVerified = false
do
  local jxSkel = Fk.skill_skels["jianxiong"]
  if jxSkel and type(jxSkel.effects) == "table" then
    local gsEff = TriggerSkill:new("#jianxiong_gs_test")
    gsEff.event = fk.GameStart
    gsEff.skeleton = jxSkel
    gsEff.triggerable = function(self, ev)
      assert(type(ev) == "table" and type(ev.setCostData) == "function" and type(ev.setSkillData) == "function",
        "GameStart trigger must receive a clean event object with setCostData & setSkillData!")
      return true
    end
    gsEff.doCost = function(self, ev)
      ev:setCostData(self, "clean_gs_payload")
      assert(ev:getCostData(self) == "clean_gs_payload", "GameStart cost_data roundtrip failed!")
      ev:setSkillData(self, "cancel_cost", true)
      assert(ev:isCancelCost(self) == true, "GameStart cancel_cost / setSkillData roundtrip failed!")
      gameStartCostVerified = true
    end
    table.insert(jxSkel.effects, gsEff)
  end
end

local function killOne(victim, isOwnTurn)
  victim.dead = true
  RoomInstance.current = isOwnTurn and victim or RoomInstance.players[2]
  local turnEv = makeMockEvent(GameEvent.Turn, nil)
  local dmgEv = makeMockEvent(GameEvent.Damage, turnEv)
  local deathEv = makeMockEvent(GameEvent.Death, dmgEv)
  logic.current_event = deathEv
  effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, victim, victim, {})
  local w = mode:getWinner(victim)
  if w ~= "" then return w, turnEv end
  effBury.on_refresh(nil, fk.BuryVictim, victim, victim, { damage = true })
  if isOwnTurn then
    turnEv:runCleaners()
  else
    dmgEv:runCleaners()
  end
  return "", turnEv
end

-- 第 1 杀（自身回合内死亡 -> 对齐老血战，不调用 shutdown()，通过 turnEvent cleaner 换上 gen_5，摸 4 张不重复且牌堆严格减 4）
local pileBeforeSwap = #RoomInstance.draw_pile
local w1, turn1 = killOne(p1, true)
assert(w1 == "" and turn1.shutdown_called == false, "Own-turn death should NOT call turnEvent:shutdown() (align bloodybattle)!")
assert(p1.general == "gen_5" and p1.dead == false and p1.skillUsedHistory["jianxiong"] == nil)
assert(p1:getMark("@fake_wake-noclear") == 0 and p1:getMark("_deputy_stack-noclear") == 0,
  "Skill -noclear marks MUST be cleared on swap!")
assert(p1:getMark("_tfj_first_turn_draw-noclear") == 1,
  "Mode internal _tfj_first_turn_draw-noclear mark MUST be preserved across swaps!")
assert(gameStartCostVerified == true, "Swap must trigger GameStart skill with a clean isolated event instance!")
assert(#p1.hand == 4, "Swapped general must draw 4 initial cards!")
assert(#RoomInstance.draw_pile == pileBeforeSwap - 4,
  "draw_pile must shrink by 4 after swap draw! Expected " .. (pileBeforeSwap - 4) .. ", got " .. #RoomInstance.draw_pile)
for _, cid in ipairs(p1.hand) do
  assert(not table.contains(RoomInstance.draw_pile, cid),
    "Drawn card id " .. tostring(cid) .. " MUST be removed from RoomInstance.draw_pile!")
end
local nextDraw = RoomInstance:getNCards(2)
for _, cid in ipairs(nextDraw) do
  assert(not table.contains(p1.hand, cid),
    "Subsequent draw must NOT return duplicate card id " .. tostring(cid) .. "!")
end

-- 第 2 杀 -> 换上 gen_6
local w2 = killOne(p1, false)
assert(w2 == "" and p1.general == "gen_6")

-- 第 3 杀（p1 自己死光 -> 必须精准借走队友 p3 压底 gen_8，保留次发 gen_7！）
local w3 = killOne(p1, false)
assert(w3 == "" and p1.general == "gen_8", "Must borrow teammate's BOTTOM reserve (gen_8)!")
assert(#p3.tag["tfj_reserve"] == 1 and p3.tag["tfj_reserve"][1] == "gen_7")
-- 断言备选为空时清理私有 Banner 传 0 而非 nil（已在 setBanner Mock 中断言）
p3.tag["tfj_reserve"] = {}
tfj.updateBanners(RoomInstance)
assert(RoomInstance:getBanner("@[private]&tfj_rsv_3") == nil)

-- AOE 双死并发验证：此时冷方只剩 1 张备选（p3 的 gen_7）
p3.tag["tfj_reserve"] = { "gen_7" }
p1.dead = true
p3.dead = true
RoomInstance.current = RoomInstance.players[2]
local tEv = makeMockEvent(GameEvent.Turn, nil)
local dEv = makeMockEvent(GameEvent.Damage, tEv)
logic.current_event = makeMockEvent(GameEvent.Death, dEv)
effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, p1, p1, {})
assert(mode:getWinner(p1) == "", "4th death still has 1 reserve available")
effBury.on_refresh(nil, fk.BuryVictim, p1, p1, { damage = true })
-- 第 2 人（p3）在 p1 尚未 runCleaners 时进入 GameOverJudge，必须精准扣除 pending 判暖方胜！
effBeforeGO.on_refresh(nil, fk.BeforeGameOverJudge, p3, p3, {})
local w5 = mode:getWinner(p3)
assert(type(w5) == "table" and #w5 == 2 and w5[1].role:startsWith("warm"),
  "5th death (AOE double-kill) must immediately declare warm team winner!")

print("[PASS] 7/7 Swap, own-turn cleaner, draw_pile deduction, banner=0, deputy refresh, borrow bottom, AOE double-kill & 5th-kill win verified.")
print("ALL_STAGE2_TESTS_PASSED")

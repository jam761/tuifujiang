-- SPDX-License-Identifier: GPL-3.0-or-later

local tfj_dup = require "packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"
local tfj_pool = require "packages.tuifujiang.pkg.gamemodes.tfj_pool"
local tfj_stats = require "packages.tuifujiang.pkg.gamemodes.tfj_stats"

local tfj = {}

-- 自定义登场时机事件：分发起始手牌前触发（用于“亮将后/登场时”类技能）
---@class TfjGeneralDebutSpec
---@field public who ServerPlayer @ 登场角色
---@field public is_swap boolean @ 是否为阵亡换将登场

---@class tfj.GeneralDebutData: TfjGeneralDebutSpec, TriggerData
tfj.GeneralDebutData = TriggerData:subclass("TfjGeneralDebutData")

---@class tfj.GeneralDebutTE: TriggerEvent
---@field public data tfj.GeneralDebutData
tfj.GeneralDebutTE = TriggerEvent:subclass("TfjGeneralDebutEvent")

---@class tfj.AfterGeneralDebut: tfj.GeneralDebutTE
tfj.AfterGeneralDebut = tfj.GeneralDebutTE:subclass("tfj.AfterGeneralDebut")

---@param player Player|ServerPlayer
---@return "cool"|"warm"
function tfj.getTeam(player)
  if player and type(player.role) == "string" and player.role:startsWith("cool") then
    return "cool"
  end
  return "warm"
end

---@param room Room
---@param player ServerPlayer
---@return ServerPlayer?
function tfj.getTeammate(room, player)
  local team = tfj.getTeam(player)
  for _, p in ipairs(room.players) do
    if p ~= player and tfj.getTeam(p) == team then
      return p
    end
  end
  return nil
end

---@param room Room
---@param team "cool"|"warm"
---@return ServerPlayer?
function tfj.getTeamMarshal(room, team)
  local targetRole = team .. "_marshal"
  for _, p in ipairs(room.players) do
    if p.role == targetRole then
      return p
    end
  end
  for _, p in ipairs(room.players) do
    if tfj.getTeam(p) == team then
      return p
    end
  end
  return nil
end

--- 读取房间变体配置（缺省全部回退标准默认规则）
---@param room Room?
---@return "personal"|"shared"
function tfj.getReserveOwner(room)
  if room and room:getSettings("tfjReserveOwner") == "tfj_owner_shared" then
    return "shared"
  end
  return "personal"
end

---@param room Room?
---@return "fixed"|"marshal"|"self"
function tfj.getDeployMethod(room)
  local v = room and room:getSettings("tfjDeployMethod") or nil
  if v == "tfj_deploy_marshal" then
    return "marshal"
  elseif v == "tfj_deploy_self" then
    return "self"
  end
  return "fixed"
end

---@param room Room?
---@return integer
function tfj.getReservePerPlayer(room)
  local v = room and room:getSettings("tfjReserveCount") or nil
  if v == "tfj_rsv_1" then
    return 1
  elseif v == "tfj_rsv_3" then
    return 3
  end
  return 2
end

---@param room Room?
---@return "none"|"view"|"all"
function tfj.getBuddyMode(room)
  local v = room and room:getSettings("tfjBuddyHand") or nil
  if v == "tfj_buddy_view" then
    return "view"
  elseif v == "tfj_buddy_all" then
    return "all"
  end
  return "none"
end

--- 获取本局生效的选将时长（自定义真选将时长高于默认时覆盖，最高 1800 秒）
---@param room Room?
---@return integer
function tfj.getGeneralTimeout(room)
  if not room then return 15 end
  local base = tonumber(room:getSettings("generalTimeout")) or 0
  local extra = tonumber(room:getSettings("tfjMoreGeneralTimeout")) or 0
  local val = math.max(base, extra)
  if val > 1800 then val = 1800 end
  return val
end

--- 触发登场时机并桥接王者之战/血战专属子包监听的 HX.BloodyBattleSwap 事件
---@param room Room
---@param player ServerPlayer
---@param isSwap boolean
---@param tevent? any
function tfj.triggerGeneralDebut(room, player, isSwap, tevent)
  room.logic:trigger(tfj.AfterGeneralDebut, player, { who = player, is_swap = isSwap })
  local ok_hx, HX = pcall(require, "packages.bloodybattle.hxfs")
  if ok_hx and type(HX) == "table" and HX.BloodyBattleSwap then
    room.logic:trigger(HX.BloodyBattleSwap, player, { who = player, tevent = tevent or {} })
  end
end

--- 从可用将池随机抽取指定数量武将
--- 默认使用推荐将池（王者之战）；允许同名但不同技能组的异构武将（general.name 不同）同时入选
---@param room Room
---@param num integer
---@return string[]
function tfj.getGenerals(room, num)
  local pool = tfj_pool.getCandidateGenerals(room, num)

  local blockSameTrueName = room and room:getSettings("NoSameGeneral") or false
  local seenNames = {}
  local seenTrueNames = {}
  local candidates = {}

  for _, gn in ipairs(pool) do
    local g = Fk.generals[gn]
    if g and not g.hidden and not g.total_hidden and not seenNames[g.name] then
      if not blockSameTrueName or not seenTrueNames[g.trueName] then
        seenNames[g.name] = true
        seenTrueNames[g.trueName] = true
        table.insert(candidates, g.name)
      end
    end
  end

  room:shuffleTable(candidates)
  if #candidates <= num then
    return candidates
  end
  return table.slice(candidates, 1, num + 1)
end

--- 提取副将固有基础技能列表（排除主公技）
---@param deputyName string
---@return string[]
function tfj.extractDeputyBaseSkills(deputyName)
  local g = Fk.generals[deputyName]
  if not g then
    return {}
  end
  local ret = {}
  for _, sname in ipairs(g:getSkillNameList(false)) do
    local sk = Fk.skills[sname]
    if sk and not sk:hasTag(Skill.Lord) then
      table.insert(ret, sname)
    end
  end
  return ret
end

--- 获取某阵营当前真实可用备选主将数（扣除同事件内待换将占位，防止 AOE 多杀漏判胜负）
---@param room Room
---@param team "cool"|"warm"
---@return integer
function tfj.getTeamAvailableReserveCount(room, team)
  local total = tfj.getTeamReserveCount(room, team)
  local pending = room:getTag("tfj_pending_swaps_" .. team) or 0
  return math.max(0, total - pending)
end

--- 统计某阵营当前物理剩余备选主将总数（未扣 pending，用于展示）
---@param room Room
---@param team "cool"|"warm"
---@return integer
function tfj.getTeamReserveCount(room, team)
  if tfj.getReserveOwner(room) == "shared" then
    local list = room:getTag("tfj_shared_reserve_" .. team)
    return type(list) == "table" and #list or 0
  end
  local total = 0
  for _, p in ipairs(room.players) do
    if tfj.getTeam(p) == team then
      local rsv = p.tag and p.tag["tfj_reserve"] or nil
      if type(rsv) == "table" then
        total = total + #rsv
      end
    end
  end
  return total
end

--- 刷新左上角公开比分板与私有备选 Banner（个人仅本人/主帅可见；共享仅本队可见）
---@param room Room
function tfj.updateBanners(room)
  local coolDeaths = room:getTag("tfj_deaths_cool") or 0
  local warmDeaths = room:getTag("tfj_deaths_warm") or 0
  local coolRem = tfj.getTeamReserveCount(room, "cool")
  local warmRem = tfj.getTeamReserveCount(room, "warm")

  -- 冷方得分 = 暖方阵亡数；暖方得分 = 冷方阵亡数
  room:setBanner("@[tfj_score]", { warmDeaths, coolRem, coolDeaths, warmRem })

  if tfj.getReserveOwner(room) == "shared" then
    -- 清理旧个人 Banner（仅在存在时清除，减少冗余广播）
    for seat = 1, 4 do
      local pKey = "@[private]&tfj_rsv_" .. seat
      if room:getBanner(pKey) ~= nil then
        room:setBanner(pKey, 0)
      end
    end
    local coolIds, warmIds = {}, {}
    for _, p in ipairs(room.players) do
      if tfj.getTeam(p) == "cool" then
        table.insert(coolIds, p.id)
      else
        table.insert(warmIds, p.id)
      end
    end
    local coolShared = room:getTag("tfj_shared_reserve_cool") or {}
    local warmShared = room:getTag("tfj_shared_reserve_warm") or {}
    if #coolShared > 0 then
      room:setBanner("@[private]&tfj_cool_rsv", {
        value = table.simpleClone(coolShared),
        players = coolIds,
      })
    elseif room:getBanner("@[private]&tfj_cool_rsv") ~= nil then
      room:setBanner("@[private]&tfj_cool_rsv", 0)
    end
    if #warmShared > 0 then
      room:setBanner("@[private]&tfj_warm_rsv", {
        value = table.simpleClone(warmShared),
        players = warmIds,
      })
    elseif room:getBanner("@[private]&tfj_warm_rsv") ~= nil then
      room:setBanner("@[private]&tfj_warm_rsv", 0)
    end
    return
  end

  -- 个人备选模式：清理旧共享 Banner
  if room:getBanner("@[private]&tfj_cool_rsv") ~= nil then
    room:setBanner("@[private]&tfj_cool_rsv", 0)
  end
  if room:getBanner("@[private]&tfj_warm_rsv") ~= nil then
    room:setBanner("@[private]&tfj_warm_rsv", 0)
  end

  local cmd1v1 = room:getSettings("tfjCommand1v1") and true or false
  -- 个人备选默认仅本人可见（队友与对手均不可见；统率模式下真人主帅可查看受控 AI 队友备选）
  for _, p in ipairs(room.players) do
    local seat = p.seat
    if seat and seat > 0 then
      local key = "@[private]&tfj_rsv_" .. seat
      local rsv = p.tag and p.tag["tfj_reserve"] or {}
      if #rsv > 0 then
        local visPlayers = { p.id }
        if cmd1v1 and p.id < 0 then
          local marshal = tfj.getTeamMarshal(room, tfj.getTeam(p))
          if marshal and marshal.id > 0 and marshal.id ~= p.id then
            table.insert(visPlayers, marshal.id)
          end
        end
        room:setBanner(key, {
          value = table.simpleClone(rsv),
          players = visPlayers,
        })
      else
        room:setBanner(key, 0)
      end
    end
  end
end

local function skillMatchesKingdom(skillName, kingdom)
  local sk = Fk.skills[skillName]
  if not sk then return false end
  if sk:hasTag(Skill.Lord) then return false end
  if sk:hasTag(Skill.AttachedKingdom) then
    local skel = sk:getSkeleton()
    local allowed = skel and skel.attached_kingdom or {}
    return table.contains(allowed, kingdom)
  end
  return true
end

local TFJ_PERSISTENT_MARKS = {
  ["_tfj_first_turn_draw-noclear"] = true,
}

local function makeCleanTriggerEvent(room, player, evCls)
  if type(evCls) == "table" and type(evCls.new) == "function"
      and (type(evCls.isSubclassOf) ~= "function" or (TriggerEvent and evCls:isSubclassOf(TriggerEvent))) then
    local ok, inst = pcall(evCls.new, evCls, room, player, nil)
    if ok and inst and type(inst.setSkillData) == "function" then
      return inst
    end
  end
  local skillData = {}
  return {
    event = evCls,
    room = room,
    target = player,
    data = nil,
    skill_data = skillData,
    finished_skills = {},
    invoked_times = {},
    setSkillData = function(self, sk, k, v)
      local name = type(sk) == "table" and sk.name or tostring(sk)
      skillData[name] = skillData[name] or {}
      skillData[name][k] = v
    end,
    getSkillData = function(self, sk, k)
      local name = type(sk) == "table" and sk.name or tostring(sk)
      return skillData[name] and skillData[name][k]
    end,
    setCostData = function(self, sk, v) self:setSkillData(sk, "cost_data", v) end,
    getCostData = function(self, sk) return self:getSkillData(sk, "cost_data") end,
    isCancelCost = function(self, sk) return not not self:getSkillData(sk, "cancel_cost") end,
    breakCheck = function() return false end,
  }
end

--- 严格按主将面板设置属性并装载主副将技能（同名技能自动克隆镜像副本实现独立双份生效）
---@param room Room
---@param player ServerPlayer
---@param mainName string
---@param deputyName string
---@param isInitial boolean @ 是否为开局首次挂载
function tfj.applyMainAndDeputy(room, player, mainName, deputyName, isInitial)
  local mainGen = Fk.generals[mainName] or Fk.generals["sunce"] or Fk.generals["blank_shibing"]
  player.tag = player.tag or {}
  player.tag["tfj_rebuilding"] = true

  -- 1. 若为阵亡换将重生：彻底卸载旧技能、清空历史/残留永久标记与恢复栏位
  if not isInitial then
    local curSkills = {}
    for _, s in ipairs(player.player_skills or {}) do
      table.insert(curSkills, s.name)
    end
    if #curSkills > 0 then
      room:handleAddLoseSkills(player, "-" .. table.concat(curSkills, "|-"), nil, false, true)
    end

    -- 清除 bury() 跳过的技能 -noclear 永久标记（保留模式内部持久标记），确保副将觉醒/记录型技能彻底刷新且不污染新主将
    if type(player.mark) == "table" then
      local marksToClear = {}
      for markName, markVal in pairs(player.mark) do
        if type(markName) == "string" and not TFJ_PERSISTENT_MARKS[markName] and markVal ~= 0 then
          table.insert(marksToClear, markName)
        end
      end
      for _, markName in ipairs(marksToClear) do
        if type(room.setPlayerMark) == "function" then
          room:setPlayerMark(player, markName, 0)
        else
          player.mark[markName] = nil
        end
      end
    end

    -- 清空旧技能与副将基础技能的历史次数（服务端+客户端同步归零，确保限定技/觉醒技刷新）
    local resetSet = {}
    for _, sn in ipairs(curSkills) do
      resetSet[sn] = true
    end
    for _, sn in ipairs(player.tag["tfj_deputy_base_skills"] or {}) do
      resetSet[sn] = true
      local dupSn = tfj_dup.toDupName(sn)
      if rawget(Fk.skills, dupSn) ~= nil or (player.skillUsedHistory and player.skillUsedHistory[dupSn] ~= nil) then
        resetSet[dupSn] = true
      end
    end
    for sn, _ in pairs(resetSet) do
      -- 只传技能名（num/scope 均留空）才会清空全部 4 个时段与分支历史并同步客户端
      player:setSkillUseHistory(sn)
    end
    player:setSkillUseHistory("")
    player:setCardUseHistory("")

    room:resumePlayerArea(player, {
      Player.WeaponSlot,
      Player.ArmorSlot,
      Player.OffensiveRideSlot,
      Player.DefensiveRideSlot,
      Player.TreasureSlot,
      Player.JudgeSlot,
    })
    player:reset()
  end

  -- 2. 属性 100% 严格只随主将（不与副将折半或混杂）
  local kingdom = player.kingdom
  if not isInitial then
    kingdom = mainGen.kingdom
    local allKingdoms = {}
    if mainGen.subkingdom then
      allKingdoms = { mainGen.kingdom, mainGen.subkingdom }
    else
      allKingdoms = Fk:getKingdomMap(mainGen.kingdom)
    end
    if #allKingdoms > 0 then
      kingdom = room:askToChoice(player, {
        choices = allKingdoms,
        skill_name = "AskForKingdom",
        prompt = "#ChooseInitialKingdom",
      })
    end
  end

  local maxHp = mainGen.fixMaxHp or mainGen.maxHp
  local hp = math.min(maxHp, mainGen.hp)
  local shield = math.min(mainGen.shield or 0, 5)

  player.general = mainName
  player.deputyGeneral = deputyName
  player.gender = mainGen.gender
  player.kingdom = kingdom
  player.maxHp = maxHp
  player.hp = hp
  player.shield = shield

  if not isInitial then
    if player.dead then
      room:revivePlayer(player, false, "tfj_swap")
      table.sort(room.alive_players, function(a, b)
        return a.seat < b.seat
      end)
    end
    if player.phase ~= Player.NotActive then
      player.phase = Player.NotActive
      room:broadcastProperty(player, "phase")
    end
    -- revivePlayer 会将 hp 设回 maxHp，这里严格按主将面板值再次同步
    player.maxHp = maxHp
    player.hp = hp
    player.shield = shield
    room:broadcastProperty(player, "general")
    room:broadcastProperty(player, "deputyGeneral")
    room:broadcastProperty(player, "gender")
    room:broadcastProperty(player, "kingdom")
    room:broadcastProperty(player, "maxHp")
    room:broadcastProperty(player, "hp")
    room:broadcastProperty(player, "shield")
  end

  -- 3. 组装主将技能 + 副将技能（同名时副将侧自动克隆镜像副本 tfj_dup__<skill>）
  local mainSkills = {}
  local mainSet = {}
  for _, sn in ipairs(mainGen:getSkillNameList(false)) do
    if skillMatchesKingdom(sn, player.kingdom) and not mainSet[sn] then
      mainSet[sn] = true
      table.insert(mainSkills, sn)
    end
  end

  local toAdd = {}
  for _, sn in ipairs(mainSkills) do
    table.insert(toAdd, sn)
  end

  local activeMap = {}
  for _, ds in ipairs(player.tag["tfj_deputy_base_skills"] or {}) do
    if skillMatchesKingdom(ds, player.kingdom) then
      if mainSet[ds] then
        local dupName = tfj_dup.toDupName(ds)
        if tfj_dup.ensureDupSkill(ds) then
          activeMap[ds] = dupName
          table.insert(toAdd, dupName)
        end
      else
        activeMap[ds] = ds
        table.insert(toAdd, ds)
      end
    end
  end
  player.tag["tfj_active_deputy_map"] = activeMap

  if #toAdd > 0 then
    room:handleAddLoseSkills(player, table.concat(toAdd, "|"), nil, false, isInitial)
  end

  player.tag["tfj_rebuilding"] = false
end

--- 分发新登场主将的起始手牌（不触发摸牌阶段外额外摸牌技能）
---@param room Room
---@param player ServerPlayer
---@param n integer
---@return integer[]
function tfj.drawInitialCards(room, player, n)
  if n <= 0 then
    return {}
  end
  if #room.draw_pile < n then
    room:shuffleDrawPile()
    if #room.draw_pile < n then
      room:sendLog { type = "#NoCardDraw", toast = true }
      room:gameOver("")
      return {}
    end
  end

  local cardIds = room:getNCards(n)
  player:addCards(Player.Hand, cardIds)
  for _, id in ipairs(cardIds) do
    Fk:filterCard(id, player)
  end

  local move_to_notify = {
    moveInfo = {},
    to = player,
    toArea = Card.PlayerHand,
    moveReason = fk.ReasonDraw,
    skillName = "BloodyBattleSwap",
  }
  for _, id in ipairs(cardIds) do
    table.insert(move_to_notify.moveInfo, {
      cardId = id,
      fromArea = room:getCardArea(id),
    })
  end
  room:notifyMoveCards(nil, { move_to_notify })

  for _, id in ipairs(cardIds) do
    table.removeOne(room.draw_pile, id)
    room:setCardArea(id, Card.PlayerHand, player.id)
  end
  room:syncDrawPile()
  return cardIds
end

--- 在“主帅选将”或“本人选将”模式下从备选池中挑选接替主将，并从 pool 中原地移除
---@param room Room
---@param victim ServerPlayer
---@param pool string[]
---@param deployMethod "marshal"|"self"
---@param promptKey string
---@return string
local function chooseReserveGeneral(room, victim, pool, deployMethod, promptKey)
  if #pool <= 1 then
    return table.remove(pool, 1)
  end

  local chooser = victim
  if deployMethod == "marshal" then
    chooser = tfj.getTeamMarshal(room, tfj.getTeam(victim)) or victim
  elseif deployMethod == "self" and room:getSettings("tfjCommand1v1") and chooser.id < 0 then
    local marshal = tfj.getTeamMarshal(room, tfj.getTeam(victim))
    if marshal and marshal.id > 0 then
      chooser = marshal
    end
  end

  if chooser.id < 0 then
    return table.remove(pool, 1)
  end

  local req = Request:new({ chooser }, "AskForGeneral")
  req.focus_text = "tfj_choose_swap_focus"
  req.timeout = tfj.getGeneralTimeout(room)
  req:setData(chooser, { pool, 1, true, false, "askForGeneralsChosen", promptKey })
  req:setDefaultReply(chooser, { pool[1] })
  req:ask()

  local res = req:getResult(chooser)
  local picked = type(res) == "table" and res[1] or res
  if type(picked) ~= "string" or not table.contains(pool, picked) then
    picked = pool[1]
  end
  table.removeOne(pool, picked)
  return picked
end

tfj.SwapEventName = "TfjSwapEvent"

Fk:addGameEvent(tfj.SwapEventName, nil, function(self)
  local spec = self.data
  local room = self.room
  local player = spec.who
  local tevent = spec.tevent

  local team = tfj.getTeam(player)
  local pendingKey = "tfj_pending_swaps_" .. team
  room:setTag(pendingKey, math.max(0, (room:getTag(pendingKey) or 0) - 1))

  local owner = tfj.getReserveOwner(room)
  local deploy = tfj.getDeployMethod(room)
  local nextMain = nil
  local isBorrow = false

  if owner == "shared" then
    local sharedKey = "tfj_shared_reserve_" .. team
    local sharedPool = room:getTag(sharedKey) or {}
    if #sharedPool == 0 then
      room:gameOver(player:getEnemies(true))
      return
    end
    if deploy == "fixed" then
      nextMain = table.remove(sharedPool, 1)
    else
      nextMain = chooseReserveGeneral(room, player, sharedPool, deploy, "#tfj_choose_shared_swap:::seat#" .. player.seat)
    end
    room:setTag(sharedKey, sharedPool)
    room:sendLog {
      type = "#TfjSwapShared",
      from = player.id,
      arg = nextMain,
    }
  else
    -- 个人备选：优先自己备选；死光则借用队友备选（固定排将严格取压底最后顺位）
    local myReserve = player.tag and player.tag["tfj_reserve"] or {}
    if #myReserve > 0 then
      if deploy == "fixed" then
        nextMain = table.remove(myReserve, 1)
      else
        nextMain = chooseReserveGeneral(room, player, myReserve, deploy, "#tfj_choose_self_swap:::seat#" .. player.seat)
      end
      player.tag["tfj_reserve"] = myReserve
      room:sendLog {
        type = "#TfjSwapSelf",
        from = player.id,
        arg = nextMain,
      }
    else
      local mate = tfj.getTeammate(room, player)
      local mateReserve = mate and mate.tag and mate.tag["tfj_reserve"] or {}
      if #mateReserve > 0 then
        isBorrow = true
        if deploy == "fixed" then
          nextMain = table.remove(mateReserve, #mateReserve)
        else
          nextMain = chooseReserveGeneral(room, player, mateReserve, deploy, "#tfj_choose_borrow_swap:::seat#" .. player.seat)
        end
        mate.tag["tfj_reserve"] = mateReserve
        room:sendLog {
          type = "#TfjBorrowLife",
          from = player.id,
          to = { mate.id },
          arg = nextMain,
          toast = true,
        }
      else
        -- 本人及队友均无可用备选，立即判对方阵营获胜
        room:gameOver(player:getEnemies(true))
        return
      end
    end
  end

  tfj.updateBanners(room)
  tfj_stats.recordMainDebut(room, team, nextMain, player.seat, isBorrow)

  local deputyName = player.tag and player.tag["tfj_deputy"] or ""
  tfj.applyMainAndDeputy(room, player, nextMain, deputyName, false)

  -- 严格按规则 4.3 顺序结算：
  -- 1. 分发起始手牌前：亮将后 / 登场时时机（同步桥接 HX.BloodyBattleSwap）
  tfj.triggerGeneralDebut(room, player, true, tevent)

  -- 2. 分发 4 张起始手牌
  local drawData = DrawInitialData:new { num = 4 }
  room.logic:trigger(fk.DrawInitialCards, player, drawData)
  drawData.cards = tfj.drawInitialCards(room, player, drawData.num)
  room.logic:trigger(fk.AfterDrawInitialCards, player, drawData)

  -- 3. 分发起始手牌后：对新主将与刷新后的副将触发一次“游戏开始时”技能
  local skillsSnapshot = table.simpleClone(player.player_skills or {})
  for _, sk in ipairs(skillsSnapshot) do
    if player.dead then break end
    local skel = sk:getSkeleton()
    if skel and type(skel.effects) == "table" then
      for _, eff in ipairs(skel.effects) do
        if player.dead then break end
        if eff:isInstanceOf(TriggerSkill) and (eff.event == fk.GameStart or eff.event == fk.GamePrepared) then
          xpcall(function()
            local startEv = makeCleanTriggerEvent(room, player, eff.event)
            if eff:triggerable(startEv, player, player, nil) then
              return eff:doCost(startEv, player, player, nil)
            end
          end, function(err)
            fk.qWarning("[tuifujiang] GameStart trigger error: " .. tostring(err))
            return tostring(err)
          end)
        end
      end
    end
  end
end)

---@param player ServerPlayer
---@param tevent any
function tfj.doSwap(player, tevent)
  local event = GameEvent[tfj.SwapEventName]:create({
    who = player,
    tevent = tevent,
  })
  local _, ret = event:exec()
  return ret
end

return tfj

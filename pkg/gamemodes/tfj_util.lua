-- SPDX-License-Identifier: GPL-3.0-or-later

local tfj_dup = require "packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"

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

--- 从可用将池随机抽取指定数量武将
--- 规则：默认允许同名但不同技能组的异构武将（general.name 不同）同时入选
---@param room Room
---@param num integer
---@return string[]
function tfj.getGenerals(room, num)
  local pool = room.general_pile
  if not pool or #pool == 0 then
    pool = table.map(Fk:getAllGenerals(), Util.NameMapper)
  end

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
  local total = 0
  for _, p in ipairs(room.players) do
    if tfj.getTeam(p) == team then
      local rsv = p.tag and p.tag["tfj_reserve"] or nil
      if type(rsv) == "table" then
        total = total + #rsv
      end
    end
  end
  local pending = room:getTag("tfj_pending_swaps_" .. team) or 0
  return math.max(0, total - pending)
end

--- 统计某阵营当前物理剩余备选主将总数（未扣 pending，用于展示）
---@param room Room
---@param team "cool"|"warm"
---@return integer
function tfj.getTeamReserveCount(room, team)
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

--- 刷新左上角公开比分板与个人私有备选 Banner（仅本人可见）
---@param room Room
function tfj.updateBanners(room)
  local coolDeaths = room:getTag("tfj_deaths_cool") or 0
  local warmDeaths = room:getTag("tfj_deaths_warm") or 0
  local coolRem = tfj.getTeamReserveCount(room, "cool")
  local warmRem = tfj.getTeamReserveCount(room, "warm")

  -- 冷方得分 = 暖方阵亡数；暖方得分 = 冷方阵亡数
  room:setBanner("@[tfj_score]", { warmDeaths, coolRem, coolDeaths, warmRem })

  -- 个人备选默认仅本人可见（队友与对手均不可见）
  for _, p in ipairs(room.players) do
    local seat = p.seat
    if seat and seat > 0 then
      local key = "@[private]&tfj_rsv_" .. seat
      local rsv = p.tag and p.tag["tfj_reserve"] or {}
      if #rsv > 0 then
        room:setBanner(key, {
          value = table.simpleClone(rsv),
          players = { p.id },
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

  -- 1. 若为阵亡换将重生：彻底卸载旧技能、清空历史与恢复栏位
  if not isInitial then
    local curSkills = {}
    for _, s in ipairs(player.player_skills or {}) do
      table.insert(curSkills, s.name)
    end
    if #curSkills > 0 then
      room:handleAddLoseSkills(player, "-" .. table.concat(curSkills, "|-"), nil, false, true)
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
    skillName = "tfj_swap",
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

tfj.SwapEventName = "TfjSwapEvent"

Fk:addGameEvent(tfj.SwapEventName, nil, function(self)
  local spec = self.data
  local room = self.room
  local player = spec.who
  local tevent = spec.tevent

  local team = tfj.getTeam(player)
  local pendingKey = "tfj_pending_swaps_" .. team
  room:setTag(pendingKey, math.max(0, (room:getTag(pendingKey) or 0) - 1))

  -- 选择接替的主将：优先个人备选队首；死光则借队友压底（队尾）
  local myReserve = player.tag and player.tag["tfj_reserve"] or {}
  local nextMain = nil
  if #myReserve > 0 then
    nextMain = table.remove(myReserve, 1)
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
      nextMain = table.remove(mateReserve, #mateReserve)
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

  tfj.updateBanners(room)

  local deputyName = player.tag and player.tag["tfj_deputy"] or ""
  tfj.applyMainAndDeputy(room, player, nextMain, deputyName, false)

  -- 严格按规则 4.3 顺序结算：
  -- 1. 分发起始手牌前：亮将后 / 登场时时机
  room.logic:trigger(tfj.AfterGeneralDebut, player, { who = player, is_swap = true })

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
            if eff:triggerable(tevent, player, player, nil) then
              return eff:doCost(tevent, player, player, nil)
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

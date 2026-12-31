-- SPDX-License-Identifier: GPL-3.0-or-later

-- 推副将专属规则技能（严禁添加 global = true，仅通过 GameMode.rule 字段挂载）
local rule = fk.CreateSkill {
  name = "#tfj__rule&",
}

local tfj = require "packages.tuifujiang.pkg.gamemodes.tfj_util"
local tfj_stats = require "packages.tuifujiang.pkg.gamemodes.tfj_stats"

-- 1. 1 号位首个行动回合的摸牌阶段额定摸牌数量 -1
rule:addEffect(fk.DrawNCards, {
  priority = 0.001,
  can_refresh = function(self, event, target, player, data)
    return target == player and player.seat == 1 and player:getMark("_tfj_first_turn_draw-noclear") == 0
  end,
  on_refresh = function(self, event, target, player, data)
    local room = player.room
    local turnEvents = room.logic.event_recorder[GameEvent.Turn] or Util.DummyTable
    if #turnEvents == 1 then
      room:setPlayerMark(player, "_tfj_first_turn_draw-noclear", 1)
      data.n = math.max(0, data.n - 1)
    end
  end,
})

-- 2. 开局首发触发“亮将后/登场时”时机 + 4 号位起始手牌数量 +1 + 兜底清理选将座次标牌
rule:addEffect(fk.DrawInitialCards, {
  priority = 0.001,
  can_refresh = function(self, event, target, player, data)
    return target == player and #(player.room.logic.event_recorder[GameEvent.Turn] or Util.DummyTable) == 0
  end,
  on_refresh = function(self, event, target, player, data)
    if player:getMark("@tfj_seat") ~= 0 then
      player.room:setPlayerMark(player, "@tfj_seat", 0)
    end
    tfj.triggerGeneralDebut(player.room, player, false, {})
    if player.seat == 4 then
      data.num = data.num + 1
    end
  end,
})

-- 3. 阵亡发生时实时累加本阵营阵亡数并更新左上角计分牌
rule:addEffect(fk.BeforeGameOverJudge, {
  priority = 10,
  can_refresh = function(self, event, target, player, data)
    return target == player
  end,
  on_refresh = function(self, event, target, player, data)
    local room = player.room
    local team = tfj.getTeam(player)
    local key = "tfj_deaths_" .. team
    room:setTag(key, (room:getTag(key) or 0) + 1)
    tfj_stats.recordSeatDeath(room, player.seat)
    tfj.updateBanners(room)
  end,
})

-- 4. 阵亡清理、自身回合立即终止与换将调度（含队友压底借命）
rule:addEffect(fk.BuryVictim, {
  can_refresh = function(self, event, target, player, data)
    return target == player
  end,
  on_refresh = function(self, event, target, player, data)
    local room = player.room
    room:setTag("SkipGameRule", true)

    local team = tfj.getTeam(player)
    if tfj.getTeamAvailableReserveCount(room, team) <= 0 then
      return
    end

    player:bury()
    if player.rest > 0 then
      return
    end

    -- 预先锁定 1 个待换将名额，防止同一事件连杀多人时误判仍可换将
    local pendingKey = "tfj_pending_swaps_" .. team
    room:setTag(pendingKey, (room:getTag(pendingKey) or 0) + 1)

    local current = room.logic:getCurrentEvent()
    local isOwnTurn = (room.current == player)

    if isOwnTurn then
      -- 对齐老血战 hx__3v3_rule.lua：不调用 turnEvent:shutdown()，让当前事件自然结算完毕；
      -- 期间保持 player.dead == true，Turn:main() 会自动终止剩余阶段并在 Turn 清理时执行换将摸 4 牌
      local turnEvent = current:findParent(GameEvent.Turn, true)
      if turnEvent then
        turnEvent:addCleaner(function()
          tfj.doSwap(player, event)
        end)
        return
      end
      current:addCleaner(function()
        tfj.doSwap(player, event)
      end)
      return
    end

    -- 于他人回合内阵亡：待当前伤害 / 失去体力 / 死亡结算收尾时执行换将
    local lastEvent = nil
    if data and data.damage then
      lastEvent = current:findParent(GameEvent.Damage, true)
    else
      lastEvent = current:findParent(GameEvent.LoseHp, true)
    end
    if not lastEvent then
      local deathEvent = current:findParent(GameEvent.Death, true)
      lastEvent = deathEvent and deathEvent.parent or current
    end
    if lastEvent == nil then
      lastEvent = current
      if lastEvent.parent then
        repeat
          if table.contains({ GameEvent.Round, GameEvent.Turn, GameEvent.Phase }, lastEvent.parent.event) then
            break
          end
          lastEvent = lastEvent.parent
        until not lastEvent.parent
      end
    end

    lastEvent:addCleaner(function()
      tfj.doSwap(player, event)
    end)
  end,
})

-- 5. 队友通牌“仅查看”模式：顺拆选牌时暗置队友手牌
rule:addEffect("visibility", {
  card_visible = function(self, player, card, toChoose)
    local room = Fk:currentRoom()
    if not room then return nil end
    if tfj.getBuddyMode(room) ~= "view" or not toChoose then
      return nil
    end
    local owner = room:getCardOwner(card)
    local area = room:getCardArea(card)
    if owner and owner ~= player and area == Card.PlayerHand and owner:isBuddy(player) then
      if room:getSettings("tfjCommand1v1") and player.id > 0 and owner.id < 0 then
        return nil
      end
      return false
    end
    return nil
  end,
})

-- 6. 对局结束时记录模式专属三维胜率统计（真人桶 / AI 模拟桶自动分流）
rule:addEffect(fk.GameFinished, {
  priority = 0.001,
  can_refresh = function(self, event, target, player, data)
    return player.seat == 1 and not player.room:getTag("tfj_stats_recorded")
  end,
  on_refresh = function(self, event, target, player, data)
    local winPlayers = type(data) == "table" and data.players or nil
    tfj_stats.recordMatchFinish(player.room, winPlayers, false)
  end,
})

return rule

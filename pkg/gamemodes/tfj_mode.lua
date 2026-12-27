-- SPDX-License-Identifier: GPL-3.0-or-later

local tfj_desc = [[
# 22血战·推副将

**2 人 vs 2 人**团队对抗模式，分为冷色方与暖色方，座次固定交错排列（**冷 1、3 号位 vs 暖 2、4 号位**，上家与下家均为对手，对家为队友）。

---

## 一、 选将流程
1. **传牌挑选**：开局每人秘密分发 **4 张**武将牌。共进行 3 轮：每轮所有人同时**挑 1 张自留**，把剩余武将传给**下家**（第 3 轮最后剩的 1 张自动归下家所有）。最终每人凑齐 **4 名**武将。
2. **“推”副将**：每人从自己的 4 名武将中**选取 1 名指派给下家（对手）**，作为下家本局固定绑定的**副将**（暂不向接收方揭晓）。
3. **盲排主将**：在**未知自己副将**的情况下，每人将剩余 **3 名**武将排好固定出场顺序（首发 → 次发 → 压底），随后全场同时亮出首发主将与副将开局。

*(默认“个人备选”下，未登场的备选主将仅本人可见；左上角计分牌全场公开双方剩余命数。)*

---

## 二、 副将规则
- **属性随主将**：副将**仅提供武将技能**（主公技无效）；身份、势力、体力/上限、护甲、性别全部以当前主将为准。
- **恒定与刷新**：副将整局不变；每当主将阵亡换新主将登场时，副将的**限定技、觉醒技、转换技状态、限次记录及标记均刷新重置**，且体力上限变化不继承至下一条命。
- **同名叠加**：若主将与副将拥有同名技能，两份技能独立并存，可分别触发或发动。

---

## 三、 阵亡换将与“借命”
- **清空与登场**：阵亡时弃置所有区域牌、清空标记、恢复废除栏位并重置状态。新主将与刷新后的副将按 **亮将后/登场时 → 摸 4 张起始手牌 → “游戏开始时”技能** 的顺序结算。
- **队友借命**：自身 3 名主将全部阵亡且队友仍有备选时，自动取用**队友压底（最后顺位）的备选主将**登场。
- **回合内阵亡**：若在自身回合内阵亡，**当前回合立即终止**，换将摸 4 牌后直接进入下一号位回合。
- **效果绑定角色**：持续效果（如【陷阵】）、限一次（如【兵略】）及群体牌目标均不继承至新主将。

---

## 四、 平衡与胜利条件
- **先后手修正**：1 号位首回合摸牌阶段摸牌数 **-1**；4 号位起始手牌 **+1**（无击杀/队友阵亡奖惩）。
- **胜利条件**：每队共 6 名主将，击杀对方 1 名主将得 1 分。当一方阵亡后**本人与队友均无可用备选主将可替换**（对方率先得 **5 分**）时，对方阵营获胜。
]]

local tfj_dup = require "packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"
local tfj = require "packages.tuifujiang.pkg.gamemodes.tfj_util"

-- 校验客户端返回的 3 将盲排结果是否为原列表的合法全排列
local function isValidPermutation(orig, candidate)
  if type(candidate) ~= "table" or #candidate ~= #orig then
    return false
  end
  local counts = {}
  for _, name in ipairs(orig) do
    counts[name] = (counts[name] or 0) + 1
  end
  for _, name in ipairs(candidate) do
    if type(name) ~= "string" or not counts[name] or counts[name] <= 0 then
      return false
    end
    counts[name] = counts[name] - 1
  end
  return true
end

-- 解析 AskForGeneral 返回的单个武将名并校验合法性
local function pickValidSingle(pool, result, fallback)
  local chosen = result
  if type(result) == "table" then
    chosen = result[1]
  end
  if type(chosen) == "string" and table.contains(pool, chosen) then
    return chosen
  end
  return fallback
end

local tfj_getLogic = function()
  ---@class TfjLogic: GameLogic
  local tfj_logic = GameLogic:subclass("tfj_logic")

  function tfj_logic:initialize(room)
    GameLogic.initialize(self, room)
    self.role_table = {
      "cool_marshal",
      "warm_marshal",
      "cool_vanguard",
      "warm_vanguard",
    }
    -- 安装当前房间实例级的同名技能动态重定向钩子
    tfj_dup.hookRoomSkillAcquire(room)
  end

  function tfj_logic:assignRoles()
    local room = self.room
    local roles = self.role_table

    room:shuffleTable(room.players)

    -- 2 真人 + 2 AI 时自动将两名真人分至敌对阵营，防止两人都在同一队
    local humans = table.filter(room.players, function(p) return p.id > 0 end)
    local bots = table.filter(room.players, function(p) return p.id < 0 end)
    if #humans == 2 and #bots == 2 then
      room:shuffleTable(humans)
      room:shuffleTable(bots)
      local coolSlots = { 1, 3 }
      local warmSlots = { 2, 4 }
      room:shuffleTable(coolSlots)
      room:shuffleTable(warmSlots)
      local arranged = {}
      arranged[coolSlots[1]] = humans[1]
      arranged[coolSlots[2]] = bots[1]
      arranged[warmSlots[1]] = humans[2]
      arranged[warmSlots[2]] = bots[2]
      room.players = arranged
    end

    for i = 1, #room.players do
      local p = room.players[i]
      p.role = roles[i]
      room:setPlayerProperty(p, "role_shown", true)
      room:broadcastProperty(p, "role")
    end

    room:setCurrent(room.players[1])
  end

  function tfj_logic:adjustSeats()
    self.room:arrangeSeats(self.room.players)
  end

  function tfj_logic:chooseGenerals()
    local room = self.room
    local n = #room.players
    local totalNeed = n * 4
    local pool16 = tfj.getGenerals(room, totalNeed)

    if #pool16 < totalNeed then
      room:sendLog { type = "#NoGeneralDraw", toast = true }
      room:gameOver("")
      return
    end

    -- 初始 4 包，每包 4 张
    local packs = {}
    local kept = {}
    for i = 1, n do
      packs[i] = table.slice(pool16, (i - 1) * 4 + 1, i * 4 + 1)
      kept[i] = {}
    end

    local timeout = room:getSettings("generalTimeout")

    -- 阶段 A：3 轮同步传牌挑选（第 3 轮后剩余最后 1 张传给下家并自动归属）
    for round = 1, 3 do
      local req = Request:new(room.players, "AskForGeneral")
      req.focus_text = "tfj_draft_focus"
      req.timeout = timeout
      for i = 1, n do
        local p = room.players[i]
        local keptNames = {}
        for _, gn in ipairs(kept[i]) do
          table.insert(keptNames, Fk:translate(gn))
        end
        local keptStr = #keptNames > 0 and table.concat(keptNames, "、") or Fk:translate("tfj_none")
        local prompt = "#tfj_draft_prompt:::" .. round .. ":" .. keptStr
        req:setData(p, { packs[i], 1, true, false, "askForGeneralsChosen", prompt })
        req:setDefaultReply(p, { packs[i][1] })
      end
      req:ask()

      for i = 1, n do
        local p = room.players[i]
        local pick = pickValidSingle(packs[i], req:getResult(p), packs[i][1])
        table.insert(kept[i], pick)
        table.removeOne(packs[i], pick)
      end

      -- 逆时针传牌给下家（1->2->3->4->1）
      local passed = {}
      for i = 1, n do
        local nextIdx = (i % n) + 1
        passed[nextIdx] = packs[i]
      end
      packs = passed
    end

    -- 尾张自动归属接收方
    for i = 1, n do
      if packs[i] and packs[i][1] then
        table.insert(kept[i], packs[i][1])
      end
    end

    -- 阶段 B：秘密选取并指派 1 名武将给下家（对手）作为副将（暂不向接收方揭晓）
    local reqPush = Request:new(room.players, "AskForGeneral")
    reqPush.focus_text = "tfj_assign_deputy_focus"
    reqPush.timeout = timeout
    for i = 1, n do
      local p = room.players[i]
      local nextIdx = (i % n) + 1
      local prompt = "#tfj_assign_deputy_prompt:::seat#" .. nextIdx
      reqPush:setData(p, { kept[i], 1, true, false, "askForGeneralsChosen", prompt })
      reqPush:setDefaultReply(p, { kept[i][#kept[i]] })
    end
    reqPush:ask()

    local assignedDeputy = {}
    for i = 1, n do
      local p = room.players[i]
      local nextIdx = (i % n) + 1
      local dep = pickValidSingle(kept[i], reqPush:getResult(p), kept[i][#kept[i]])
      assignedDeputy[nextIdx] = dep
      table.removeOne(kept[i], dep)
    end

    -- 阶段 C：盲排剩余 3 名主将出场顺序（此时尚未揭晓上家指派的副将）
    local humans = table.filter(room.players, function(p) return p.id > 0 end)
    local ordered = {}
    if #humans > 0 then
      local reqOrd = Request:new(humans, "CustomDialog")
      reqOrd.focus_text = "tfj_arrange_mains_focus"
      reqOrd.timeout = timeout
      for _, p in ipairs(humans) do
        local idx = table.indexOf(room.players, p)
        reqOrd:setData(p, {
          component = {
            url = "packages/tuifujiang/qml/TfjOrderBox.qml",
            prop = { generals = table.simpleClone(kept[idx]) },
          },
        })
        reqOrd:setDefaultReply(p, table.simpleClone(kept[idx]))
      end
      reqOrd:ask()

      for _, p in ipairs(humans) do
        local idx = table.indexOf(room.players, p)
        local res = reqOrd:getResult(p)
        if isValidPermutation(kept[idx], res) then
          ordered[idx] = res
        else
          ordered[idx] = table.simpleClone(kept[idx])
        end
      end
    end

    -- 写入每位玩家跨命持久状态并从牌堆移出本局 16 名武将
    for i = 1, n do
      local p = room.players[i]
      local ord = ordered[i] or kept[i]
      local firstMain = ord[1]
      local dep = assignedDeputy[i]

      p.tag = p.tag or {}
      p.tag["tfj_reserve"] = { ord[2], ord[3] }
      p.tag["tfj_deputy"] = dep
      p.tag["tfj_deputy_base_skills"] = tfj.extractDeputyBaseSkills(dep)

      for _, gname in ipairs({ ord[1], ord[2], ord[3], dep }) do
        room:findGeneral(gname)
      end

      local mainGen = Fk.generals[firstMain]
      p.general = firstMain
      p.deputyGeneral = dep
      p.gender = mainGen and mainGen.gender or General.Male
      p.kingdom = mainGen and mainGen.kingdom or "qun"
    end

    -- 统一询问首发主将的双势力/神将势力
    room:askToChooseKingdom(room.players)

    -- 初始化比分与个人私有备选 Banner
    room:setTag("tfj_deaths_cool", 0)
    room:setTag("tfj_deaths_warm", 0)
    room:setTag("tfj_pending_swaps_cool", 0)
    room:setTag("tfj_pending_swaps_warm", 0)
    tfj.updateBanners(room)
  end

  function tfj_logic:broadcastGeneral()
    local room = self.room
    for _, p in ipairs(room.players) do
      assert(p.general ~= "")
      local mainGen = Fk.generals[p.general]
      local maxHp = mainGen.fixMaxHp or mainGen.maxHp
      local hp = math.min(maxHp, mainGen.hp)
      local shield = math.min(mainGen.shield or 0, 5)

      p.gender = mainGen.gender
      p.maxHp = maxHp
      p.hp = hp
      p.shield = shield

      room:broadcastProperty(p, "general")
      room:broadcastProperty(p, "deputyGeneral")
      room:broadcastProperty(p, "gender")
      room:broadcastProperty(p, "kingdom")
      room:broadcastProperty(p, "maxHp")
      room:broadcastProperty(p, "hp")
      room:broadcastProperty(p, "shield")
    end
  end

  function tfj_logic:attachSkillToPlayers()
    local room = self.room
    for _, p in ipairs(room.alive_players) do
      tfj.applyMainAndDeputy(room, p, p.general, p.tag["tfj_deputy"], true)
    end
  end

  return tfj_logic
end

local tfj_mode = fk.CreateGameMode {
  name = "tuifujiang",
  minPlayer = 4,
  maxPlayer = 4,
  playerNums = { 4 },
  logic = tfj_getLogic,
  rule = "#tfj__rule&",
  feasible = function(self, settings)
    return settings.playerNum == 4
  end,
  reward_punish = function(self, victim, killer)
    -- 规则 1.3：无击杀奖励或队友阵亡惩罚
  end,
  get_adjusted = function(self, player)
    return {}
  end,
  friend_enemy_judge = function(self, targetOne, targetTwo)
    if not targetOne or not targetTwo then return false end
    return string.sub(targetOne.role, 1, 1) == string.sub(targetTwo.role, 1, 1)
  end,
  surrender_func = function(self, playedTime, player)
    return { { text = "time limitation: 60 s", passed = playedTime >= 60 } }
  end,
  winner_getter = function(self, victim)
    if not victim then return "" end
    if victim.surrendered then
      return victim:getEnemies(true)
    end
    if not victim.dead then
      return ""
    end
    local room = victim.room
    local team = tfj.getTeam(victim)
    if tfj.getTeamAvailableReserveCount(room, team) <= 0 then
      return victim:getEnemies(true)
    end
    return ""
  end,
}

Fk:addQmlMark {
  name = "tfj_score",
  how_to_show = function(name, value)
    if type(value) ~= "table" or #value < 4 then
      return " "
    end
    return ("冷方: %d分 (余%d将)  |  暖方: %d分 (余%d将)"):format(value[1], value[2], value[3], value[4])
  end,
}

Fk:loadTranslationTable {
  ["tuifujiang"] = "22血战·推副将",
  [":tuifujiang"] = tfj_desc,
  ["#tfj__rule&"] = "22血战·推副将",
  ["cool"] = "冷色方",
  ["warm"] = "暖色方",
  ["cool_marshal"] = "冷方主帅",
  ["warm_marshal"] = "暖方主帅",
  ["cool_vanguard"] = "冷方先锋",
  ["warm_vanguard"] = "暖方先锋",
  ["tfj_none"] = "无",
  ["tfj_draft_focus"] = "传牌挑选",
  ["#tfj_draft_prompt"] = "第 %arg 轮传牌挑选：请选取 1 名武将自留（已自留：%arg2），其余传给下家",
  ["tfj_assign_deputy_focus"] = "指派副将",
  ["#tfj_assign_deputy_prompt"] = "请秘密选取 1 名武将，指派给你的下家（%arg）作为本局副将",
  ["tfj_arrange_mains_focus"] = "盲排主将",
  ["#tfj_arrange_mains_title"] = "点击两张武将牌交换位置，排定主将出场顺序（尚未揭晓副将）",
  ["tfj_slot_1"] = "1. 首发登场",
  ["tfj_slot_2"] = "2. 次发备选",
  ["tfj_slot_3"] = "3. 压底备选",
  ["@[tfj_score]"] = "推副将比分",
  ["@[private]&tfj_rsv_1"] = "我的备选",
  ["@[private]&tfj_rsv_2"] = "我的备选",
  ["@[private]&tfj_rsv_3"] = "我的备选",
  ["@[private]&tfj_rsv_4"] = "我的备选",
  ["#TfjSwapSelf"] = "%from 的备选主将 %arg 登场",
  ["#TfjBorrowLife"] = "%from 自身备选已尽，借用队友 %to 的压底主将 %arg 登场！",
}

return tfj_mode

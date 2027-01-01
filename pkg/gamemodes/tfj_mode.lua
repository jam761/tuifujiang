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

---

## 五、 房间变体选项
- **时长设置**：支持自定义**真操作时长**与**真选将时长**（高于房间默认时长时生效，最高 1800 秒，推荐统率模式调高）。
- **将池模式**：可选**固定将池**（默认使用模式预设推荐将池）或**自由将池**（使用房主勾选的武将包）。
- **备选归属 × 登场方式**：正交组合 `个人备选 / 阵营共享` × `固定排将 / 主帅选将 / 本人选将`。
- **备选主将数**：支持每人 **2 名**（默认）/ **1 名**（快节奏）/ **3 名**（长局）。
- **队友通牌 / 统率模式 / 自由选队**：支持关闭 / 仅查看 / 完全通牌；支持 1v1 真人控队友（自动关手气卡）及开局自由选队。
]]

local tfj_dup = require "packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"
local tfj_pool = require "packages.tuifujiang.pkg.gamemodes.tfj_pool"
local tfj_stats = require "packages.tuifujiang.pkg.gamemodes.tfj_stats"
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
    -- 统率模式自动关闭手气卡，避免控队友与手气卡冲突
    if room:getSettings("tfjCommand1v1") and room.settings and room.settings._game then
      room.settings._game.luckTime = 0
    end
    -- 自定义出牌/操作时长与选将时长（高于房间默认值时生效，最高 1800 秒）
    local moreTimeout = tonumber(room:getSettings("tfjMoreTimeout")) or 0
    if moreTimeout > 1800 then moreTimeout = 1800 end
    if moreTimeout > (tonumber(room.timeout) or 0) then
      room.timeout = moreTimeout
    end
    local moreGenTimeout = tonumber(room:getSettings("tfjMoreGeneralTimeout")) or 0
    if moreGenTimeout > 1800 then moreGenTimeout = 1800 end
    if moreGenTimeout > 0 and room.settings and room.settings._game then
      local curGen = tonumber(room.settings._game.generalTimeout) or tonumber(room:getSettings("generalTimeout")) or 0
      if moreGenTimeout > curGen then
        room.settings._game.generalTimeout = moreGenTimeout
      end
    end
  end

  function tfj_logic:assignRoles()
    local room = self.room
    local roles = self.role_table
    local humans = table.filter(room.players, function(p) return p.id > 0 end)
    local bots = table.filter(room.players, function(p) return p.id < 0 end)
    local cmd1v1 = room:getSettings("tfjCommand1v1") and true or false
    local freeTeam = room:getSettings("tfjFreeTeam") and true or false

    local function randomCoin()
      if type(room.random) == "function" then
        return room:random(2) == 2
      end
      return false
    end

    if freeTeam and #humans > 0 then
      local teamA, teamB, undecided = {}, {}, {}

      if type(room.askToMiniGame) == "function" then
        local state = {
          team_a = {},
          team_b = {},
          side_by_player = {},
          ready = {},
          message = "",
          message_to = 0,
          phase = "select",
          max_per_side = 2,
          players = table.map(room.players, function(p)
            local sp = p._splayer
            return {
              id = p.id,
              screenName = (sp and type(sp.getScreenName) == "function") and sp:getScreenName() or tostring(p.id),
              general = p.general or "",
              avatar = (sp and type(sp.getAvatar) == "function") and sp:getAvatar() or (p.general or ""),
            }
          end),
        }
        room:setTag("tfj_team_select_state", state)
        local dataTable = {}
        for _, p in ipairs(humans) do
          dataTable[p.id] = state
        end
        room:askToMiniGame(humans, {
          skill_name = "tfj_ts_title",
          game_type = "tfj_team_select",
          data_table = dataTable,
          timeout = tfj.getGeneralTimeout(room),
        })

        state = room:getTag("tfj_team_select_state") or state
        for _, p in ipairs(humans) do
          local side = state.side_by_player and state.side_by_player[tostring(p.id)] or nil
          if side == "team_a" then
            table.insert(teamA, p)
          elseif side == "team_b" then
            table.insert(teamB, p)
          else
            table.insert(undecided, p)
          end
        end
      else
        local choices = { "tfj_team_a", "tfj_team_b", "tfj_team_random" }
        local req = Request:new(humans, "AskForChoices")
        req.focus_text = "tfj_free_team_focus"
        req.timeout = tfj.getGeneralTimeout(room)
        req.receive_decode = false
        for _, p in ipairs(humans) do
          req:setData(p, {
            choices,
            choices,
            { 1, 1 },
            false,
            "#tfj__rule&",
            "#tfj_free_team_prompt",
            false,
            true,
          })
          req:setDefaultReply(p, { "tfj_team_random" })
        end
        req:ask()

        for _, p in ipairs(humans) do
          local res = req:getResult(p)
          local pick = type(res) == "table" and res[1] or res
          if pick == "tfj_team_a" then
            table.insert(teamA, p)
          elseif pick == "tfj_team_b" then
            table.insert(teamB, p)
          else
            table.insert(undecided, p)
          end
        end
      end

      room:shuffleTable(teamA)
      room:shuffleTable(teamB)
      room:shuffleTable(undecided)
      room:shuffleTable(bots)

      while #teamA > 2 do
        table.insert(teamB, table.remove(teamA))
      end
      while #teamB > 2 do
        table.insert(teamA, table.remove(teamB))
      end
      for _, p in ipairs(undecided) do
        if #teamA < 2 then
          table.insert(teamA, p)
        else
          table.insert(teamB, p)
        end
      end
      for _, p in ipairs(bots) do
        if #teamA < 2 then
          table.insert(teamA, p)
        else
          table.insert(teamB, p)
        end
      end

      if randomCoin() then
        teamA, teamB = teamB, teamA
      end

      local function sortTeamMarshalFirst(team)
        if cmd1v1 then
          local tHumans = table.filter(team, function(p) return p.id > 0 end)
          local tBots = table.filter(team, function(p) return p.id < 0 end)
          local sorted = {}
          table.insertTable(sorted, tHumans)
          table.insertTable(sorted, tBots)
          return sorted
        else
          room:shuffleTable(team)
          return team
        end
      end

      teamA = sortTeamMarshalFirst(teamA)
      teamB = sortTeamMarshalFirst(teamB)
      room.players = { teamA[1], teamB[1], teamA[2], teamB[2] }
    elseif cmd1v1 then
      room:shuffleTable(humans)
      room:shuffleTable(bots)
      local marshals = {}
      local vanguards = {}
      for _, p in ipairs(humans) do
        if #marshals < 2 then
          table.insert(marshals, p)
        else
          table.insert(vanguards, p)
        end
      end
      for _, p in ipairs(bots) do
        if #marshals < 2 then
          table.insert(marshals, p)
        else
          table.insert(vanguards, p)
        end
      end
      room:shuffleTable(marshals)
      room:shuffleTable(vanguards)
      room.players = { marshals[1], marshals[2], vanguards[1], vanguards[2] }
    else
      room:shuffleTable(room.players)

      -- 2 真人 + 2 AI 时自动将两名真人分至敌对阵营，防止两人都在同一队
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
    end

    for i = 1, #room.players do
      local p = room.players[i]
      p.role = roles[i]
      room:setPlayerProperty(p, "role_shown", true)
      room:broadcastProperty(p, "role")
    end

    local function linkBuddy(a, b)
      if a and b and a ~= b and type(a.addBuddy) == "function" then
        a:addBuddy(b)
        b:addBuddy(a)
      end
    end

    -- 队友通牌（仅查看 / 完全通牌均需建立 buddy 关系）
    if tfj.getBuddyMode(room) ~= "none" then
      linkBuddy(room.players[1], room.players[3])
      linkBuddy(room.players[2], room.players[4])
    end

    room:setCurrent(room.players[1])
  end

  function tfj_logic:adjustSeats()
    local room = self.room
    room:arrangeSeats(room.players)

    -- 统率模式：待客户端完成 4 座次排列后再绑定 AI 先锋控制权与通牌，避免排座前视角切换错乱
    if room:getSettings("tfjCommand1v1") then
      local pairs1v1 = {
        { room.players[1], room.players[3] },
        { room.players[2], room.players[4] },
      }
      for _, pr in ipairs(pairs1v1) do
        local marshal, vanguard = pr[1], pr[2]
        if marshal and vanguard and marshal.id > 0 and vanguard.id < 0 then
          if type(vanguard.setInitController) == "function" then
            vanguard:setInitController(marshal._splayer)
          end
          if type(marshal.addBuddy) == "function" then
            marshal:addBuddy(vanguard)
            vanguard:addBuddy(marshal)
          end
        end
      end
      room:sendLog { type = "#tfj_command_1v1_tip", toast = true }
    end
  end

  function tfj_logic:chooseGenerals()
    local room = self.room
    local n = #room.players
    local rsvCount = tfj.getReservePerPlayer(room)
    local packSize = rsvCount + 2
    local draftRounds = packSize - 1
    local totalNeed = n * packSize
    local poolAll = tfj.getGenerals(room, totalNeed)

    if #poolAll < totalNeed then
      room:sendLog { type = "#NoGeneralDraw", toast = true }
      room:gameOver("")
      return
    end

    -- 初始化本局三维胜率统计跟踪器（记录抽入传牌池的全部武将与候选将池规模）
    tfj_stats.initMatch(room, table.slice(poolAll, 1, totalNeed + 1), #poolAll)

    -- 初始 n 包，每包 packSize 张（默认 4 张）
    local packs = {}
    local kept = {}
    for i = 1, n do
      packs[i] = table.slice(poolAll, (i - 1) * packSize + 1, i * packSize + 1)
      kept[i] = {}
    end

    local timeout = tfj.getGeneralTimeout(room)

    local function getSeatIdx(p, fallbackIdx)
      return (p and p.seat and p.seat > 0) and p.seat or fallbackIdx
    end

    local function formatSeatLabel(p, fallbackIdx)
      local sIdx = getSeatIdx(p, fallbackIdx)
      local seatStr = Fk:translate("seat#" .. sIdx)
      local roleStr = (p and p.role and p.role ~= "") and Fk:translate(p.role) or ""
      if roleStr ~= "" and roleStr ~= p.role then
        return seatStr .. " · " .. roleStr
      end
      return seatStr
    end

    -- 选将期间在右下角角色面板上挂载醒目座次标牌（@tfj_seat），选将完成后自动清除
    if type(room.setPlayerMark) == "function" then
      for i = 1, n do
        local p = room.players[i]
        local sIdx = getSeatIdx(p, i)
        room:setPlayerMark(p, "@tfj_seat", "seat#" .. tostring(sIdx))
      end
    end

    -- 阶段 A：draftRounds 轮同步传牌挑选（最后一轮剩余尾张传给下家并自动归属）
    for round = 1, draftRounds do
      local req = Request:new(room.players, "AskForGeneral")
      req.focus_text = "tfj_draft_focus"
      req.timeout = timeout
      for i = 1, n do
        local p = room.players[i]
        local sIdx = getSeatIdx(p, i)
        local keptNames = {}
        for _, gn in ipairs(kept[i]) do
          table.insert(keptNames, Fk:translate(gn))
        end
        local keptStr = #keptNames > 0 and table.concat(keptNames, "、") or Fk:translate("tfj_none")
        local prompt = "#tfj_draft_prompt:::seat#" .. sIdx .. ":" .. round .. ":" .. keptStr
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
      local sIdx = getSeatIdx(p, i)
      local nextIdx = (i % n) + 1
      local nextSeat = getSeatIdx(room.players[nextIdx], nextIdx)
      local prompt = "#tfj_assign_deputy_prompt:::seat#" .. sIdx .. ":seat#" .. nextSeat
      reqPush:setData(p, { kept[i], 1, true, false, "askForGeneralsChosen", prompt })
      reqPush:setDefaultReply(p, { kept[i][#kept[i]] })
    end
    reqPush:ask()

    local assignedDeputy = {}
    local pushedOutByIdx = {}
    for i = 1, n do
      local p = room.players[i]
      local nextIdx = (i % n) + 1
      local dep = pickValidSingle(kept[i], reqPush:getResult(p), kept[i][#kept[i]])
      assignedDeputy[nextIdx] = dep
      pushedOutByIdx[i] = dep
      table.removeOne(kept[i], dep)
    end

    -- 阶段 C：根据 2×3 变体矩阵排定首发与备选池（个人/共享 × 固定排将/主帅选将/本人选将）
    local owner = tfj.getReserveOwner(room)
    local deploy = tfj.getDeployMethod(room)
    local cmd1v1 = room:getSettings("tfjCommand1v1") and true or false
    local starterByIdx = {}
    local personalReserves = {}
    local keptReservesByIdx = {}
    local coolShared, warmShared = {}, {}

    if owner == "personal" and deploy == "fixed" then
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
              prop = {
                generals = table.simpleClone(kept[idx]),
                mode = "personal",
                customTitle = "#tfj_arrange_mains_title",
                seatText = formatSeatLabel(p, idx),
              },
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

      -- 统率模式下真人主帅再为受控 AI 队友单独排将（避免同一客户端并发两个 CustomDialog）
      if cmd1v1 then
        for _, pair in ipairs({ { 1, 3 }, { 2, 4 } }) do
          local mIdx, vIdx = pair[1], pair[2]
          local marshal, vanguard = room.players[mIdx], room.players[vIdx]
          if marshal and vanguard and marshal.id > 0 and vanguard.id < 0 then
            local reqMate = Request:new({ marshal }, "CustomDialog")
            reqMate.focus_text = "tfj_arrange_mains_focus"
            reqMate.timeout = timeout
            reqMate:setData(marshal, {
              component = {
                url = "packages/tuifujiang/qml/TfjOrderBox.qml",
                prop = {
                  generals = table.simpleClone(kept[vIdx]),
                  mode = "personal",
                  customTitle = "#tfj_arrange_mate_title",
                  seatText = "AI队友 · " .. formatSeatLabel(vanguard, vIdx),
                },
              },
            })
            reqMate:setDefaultReply(marshal, table.simpleClone(kept[vIdx]))
            reqMate:ask()
            local res = reqMate:getResult(marshal)
            if isValidPermutation(kept[vIdx], res) then
              ordered[vIdx] = res
            else
              ordered[vIdx] = table.simpleClone(kept[vIdx])
            end
          end
        end
      end

      for i = 1, n do
        local ord = ordered[i] or kept[i]
        starterByIdx[i] = ord[1]
        personalReserves[i] = {}
        for j = 2, #ord do
          table.insert(personalReserves[i], ord[j])
        end
        keptReservesByIdx[i] = table.simpleClone(personalReserves[i])
      end
    else
      -- 首发盲选（适用于阵营共享、或个人备选+临选模式）
      local reqStart = Request:new(room.players, "AskForGeneral")
      reqStart.focus_text = "tfj_choose_starter_focus"
      reqStart.timeout = timeout
      for i = 1, n do
        local p = room.players[i]
        local sIdx = getSeatIdx(p, i)
        local prompt = "#tfj_choose_starter_prompt:::seat#" .. sIdx
        reqStart:setData(p, { kept[i], 1, true, false, "askForGeneralsChosen", prompt })
        reqStart:setDefaultReply(p, { kept[i][1] })
      end
      reqStart:ask()

      for i = 1, n do
        local p = room.players[i]
        local starter = pickValidSingle(kept[i], reqStart:getResult(p), kept[i][1])
        starterByIdx[i] = starter
        local rem = table.simpleClone(kept[i])
        table.removeOne(rem, starter)
        keptReservesByIdx[i] = table.simpleClone(rem)
        if owner == "personal" then
          personalReserves[i] = rem
        else
          personalReserves[i] = {}
          if tfj.getTeam(p) == "cool" then
            table.insertTable(coolShared, rem)
          else
            table.insertTable(warmShared, rem)
          end
        end
      end

      -- 阵营共享 + 固定排将：由双方主帅排定本队共享备选池的出场顺序
      if owner == "shared" and deploy == "fixed" then
        local coolMarshal = tfj.getTeamMarshal(room, "cool")
        local warmMarshal = tfj.getTeamMarshal(room, "warm")
        local humanMarshals = {}
        if coolMarshal and coolMarshal.id > 0 and #coolShared > 1 then
          table.insert(humanMarshals, coolMarshal)
        end
        if warmMarshal and warmMarshal.id > 0 and #warmShared > 1 then
          table.insert(humanMarshals, warmMarshal)
        end
        if #humanMarshals > 0 then
          local reqShared = Request:new(humanMarshals, "CustomDialog")
          reqShared.focus_text = "tfj_arrange_shared_focus"
          reqShared.timeout = timeout
          for _, m in ipairs(humanMarshals) do
            local mIdx = table.indexOf(room.players, m) or 1
            local poolTeam = tfj.getTeam(m) == "cool" and coolShared or warmShared
            reqShared:setData(m, {
              component = {
                url = "packages/tuifujiang/qml/TfjOrderBox.qml",
                prop = {
                  generals = table.simpleClone(poolTeam),
                  mode = "shared",
                  customTitle = "#tfj_arrange_shared_title",
                  seatText = formatSeatLabel(m, mIdx),
                },
              },
            })
            reqShared:setDefaultReply(m, table.simpleClone(poolTeam))
          end
          reqShared:ask()

          for _, m in ipairs(humanMarshals) do
            local res = reqShared:getResult(m)
            if tfj.getTeam(m) == "cool" then
              if isValidPermutation(coolShared, res) then
                coolShared = res
              end
            else
              if isValidPermutation(warmShared, res) then
                warmShared = res
              end
            end
          end
        end
      end
    end

    -- 选将流程全部结束，清除右下角临时座次标牌
    if type(room.setPlayerMark) == "function" then
      for i = 1, n do
        room:setPlayerMark(room.players[i], "@tfj_seat", 0)
      end
    end

    room:setTag("tfj_shared_reserve_cool", coolShared)
    room:setTag("tfj_shared_reserve_warm", warmShared)

    -- 写入每位玩家跨命持久状态并从牌堆移出本局所有已分配武将
    local selectionRecords = {}
    for i = 1, n do
      local p = room.players[i]
      local firstMain = starterByIdx[i]
      local dep = assignedDeputy[i]

      local screenName = (p._splayer and type(p._splayer.getScreenName) == "function")
        and p._splayer:getScreenName() or tostring(p.id)
      table.insert(selectionRecords, {
        seat = p.seat > 0 and p.seat or i,
        pid = p.id,
        screen_name = screenName,
        role = p.role,
        team = tfj.getTeam(p),
        first_main = firstMain,
        reserves = keptReservesByIdx[i] or {},
        deputy = dep,
        pushed_deputy_out = pushedOutByIdx[i] or "",
      })

      p.tag = p.tag or {}
      p.tag["tfj_reserve"] = personalReserves[i] or {}
      p.tag["tfj_deputy"] = dep
      p.tag["tfj_deputy_base_skills"] = tfj.extractDeputyBaseSkills(dep)

      room:findGeneral(firstMain)
      room:findGeneral(dep)
      for _, gn in ipairs(personalReserves[i] or {}) do
        room:findGeneral(gn)
      end

      local mainGen = Fk.generals[firstMain]
      p.general = firstMain
      p.deputyGeneral = dep
      p.gender = mainGen and mainGen.gender or General.Male
      p.kingdom = mainGen and mainGen.kingdom or "qun"
    end
    tfj_stats.recordInitialSelections(room, selectionRecords)
    for _, gn in ipairs(coolShared) do
      room:findGeneral(gn)
    end
    for _, gn in ipairs(warmShared) do
      room:findGeneral(gn)
    end

    -- 统一询问首发主将的双势力/神将势力
    room:askToChooseKingdom(room.players)

    -- 初始化比分与私有备选 Banner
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

local ok_w, W = pcall(require, "ui_emu.preferences")
if ok_w and W then
  tfj_mode.ui_settings = {
    W.PreferenceGroup { -- 时长设置
      title = "tfj_group_timeout",
      W.SpinRow {
        _settingsKey = "tfjMoreTimeout",
        title = "tfj_set_more_timeout",
        from = 0,
        to = 1800,
      },
      W.SpinRow {
        _settingsKey = "tfjMoreGeneralTimeout",
        title = "tfj_set_more_general_timeout",
        from = 0,
        to = 1800,
      },
    },
    W.PreferenceGroup { -- 将池与变体规则
      title = "tfj_group_rules",
      W.ComboRow {
        _settingsKey = "tfjPoolMode",
        title = "tfj_set_pool_mode",
        model = { "tfj_pool_king", "tfj_pool_free" },
      },
      W.ComboRow {
        _settingsKey = "tfjReserveOwner",
        title = "tfj_set_reserve_owner",
        model = { "tfj_owner_personal", "tfj_owner_shared" },
      },
      W.ComboRow {
        _settingsKey = "tfjDeployMethod",
        title = "tfj_set_deploy_method",
        model = { "tfj_deploy_fixed", "tfj_deploy_marshal", "tfj_deploy_self" },
      },
      W.ComboRow {
        _settingsKey = "tfjReserveCount",
        title = "tfj_set_reserve_count",
        model = { "tfj_rsv_2", "tfj_rsv_1", "tfj_rsv_3" },
      },
    },
    W.PreferenceGroup { -- 队伍与对局协作
      title = "tfj_group_team",
      W.ComboRow {
        _settingsKey = "tfjBuddyHand",
        title = "tfj_set_buddy_hand",
        model = { "tfj_buddy_none", "tfj_buddy_view", "tfj_buddy_all" },
      },
      W.SwitchRow {
        _settingsKey = "tfjCommand1v1",
        title = "tfj_set_command_1v1",
      },
      W.SwitchRow {
        _settingsKey = "tfjFreeTeam",
        title = "tfj_set_free_team",
      },
    },
    W.PreferenceGroup { -- 其他设置
      title = "tfj_group_other",
      W.ComboRow {
        _settingsKey = "tfjStatsPolicy",
        title = "tfj_set_stats_policy",
        model = { "tfj_stats_auto", "tfj_stats_on", "tfj_stats_off" },
      },
    },
  }
end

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
  ["Properties_tuifujiang"] = "推副将变体设置",
  ["tfj_group_timeout"] = "时长设置",
  ["tfj_group_rules"] = "将池与变体规则",
  ["tfj_group_team"] = "队伍与对局协作",
  ["tfj_group_other"] = "其他设置",
  ["@tfj_seat"] = "座次",
  ["tfj_current_seat_prefix"] = "当前座次：",
  ["cool"] = "冷色方",
  ["warm"] = "暖色方",
  ["cool_marshal"] = "冷方主帅",
  ["warm_marshal"] = "暖方主帅",
  ["cool_vanguard"] = "冷方先锋",
  ["warm_vanguard"] = "暖方先锋",
  ["tfj_none"] = "无",
  ["BloodyBattleSwap"] = "换将",

  -- 房间设置选项
  ["tfj_set_more_timeout"] = "<b>真操作时长（低于默认无效）</b>",
  ["help: tfj_set_more_timeout"] = "高于房间默认出牌时长时生效，本局操作时长将改为此数值（单位：秒，最多 1800 秒，适合统率模式）",
  ["tfj_set_more_general_timeout"] = "<b>真选将时长（低于默认无效）</b>",
  ["help: tfj_set_more_general_timeout"] = "高于房间默认选将时长时生效，传牌、推副将、排将及选将时长均改为此数值（单位：秒，最多 1800 秒）",

  ["tfj_set_pool_mode"] = "将池模式",
  ["help: tfj_set_pool_mode"] = "固定将池：使用模式预设的固定将池；自由将池：使用房主自由勾选的武将包",
  ["tfj_pool_king"] = "固定将池",
  ["tfj_pool_free"] = "自由将池",

  ["tfj_set_reserve_owner"] = "备选归属",
  ["help: tfj_set_reserve_owner"] = "个人备选：各自保管未登场主将，死光借队友压底将；阵营共享：合入本队公共备选池，己方全员可见",
  ["tfj_owner_personal"] = "个人备选",
  ["tfj_owner_shared"] = "阵营共享",

  ["tfj_set_deploy_method"] = "登场方式",
  ["help: tfj_set_deploy_method"] = "固定排将：开局排定顺序自动顶上；主帅选将：阵亡时由本队主帅从可用备选中挑选；本人选将：由阵亡者本人挑选",
  ["tfj_deploy_fixed"] = "固定排将",
  ["tfj_deploy_marshal"] = "主帅选将",
  ["tfj_deploy_self"] = "本人选将",

  ["tfj_set_reserve_count"] = "单人备选主将数",
  ["help: tfj_set_reserve_count"] = "默认每人 2 名备选（每队 4 备选，5 杀获胜）；设为 1 名为快节奏 3 杀，设为 3 名为长局 7 杀",
  ["tfj_rsv_1"] = "1 名（快节奏）",
  ["tfj_rsv_2"] = "2 名（标准）",
  ["tfj_rsv_3"] = "3 名（长局）",

  ["tfj_set_buddy_hand"] = "队友通牌",
  ["help: tfj_set_buddy_hand"] = "关闭：不可看队友手牌；仅查看：可看但选牌时暗置；完全通牌：可见且选牌时也明置",
  ["tfj_buddy_none"] = "关闭",
  ["tfj_buddy_view"] = "仅查看",
  ["tfj_buddy_all"] = "完全通牌",

  ["tfj_set_command_1v1"] = "统率模式（1v1 控队友）",
  ["help: tfj_set_command_1v1"] = "开启后真人优先担任主帅并操控本队 AI 先锋，自动关闭手气卡",

  ["tfj_set_free_team"] = "自由选队",
  ["help: tfj_set_free_team"] = "开启后开局前进入选队界面，可实时查看队友、自由切队并二次确认（全员确认后随机分配冷暖阵营）",

  ["tfj_set_stats_policy"] = "胜率数据统计",
  ["help: tfj_set_stats_policy"] = "自动：仅在官方统计服务器默认开启，其他服务器默认关闭（服主也可在 freekill.server.config.json 配置 tfjEnableStats: true 全局开启）",
  ["tfj_stats_auto"] = "自动（仅官方统计服）",
  ["tfj_stats_on"] = "开启",
  ["tfj_stats_off"] = "关闭",

  -- 选将 / 排将 / 自由选队交互
  ["tfj_draft_focus"] = "传牌挑选",
  ["#tfj_draft_prompt"] = "【%arg】第 %arg2 轮传牌挑选：请选取 1 名武将自留（已自留：%arg3），其余传给下家",
  ["tfj_assign_deputy_focus"] = "指派副将",
  ["#tfj_assign_deputy_prompt"] = "【你是 %arg】请秘密选取 1 名武将，指派给下家（%arg2）作为本局副将",
  ["tfj_arrange_mains_focus"] = "盲排主将",
  ["#tfj_arrange_mains_title"] = "点击两张武将牌交换位置，排定主将出场顺序（尚未揭晓副将）",
  ["#tfj_arrange_mate_title"] = "统率模式：请为你的 AI 队友排定主将出场顺序",
  ["tfj_arrange_shared_focus"] = "排定共享备选",
  ["#tfj_arrange_shared_title"] = "主帅排将：点击两张武将牌交换位置，排定本队共享备选池的出场顺序",
  ["tfj_choose_starter_focus"] = "选择首发",
  ["#tfj_choose_starter_prompt"] = "【你是 %arg】请秘密选取 1 名作为首发主将，其余进入备选池（尚未揭晓副将）",
  ["tfj_choose_swap_focus"] = "选择接替主将",
  ["#tfj_choose_self_swap"] = "请为 %arg 选择下一名登场的备选主将",
  ["#tfj_choose_shared_swap"] = "请从本队共享备选池中为 %arg 选择接替主将",
  ["#tfj_choose_borrow_swap"] = "自身备选已尽，请从队友备选中为 %arg 选择借命主将",
  ["tfj_free_team_focus"] = "自由选队",
  ["#tfj_free_team_prompt"] = "请选择你要加入的队伍（冷暖阵营将随机分配）",
  ["tfj_team_a"] = "队伍 A",
  ["tfj_team_b"] = "队伍 B",
  ["tfj_team_random"] = "随机分队",
  ["tfj_ts_title"] = "选择阵营",
  ["tfj_ts_team_1"] = "队伍1",
  ["tfj_ts_team_2"] = "队伍2",
  ["tfj_ts_empty_slot"] = "空位",
  ["tfj_ts_join_side"] = "加入",
  ["tfj_ts_leave_side"] = "离开",
  ["tfj_ts_ready"] = "已确认",
  ["tfj_ts_not_ready"] = "未确认（可切换队伍）",
  ["#tfj_ts_side_full"] = "%arg 已满（最多2人），已为你加入 %arg2",

  -- 排将槽位标签
  ["tfj_slot_1"] = "1. 首发登场",
  ["tfj_slot_2"] = "2. 次发备选",
  ["tfj_slot_3"] = "3. 压底备选",
  ["tfj_slot_bottom"] = "压底备选",
  ["tfj_slot_mid_other"] = "备选顺位",
  ["tfj_shared_slot"] = "顺位",

  -- Banner 与战报
  ["@[tfj_score]"] = "推副将比分",
  ["@[private]&tfj_rsv_1"] = "1号备选",
  ["@[private]&tfj_rsv_2"] = "2号备选",
  ["@[private]&tfj_rsv_3"] = "3号备选",
  ["@[private]&tfj_rsv_4"] = "4号备选",
  ["@[private]&tfj_cool_rsv"] = "冷方共享备选",
  ["@[private]&tfj_warm_rsv"] = "暖方共享备选",
  ["#TfjSwapSelf"] = "%from 的备选主将 %arg 登场",
  ["#TfjSwapShared"] = "%from 从阵营共享备选池派出 %arg 登场",
  ["#TfjBorrowLife"] = "%from 自身备选已尽，借用队友 %to 的压底主将 %arg 登场！",
  ["#TfjPoolFallback"] = "未检测到足够的“王者之战”推荐将池武将，已自动切换为当前房间自由将池",
  ["#tfj_command_1v1_tip"] = "已开启统率模式：真人优先为主帅并操控 AI 队友（手气卡已关闭）",
}

if Fk and type(Fk.addMiniGame) == "function" then
  Fk:addMiniGame {
    name = "tfj_team_select",
    qml_path = "packages/tuifujiang/qml/TfjTeamSelect",
    default_choice = function() return "" end,
    update_func = function(player, data)
      local room = player.room
      local state = room:getTag("tfj_team_select_state")
      if type(state) ~= "table" or type(data) ~= "table" then return end

      local action = data[1]
      local pid = player.id
      local key = tostring(pid)
      local maxPerSide = state.max_per_side or 2
      state.message = ""
      state.message_to = 0

      if action == "join" then
        if not state.ready[key] then
          local reqSide = data[2] == "team_b" and "team_b" or "team_a"
          local targetSide = reqSide
          local msg = ""
          if #state[targetSide] >= maxPerSide and state.side_by_player[key] ~= targetSide then
            targetSide = (targetSide == "team_a") and "team_b" or "team_a"
            msg = "#tfj_ts_side_full:::"
              .. (reqSide == "team_a" and "tfj_ts_team_1" or "tfj_ts_team_2") .. ":"
              .. (targetSide == "team_a" and "tfj_ts_team_1" or "tfj_ts_team_2")
          end
          if #state[targetSide] < maxPerSide or state.side_by_player[key] == targetSide then
            table.removeOne(state.team_a, pid)
            table.removeOne(state.team_b, pid)
            state.side_by_player[key] = nil
            if not table.contains(state[targetSide], pid) then
              table.insert(state[targetSide], pid)
            end
            state.side_by_player[key] = targetSide
            state.ready[key] = false
          end
          state.message = msg
          state.message_to = pid
        end
      elseif action == "ready" then
        if state.side_by_player[key] == "team_a" or state.side_by_player[key] == "team_b" then
          state.ready[key] = true
        end
      elseif action == "unready" then
        state.ready[key] = false
      elseif action == "leave" then
        if not state.ready[key] then
          table.removeOne(state.team_a, pid)
          table.removeOne(state.team_b, pid)
          state.side_by_player[key] = nil
        end
      end

      -- 检查所有在线真人是否都已选队并完成二次确认
      local allOnlineReady = true
      local hasOnlineHuman = false
      for _, p in ipairs(room.players) do
        local isOnline = true
        local sp = p._splayer or p.serverplayer
        if sp and type(sp.getState) == "function" and fk and fk.Player_Online ~= nil then
          isOnline = (sp:getState() == fk.Player_Online)
        end
        if p.id > 0 and isOnline then
          hasOnlineHuman = true
          local pk = tostring(p.id)
          local side = state.side_by_player[pk]
          if (side ~= "team_a" and side ~= "team_b") or not state.ready[pk] then
            allOnlineReady = false
            break
          end
        end
      end
      if allOnlineReady and hasOnlineHuman then
        state.phase = "done"
      end

      room:setTag("tfj_team_select_state", state)
      local encoded = (json and type(json.encode) == "function")
        and json.encode({ type = "state", state = state })
        or "{}"
      local syncData = "sync," .. encoded
      for _, p in ipairs(room.players) do
        if type(p.doNotify) == "function" then
          p:doNotify("UpdateMiniGame", syncData)
        end
      end
    end,
  }
end

return tfj_mode

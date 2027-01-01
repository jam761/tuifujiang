-- SPDX-License-Identifier: GPL-3.0-or-later

-- 推荐将池管理与王者之战子包白名单零侵入解锁
local tfj_pool = {}

tfj_pool.COMPAT_PACKAGES = {
  "king_bloodybattle",
  "bloodybattle_generals",
  "bloodybattle_3v3_cards",
}

-- 推荐将池默认剔除名单（机制严重拖慢节奏或破坏 2v2 推副将对局体验的武将）
tfj_pool.RECOMMENDED_BANLIST = {
  ["king_btl__daqiao"] = true,  -- 大乔
  ["king_btl__xuhuang"] = true, -- 徐晃
}

local function arrayContains(t, val)
  if type(t) ~= "table" then return false end
  for _, v in ipairs(t) do
    if v == val then return true end
  end
  return false
end

local function arrayRemoveOne(t, val)
  if type(t) ~= "table" then return false end
  for i = 1, #t do
    if t[i] == val then
      table.remove(t, i)
      return true
    end
  end
  return false
end

--- 在不修改 bloodybattle 任何源码的前提下，将 tuifujiang 动态加入兼容子包白名单并解除模式禁用
function tfj_pool.unlockBloodyBattlePacks()
  if not Fk or type(Fk.packages) ~= "table" then
    return
  end
  local disabled = type(Fk.game_mode_disabled) == "table" and Fk.game_mode_disabled["tuifujiang"] or nil
  for _, pkgName in ipairs(tfj_pool.COMPAT_PACKAGES) do
    local pkg = Fk.packages[pkgName]
    if pkg then
      if type(pkg.game_modes_whitelist) == "table" and not arrayContains(pkg.game_modes_whitelist, "tuifujiang") then
        table.insert(pkg.game_modes_whitelist, "tuifujiang")
      end
      if type(disabled) == "table" then
        arrayRemoveOne(disabled, pkgName)
      end
    end
  end
end

---@param room Room?
---@return "king"|"free"
function tfj_pool.getPoolMode(room)
  local m = room and room:getSettings("tfjPoolMode") or nil
  if m == "tfj_pool_free" then
    return "free"
  end
  return "king"
end

---@param room Room
---@return boolean
function tfj_pool.isOfficialPool(room)
  return room and room:getTag("tfj_using_official_pool") == true
end

local function buildDisabledSet(room)
  local set = {}
  local raw = room and (room.disabled_generals or room:getSettings("disabledGenerals")) or nil
  if type(raw) == "table" then
    for k, v in pairs(raw) do
      if type(k) == "number" and type(v) == "string" then
        set[v] = true
      elseif type(k) == "string" and v then
        set[k] = true
      end
    end
  end
  return set
end

--- 获取本局候选武将名列表
--- 默认“推荐将池（王者之战）”直取 Fk.packages["king_bloodybattle"].generals 并剔除显式单禁将；
--- 若环境未安装 bloodybattle 或单禁过多不足开局，则自动提示并回退到房主自由将池。
---@param room Room
---@param minRequired? integer
---@return string[]
function tfj_pool.getCandidateGenerals(room, minRequired)
  minRequired = minRequired or 16
  local mode = tfj_pool.getPoolMode(room)

  if mode == "king" then
    local kb = Fk and Fk.packages and Fk.packages["king_bloodybattle"] or nil
    if kb and type(kb.generals) == "table" then
      local disabledSet = buildDisabledSet(room)
      local kingList = {}
      local seen = {}
      for _, g in ipairs(kb.generals) do
        if g and g.name and not g.hidden and not g.total_hidden
          and not tfj_pool.RECOMMENDED_BANLIST[g.name]
          and not disabledSet[g.name] and not seen[g.name] then
          seen[g.name] = true
          table.insert(kingList, g.name)
        end
      end
      if #kingList >= minRequired then
        room:setTag("tfj_using_official_pool", true)
        return kingList
      end
    end
    -- 未安装血战包或可用武将不足时自动回退至自由池
    room:setTag("tfj_using_official_pool", false)
    room:sendLog { type = "#TfjPoolFallback", toast = true }
  else
    room:setTag("tfj_using_official_pool", false)
  end

  local pool = room and room.general_pile or nil
  if not pool or #pool == 0 then
    pool = table.map(Fk:getAllGenerals(), Util.NameMapper)
  end
  return pool
end

-- 在所有扩展包加载完毕且 loadDisabled() 执行之后自动解锁白名单
if Fk and type(Fk.addPostLoadFunc) == "function" then
  Fk:addPostLoadFunc(function()
    tfj_pool.unlockBloodyBattlePacks()
  end)
end

-- 若本模块在 postLoad 之后被热加载，也立即执行一次
if Fk and Fk.packages then
  tfj_pool.unlockBloodyBattlePacks()
end

return tfj_pool

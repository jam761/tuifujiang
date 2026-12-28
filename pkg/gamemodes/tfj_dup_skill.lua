-- SPDX-License-Identifier: GPL-3.0-or-later

-- 双同名技能双端懒克隆与房间级动态挂载钩子
-- 规则：主将与副将拥有同名技能时，两份技能独立并存、分别生效（各自独立限次与按钮）

local tfj_dup = {}

local DUP_PREFIX = "tfj_dup__"
local HIDDEN_DUP_PREFIX = "#tfj_dup__"

-- 重入保护：防止 Engine:addSkill 在写入 Fk.skills 前读取 self.skills[skill.name] 再次触发 __index 造成栈溢出
local creating_bases = {}
local creating_keys = {}

---@param name string
---@return string
function tfj_dup.toDupName(name)
  if type(name) ~= "string" or name == "" then
    return name
  end
  if string.sub(name, 1, 1) == "#" then
    if string.sub(name, 1, #HIDDEN_DUP_PREFIX) == HIDDEN_DUP_PREFIX then
      return name
    end
    return HIDDEN_DUP_PREFIX .. string.sub(name, 2)
  end
  if string.sub(name, 1, #DUP_PREFIX) == DUP_PREFIX then
    return name
  end
  return DUP_PREFIX .. name
end

---@param name any
---@return string?
function tfj_dup.fromDupName(name)
  if type(name) ~= "string" then
    return nil
  end
  if string.sub(name, 1, #HIDDEN_DUP_PREFIX) == HIDDEN_DUP_PREFIX then
    return "#" .. string.sub(name, #HIDDEN_DUP_PREFIX + 1)
  end
  if string.sub(name, 1, #DUP_PREFIX) == DUP_PREFIX then
    return string.sub(name, #DUP_PREFIX + 1)
  end
  return nil
end

local function shallowCopyTable(src)
  if type(src) ~= "table" then
    return src
  end
  local dst = {}
  for k, v in pairs(src) do
    dst[k] = v
  end
  return dst
end

local function shallowCopyArray(src)
  if type(src) ~= "table" then
    return {}
  end
  local dst = {}
  for i = 1, #src do
    dst[i] = src[i]
  end
  return dst
end

---@param base_name string
---@return Skill?
function tfj_dup.ensureDupSkill(base_name)
  if type(base_name) ~= "string" or base_name == "" then
    return nil
  end
  local dup_name = tfj_dup.toDupName(base_name)
  if creating_bases[base_name] or creating_keys[dup_name] then
    return rawget(Fk.skills, dup_name)
  end
  local existing = rawget(Fk.skills, dup_name)
  if existing then
    return existing
  end

  local orig_skel = rawget(Fk.skill_skels, base_name)
  local orig_sk = rawget(Fk.skills, base_name)
  if not orig_skel then
    return nil
  end

  local locked_keys = { dup_name }
  creating_bases[base_name] = true
  creating_keys[dup_name] = true

  local function lockSkillTree(sk)
    if not sk then return end
    if sk.name and not creating_keys[sk.name] then
      creating_keys[sk.name] = true
      table.insert(locked_keys, sk.name)
    end
    for _, sub in ipairs(sk.related_skills or {}) do
      lockSkillTree(sub)
    end
  end

  local ok, res = xpcall(function()
    -- 1. 先注册翻译表，确保后续 createSkill() 内部生成子效果时继承正确译名
    local base_tr = Fk:translate(base_name, "zh_CN")
    local tr_table = {
      [dup_name] = base_tr .. "(副)",
      [":" .. dup_name] = Fk:translate(":" .. base_name, "zh_CN"),
    }
    local yang_key = ":" .. base_name .. "_yang"
    local yin_key = ":" .. base_name .. "_yin"
    local yang_tr = Fk:translate(yang_key, "zh_CN")
    local yin_tr = Fk:translate(yin_key, "zh_CN")
    if yang_tr ~= yang_key then
      tr_table[":" .. dup_name .. "_yang"] = yang_tr
    end
    if yin_tr ~= yin_key then
      tr_table[":" .. dup_name .. "_yin"] = yin_tr
    end
    Fk:loadTranslationTable(tr_table)

    -- 2. 基于原 SkillSkeleton 克隆完整骨架
    local dup_skel = fk.CreateSkill {
      name = dup_name,
      tags = shallowCopyArray(orig_skel.tags),
      attached_equip = orig_skel.attached_equip,
      attached_kingdom = shallowCopyArray(orig_skel.attached_kingdom),
      attached_skill_name = orig_skel.attached_skill_name,
      derived_piles = type(orig_skel.derived_piles) == "table" and shallowCopyArray(orig_skel.derived_piles) or orig_skel.derived_piles,
      mode_skill = orig_skel.mode_skill,
      extra = shallowCopyTable(orig_skel.extra or {}),
      related_skills = shallowCopyArray(orig_skel.related_skills),
      add_skills = shallowCopyArray(orig_skel.add_skills),
      mute = orig_skel.mute,
      no_indicate = orig_skel.no_indicate,
      anim_type = orig_skel.anim_type,
      audio_index = type(orig_skel.audio_index) == "table" and shallowCopyTable(orig_skel.audio_index) or orig_skel.audio_index,
      dynamic_name = orig_skel.dynamicName,
      dynamic_desc = orig_skel.dynamicDesc,
      max_branches_use_time = type(orig_skel.max_branches_use_time) == "table"
        and shallowCopyTable(orig_skel.max_branches_use_time)
        or orig_skel.max_branches_use_time,
    }

    dup_skel.max_use_time = shallowCopyTable(orig_skel.max_use_time or {})
    dup_skel.on_acquire = orig_skel.on_acquire
    dup_skel.on_lose = orig_skel.on_lose

    -- 拷贝所有效果 spec（浅拷贝 data/attr 避免互相污染）
    dup_skel.effect_spec_list = {}
    for _, spec in ipairs(orig_skel.effect_spec_list or {}) do
      local k, attr, data = spec[1], spec[2], spec[3]
      table.insert(dup_skel.effect_spec_list, {
        k,
        shallowCopyTable(attr),
        shallowCopyTable(data),
      })
    end

    -- 拷贝辅助主动技 spec，名称同样加镜像前缀
    dup_skel.aux_spec_list = {}
    for _, spec in ipairs(orig_skel.aux_spec_list or {}) do
      local aux_name, attr, data = spec[1], spec[2], spec[3]
      table.insert(dup_skel.aux_spec_list, {
        tfj_dup.toDupName(aux_name),
        shallowCopyTable(attr),
        shallowCopyTable(data),
      })
    end

    -- 拷贝 AI 策略（更新 skill_name 为镜像名）
    if type(orig_skel.ai_strategies) == "table" then
      for klass, list in pairs(orig_skel.ai_strategies) do
        if type(list) == "table" then
          dup_skel.ai_strategies[klass] = {}
          for _, st in ipairs(list) do
            local st_copy = shallowCopyTable(st)
            if type(st_copy) == "table" then
              st_copy.skill_name = dup_name
            end
            table.insert(dup_skel.ai_strategies[klass], st_copy)
          end
        end
      end
    end

    -- 3. 注册骨架并实例化技能进 Fk
    rawset(Fk.skill_skels, dup_name, dup_skel)
    local main_sk = dup_skel:createSkill()
    local pkg = orig_sk and orig_sk.package or nil
    main_sk.package = pkg
    for _, sub in ipairs(main_sk.related_skills or {}) do
      sub.package = pkg
    end
    lockSkillTree(main_sk)
    Fk:addSkill(main_sk)

    -- 注册辅助主动技
    if dup_skel.createAuxSkills then
      for _, aux_sk in ipairs(dup_skel:createAuxSkills()) do
        aux_sk.package = pkg
        lockSkillTree(aux_sk)
        Fk:addSkill(aux_sk)
      end
    end

    return main_sk
  end, debug.traceback)

  -- finally：务必清理本次登记的重入锁
  creating_bases[base_name] = nil
  for _, k in ipairs(locked_keys) do
    creating_keys[k] = nil
  end

  if not ok then
    error(res, 0)
  end
  return res
end

-- 为 Fk.skills / Fk.skill_skels 挂载双端懒加载元表，幂等防重复包装
function tfj_dup.installLazyMetatables()
  local function wrapTable(tbl, ret_skills)
    if type(tbl) ~= "table" then return end
    local old_mt = getmetatable(tbl)
    if old_mt and old_mt._tfj_dup_wrapped then
      return
    end
    local old_index = old_mt and old_mt.__index or nil
    local new_mt = shallowCopyTable(old_mt or {})
    new_mt._tfj_dup_wrapped = true
    new_mt.__index = function(t, k)
      if creating_keys[k] then
        return rawget(t, k)
      end
      local base = tfj_dup.fromDupName(k)
      if base then
        if creating_bases[base] then
          return rawget(t, k)
        end
        tfj_dup.ensureDupSkill(base)
        return rawget(t, k)
      end
      if type(old_index) == "function" then
        return old_index(t, k)
      elseif type(old_index) == "table" then
        return old_index[k]
      end
      return nil
    end
    setmetatable(tbl, new_mt)
  end

  wrapTable(Fk.skills, true)
  wrapTable(Fk.skill_skels, false)
end

-- 在当前 tuifujiang 房间实例上挂载动态同名技能重定向钩子（绝不修改全局 Room 类）
---@param room Room
function tfj_dup.hookRoomSkillAcquire(room)
  if not room or room._tfj_dup_hooked then return end
  room._tfj_dup_hooked = true

  local orig_handle = room.handleAddLoseSkills
  room.handleAddLoseSkills = function(self, player, skill_names, source_skill, sendlog, no_trigger)
    if not player or (player.tag and player.tag["tfj_rebuilding"]) then
      return orig_handle(self, player, skill_names, source_skill, sendlog, no_trigger)
    end

    local list
    if type(skill_names) == "string" then
      if skill_names == "" then
        return orig_handle(self, player, skill_names, source_skill, sendlog, no_trigger)
      end
      list = skill_names:split("|")
    elseif type(skill_names) == "table" then
      list = shallowCopyArray(skill_names)
    else
      return orig_handle(self, player, skill_names, source_skill, sendlog, no_trigger)
    end

    if #list == 0 then
      return orig_handle(self, player, list, source_skill, sendlog, no_trigger)
    end

    local active_map = player.tag and player.tag["tfj_active_deputy_map"] or nil
    if not active_map then
      return orig_handle(self, player, list, source_skill, sendlog, no_trigger)
    end

    local rewritten = {}
    for _, item in ipairs(list) do
      if type(item) == "string" and item ~= "" then
        if string.sub(item, 1, 1) == "-" then
          local actual = string.sub(item, 2)
          local dup_name = tfj_dup.toDupName(actual)
          if active_map[actual] == dup_name and player:hasSkill(dup_name, true, true) then
            -- 当前角色同时持有主将原名技能与副将镜像技能：
            -- 移除主将技能时重定向为移除镜像名，保留原名归还副将侧，确保外部 hasSkill(actual) 仍为真
            active_map[actual] = actual
            table.insert(rewritten, "-" .. dup_name)
          else
            table.insert(rewritten, item)
          end
        else
          if active_map[item] == item and player:hasSkill(item, true, true) then
            -- 副将当前占用原名技能，而外部效果/觉醒正尝试向角色赋予第二份同名技能：
            -- 原名保留给主将侧，副将侧自动补充挂载镜像副本，实现双份独立并存
            local dup_name = tfj_dup.toDupName(item)
            if tfj_dup.ensureDupSkill(item) then
              active_map[item] = dup_name
              table.insert(rewritten, dup_name)
            else
              table.insert(rewritten, item)
            end
          else
            table.insert(rewritten, item)
          end
        end
      end
    end

    return orig_handle(self, player, rewritten, source_skill, sendlog, no_trigger)
  end
end

-- 双端（服务端与客户端）完成所有包加载后自动挂载懒加载元表
if Fk and type(Fk.addPostLoadFunc) == "function" then
  Fk:addPostLoadFunc(function()
    tfj_dup.installLazyMetatables()
  end)
end

-- 若本模块在 postLoad 之后被热加载，也立即挂载一次
if Fk and Fk.skills and Fk.skill_skels then
  tfj_dup.installLazyMetatables()
end

return tfj_dup

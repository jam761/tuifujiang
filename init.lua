-- SPDX-License-Identifier: GPL-3.0-or-later

local extension = Package:new("tuifujiang", Package.SpecialPack)
extension.extensionName = "tuifujiang"

require "packages.tuifujiang.pkg.gamemodes.tfj_dup_skill"

extension:loadSkillSkelsByPath("./packages/tuifujiang/pkg/gamemodes/rule_skills")
extension:addGameMode(require "packages.tuifujiang.pkg.gamemodes.tfj_mode")

Fk:loadTranslationTable {
  ["tuifujiang"] = "22血战·推副将",
}

return {
  extension,
}

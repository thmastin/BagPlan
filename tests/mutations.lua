-- Run with: luajit tests/mutations.lua
-- Applies each mutation to the addon source in memory, runs tests/run.lua, and
-- expects at least one test to fail. A surviving mutation exits non-zero.
local function read(path)
 local file = assert(io.open(path, "rb"))
 local text = file:read("*a")
 file:close()
 return text
end

local mutations = {
 { "BagPlan.lua", "bank open from BankFrame:IsShown() instead of events",
  "    return state.bankOpen\n", "    return BankFrame and BankFrame:IsShown()\n" },
 { "BagPlan.lua", "no bank-open check for DEPOSIT/WITHDRAW",
  "if not BankOpen() then return \"Open your bank", "if false then return \"Open your bank" },
 { "BagPlan.lua", "no-sell-price refusal removed",
  "if info.sellPrice <= 0 then", "if false then" },
 { "BagPlan.lua", "non-gray DELETE allowed without CONFIRM",
  "if info.quality ~= 0 and not action.confirm then\n            return nil", "if false then\n            return nil" },
 { "BagPlan.lua", "soulbound stacks treated as mailable",
  "if action.verb == \"MAIL\" and stack.bound then", "if false then" },
 { "BagPlan.lua", "locked stacks treated as usable",
  "        elseif stack.locked then", "        elseif false then" },
 { "BagPlan.lua", "attachment cap raised to 13",
  "return math.min(Core.MAX_ATTACHMENTS, ATTACHMENTS_MAX_SEND or Core.MAX_ATTACHMENTS)", "return 13" },
 { "BagPlanCore.lua", "mail batch ignores recipient",
  "if action.verb ~= \"MAIL\" or action.recipient:lower() ~= key then break end", "if action.verb ~= \"MAIL\" then break end" },
 { "BagPlan.lua", "count verification always passes",
  "if bags ~= check.expectBags or (check.expectBank and bank ~= check.expectBank) then", "if false then" },
 { "BagPlan.lua", "Do Next runs on import",
  "plan.legacy and \" (legacy header)\" or \"\"), false)\n    Refresh()",
  "plan.legacy and \" (legacy header)\" or \"\"), false)\n    Refresh(); DoNext()" },
 { "BagPlan.lua", "combat guard removed from the click handler",
  "if InCombatLockdown() then SetStatus", "if false then SetStatus" },
 { "BagPlanCore.lua", "legacy header verb restriction removed",
  "if legacy and not Core.LEGACY_VERBS[verb] then", "if false then" },
 { "BagPlan.lua", "split skips the free-slot check",
  "    if not destBag then\n        FailAction(action", "    if false then\n        FailAction(action" },
 { "BagPlan.lua", "mail sent with money attached",
  "SetSendMailMoney(0)", "SetSendMailMoney(1)" },
 { "BagPlan.lua", "bank/merchant batch limited to the current line",
  "for index = currentIndex, #plan.actions do\n        local action = plan.actions[index]\n        if BATCH_GROUP",
  "for index = currentIndex, currentIndex do\n        local action = plan.actions[index]\n        if BATCH_GROUP" },
 { "BagPlan.lua", "batch takes one stack per line",
  "                left = left - stack.count", "                left = 0" },
 { "BagPlan.lua", "split runs before (and instead of) whole-stack moves",
  "    if #result.moves > 0 then RunMoves(result.moves); return end",
  "    if result.split then StartSplit(result.split.action, result.split.stack, result.split.amount); return end\n    if #result.moves > 0 then RunMoves(result.moves); return end" },
 { "BagPlan.lua", "batch count verification always passes",
  "if bags ~= expected.bags or (expected.bank and bank ~= expected.bank) then", "if false then" },
 { "BagPlan.lua", "batch failure blames the first move's line",
  "tostring(expected.bank), bags, tostring(bank)), move.action", "tostring(expected.bank), bags, tostring(bank)), check.action" },
 { "BagPlan.lua", "destination free-slot limit ignored",
  "        if tracker.empty <= 0 then return false end", "        if false then return false end" },
 { "BagPlan.lua", "MAIL split attaches the whole stack",
  "if not PickUpExactly(attachment.stack, attachment.amount) then", "if not PickUpExactly(attachment.stack) then" },
 { "BagPlan.lua", "MAIL attach expects the whole stack count",
  "count = attachment.amount }", "count = attachment.stack.count }" },
 { "BagPlanCore.lua", "MAIL planner attaches the whole stack for a split",
  "local count = kind == \"split\" and amount or stack.count", "local count = stack.count" },
 { "BagPlan.lua", "placeholder ignores focus",
  "placeholder:SetShown(importBox:GetText() == \"\" and not importBox:HasFocus())", "placeholder:SetShown(importBox:GetText() == \"\")" },
 { "BagPlan.lua", "clicking the bordered paste area does not focus",
  "pasteArea:SetScript(\"OnMouseDown\", FocusBox)", "pasteArea:SetScript(\"OnMouseDown\", nil)" },
 { "BagPlan.lua", "auto-open ignores whether lines are runnable there",
  "or frame:IsShown() or not HasRunnableLines(windowKey) then return end", "or frame:IsShown() then return end" },
 { "BagPlan.lua", "auto-open ignores the saved setting",
  "if BagPlanDB.autoOpen == false or frame:IsShown()", "if frame:IsShown()" },
 { "BagPlan.lua", "manual open still auto-closes",
  "local function ShowManually()\n    autoOpenedBy = nil", "local function ShowManually()\n    autoOpenedBy = autoOpenedBy" },
 { "BagPlan.lua", "minimap state not stored in BagPlanDB.minimap",
  "icon:Register(\"BagPlan\", launcher, BagPlanDB.minimap)", "icon:Register(\"BagPlan\", launcher, {})" },
 { "BagPlan.lua", "minimap toggle does not save hide",
  "    BagPlanDB.minimap.hide = not BagPlanDB.minimap.hide", "    local hidden = not BagPlanDB.minimap.hide" },
}

BAGPLAN_EMBEDDED, BAGPLAN_QUIET = true, true
local caught = 0
for index, mutation in ipairs(mutations) do
 local file, name, find, replace = mutation[1], mutation[2], mutation[3], mutation[4]
 local original = read(file)
 local first = original:find(find, 1, true)
 assert(first, "mutation " .. index .. " (" .. name .. ") no longer matches " .. file)
 local mutated = original:sub(1, first - 1) .. replace .. original:sub(first + #find)
 BAGPLAN_READ_SOURCE = function(path)
  if path == file then return mutated end
  return read(path)
 end
 local ok, result = pcall(dofile, "tests/run.lua")
 local killed = not ok or result.failed > 0
 if killed then caught = caught + 1 end
 print(string.format("%s mutation %d: %s%s", killed and "CAUGHT" or "SURVIVED", index, name,
  ok and (" (" .. result.failed .. " failing)") or (" (error: " .. tostring(result) .. ")")))
end
print(string.format("%d of %d mutations caught", caught, #mutations))
if caught < #mutations then os.exit(1) end

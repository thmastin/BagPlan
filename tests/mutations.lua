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
  "    AutoShowForOpenWindows()\n    Refresh()",
  "    AutoShowForOpenWindows()\n    Refresh(); DoNext()" },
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
 { "multi", "MAIL partial split onto the attachment in the attach click (0.2 behavior)", {
  { "BagPlanCore.lua",
   "if kind == \"split\" then return { split = { stack = stack, amount = amount, lineIndex = line.index } } end\n            used[stack] = true\n            attachments[#attachments + 1] = { stack = stack, lineIndex = line.index }\n            perLine[line.index] = (perLine[line.index] or 0) + stack.count\n            remaining = remaining - stack.count",
   "local count = kind == \"split\" and amount or stack.count\n            used[stack] = true\n            attachments[#attachments + 1] = { stack = stack, amount = count, lineIndex = line.index }\n            perLine[line.index] = (perLine[line.index] or 0) + count\n            remaining = remaining - count" },
  { "BagPlan.lua", "if not PickUpExactly(attachment.stack) then", "if not PickUpExactly(attachment.stack, attachment.amount) then" },
  { "BagPlan.lua", "count = attachment.stack.count }", "count = attachment.amount }" } } },
 { "BagPlanCore.lua", "ChooseStack no longer prefers an exact-count stack",
  "    if exact then return \"whole\", exact end", "    if false then return \"whole\", exact end" },
 { "BagPlan.lua", "MAIL split skips the free bag slot check",
  "        if not destBag then\n            FailAction(splitAction", "        if false then\n            FailAction(splitAction" },
 { "BagPlan.lua", "successful import keeps the pasted text",
  "    importBox:SetText(\"\")\n    importBox:ClearFocus()", "    -- not cleared" },
 { "BagPlan.lua", "placeholder ignores focus",
  "placeholder:SetShown(importBox:GetText() == \"\" and not importBox:HasFocus())", "placeholder:SetShown(importBox:GetText() == \"\")" },
 { "BagPlan.lua", "clicking the bordered paste area does not focus",
  "pasteArea:SetScript(\"OnMouseDown\", FocusBox)", "pasteArea:SetScript(\"OnMouseDown\", nil)" },
 { "BagPlan.lua", "auto-open ignores whether lines are runnable there",
  "or frame:IsShown() or not UsefulAt(windowKey) then return end", "or frame:IsShown() then return end" },
 { "BagPlan.lua", "auto-open needs runnable lines again (0.2.0: no plan, no window)",
  "return HasRunnableLines(windowKey) or not HasRunnableLines(nil)", "return HasRunnableLines(windowKey)" },
 { "BagPlan.lua", "import does not show the window for an open bank/merchant/mailbox",
  "    AutoShowForOpenWindows()\n    Refresh()", "    Refresh()" }, { "BagPlan.lua", "auto-open ignores the saved setting",
  "if BagPlanDB.autoOpen == false or frame:IsShown()", "if frame:IsShown()" },
 { "BagPlan.lua", "manual open still auto-closes",
  "local function ShowManually()\n    autoOpenedBy = nil", "local function ShowManually()\n    autoOpenedBy = autoOpenedBy" },
 { "BagPlan.lua", "minimap state not stored in BagPlanDB.minimap",
  "icon:Register(\"BagPlan\", launcher, BagPlanDB.minimap)", "icon:Register(\"BagPlan\", launcher, {})" },
 { "BagPlan.lua", "minimap toggle does not save hide",
  "    BagPlanDB.minimap.hide = not BagPlanDB.minimap.hide", "    local hidden = not BagPlanDB.minimap.hide" },
 { "BagPlan.lua", "Forever mail hide event ignored (mailbox never closes without MAIL_CLOSED)",
  "        event = \"MAIL_CLOSED\"", "        return" },
 { "BagPlan.lua", "interaction-manager hide closes the mailbox for any interaction type",
  "        if ... ~= mailType then return end", "        local _ = mailType" },
}

BAGPLAN_EMBEDDED, BAGPLAN_QUIET = true, true
local caught = 0
for index, mutation in ipairs(mutations) do
 local name = mutation[2]
 local edits = mutation[1] == "multi" and mutation[3] or { { mutation[1], mutation[3], mutation[4] } }
 local mutated = {}
 for _, edit in ipairs(edits) do
  local file, find, replace = edit[1], edit[2], edit[3]
  local original = mutated[file] or read(file)
  local first = original:find(find, 1, true)
  assert(first, "mutation " .. index .. " (" .. name .. ") no longer matches " .. file)
  mutated[file] = original:sub(1, first - 1) .. replace .. original:sub(first + #find)
 end
 BAGPLAN_READ_SOURCE = function(path)
  return mutated[path] or read(path)
 end
 local ok, result = pcall(dofile, "tests/run.lua")
 local killed = not ok or result.failed > 0
 if killed then caught = caught + 1 end
 print(string.format("%s mutation %d: %s%s", killed and "CAUGHT" or "SURVIVED", index, name,
  ok and (" (" .. result.failed .. " failing)") or (" (error: " .. tostring(result) .. ")")))
end
print(string.format("%d of %d mutations caught", caught, #mutations))
if caught < #mutations then os.exit(1) end

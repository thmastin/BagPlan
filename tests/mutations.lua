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
  "        if not destBag then\n            FailCurrent(", "        if false then\n            FailCurrent(" },
 { "BagPlan.lua", "mail sent with money attached",
  "SetSendMailMoney(0)", "SetSendMailMoney(1)" },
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

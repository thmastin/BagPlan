-- Run with: luajit tests/run.lua   (or lua5.1 tests/run.lua)
local readSource = rawget(_G, "BAGPLAN_READ_SOURCE") or function(path)
 local file = assert(io.open(path, "rb"))
 local text = file:read("*a")
 file:close()
 return text
end
local function loadSource(path) return assert(loadstring(readSource(path), "@" .. path)) end
local quiet = rawget(_G, "BAGPLAN_QUIET")

local ns = {}
loadSource("BagPlanCore.lua")("BagPlan", ns)
local Core = ns.Core
local Mock = dofile("tests/mock_bagplan.lua")(loadSource)

local passed, failed = 0, 0
local function test(name, fn)
 local before = #Mock.clients
 local ok, err = pcall(fn)
 if ok then
  for index = before + 1, #Mock.clients do
   local violations = Mock.clients[index].violations
   if #violations > 0 then ok, err = false, "inventory API called outside a click: " .. table.concat(violations, ", ") end
  end
 end
 if ok then
  passed = passed + 1
  if not quiet then print("PASS " .. name) end
 else
  failed = failed + 1
  if not quiet then print("FAIL " .. name .. ": " .. tostring(err)) end
 end
end

local function plan(...) return table.concat({ "BAGPLAN_V1", ... }, "\n") end
local function has(text, fragment) return tostring(text):find(fragment, 1, true) ~= nil end

local ITEMS = {
 [2589] = { name = "Linen Cloth", quality = 1, maxStack = 20, sellPrice = 13 },
 [4306] = { name = "Silk Cloth", quality = 1, maxStack = 20, sellPrice = 150 },
 [6948] = { name = "Hearthstone", quality = 1, maxStack = 1, sellPrice = 0 },
 [2934] = { name = "Ruined Leather Scraps", quality = 0, maxStack = 20, sellPrice = 3 },
 [1205] = { name = "Melon Juice", quality = 1, maxStack = 20, sellPrice = 25 },
 [5000] = { name = "Bound Trinket", quality = 2, maxStack = 1, sellPrice = 100 },
}
local function client(config)
 config = config or {}
 config.items = config.items or ITEMS
 return Mock.new(config)
end
local function stack(itemID, count, extra)
 local item = { itemID = itemID, count = count }
 for k, v in pairs(extra or {}) do item[k] = v end
 return item
end

---------------------------------------------------------------------------
-- Parser
---------------------------------------------------------------------------

test("BAGPLAN_V1 accepts every action with notes and comments", function()
 local parsed, errors = Core.ParsePlan(plan(
  "# comment line", "", "DEPOSIT 2589 20 -- bank the linen", "WITHDRAW 4306 5",
  "SELL 1205 ALL", "DELETE 2934 3", "DELETE 4306 ALL CONFIRM", "MAIL 2589 ALL Bob -- for tailoring"))
 assert(parsed, errors and errors[1])
 assert(not parsed.legacy and #parsed.actions == 6)
 local a = parsed.actions
 assert(a[1].verb == "DEPOSIT" and a[1].itemID == 2589 and a[1].quantity == 20 and a[1].note == "bank the linen")
 assert(a[1].lineNumber == 4)
 assert(a[3].all and a[3].quantity == nil)
 assert(not a[4].confirm and a[5].confirm and a[5].all)
 assert(a[6].recipient == "Bob" and a[6].note == "for tailoring")
end)

test("MAIL accepts Forever surname recipients with a single space", function()
 local parsed, errors = Core.ParsePlan(plan("MAIL 2589 2 Ledger Oldbeard -- to the bank alt", "MAIL 4306 ALL Ledger Oldbeard"))
 assert(parsed, errors and errors[1])
 assert(parsed.actions[1].recipient == "Ledger Oldbeard" and parsed.actions[1].note == "to the bank alt")
 assert(#Core.MailBatch(parsed.actions, 1) == 2)
 assert(not Core.ValidRecipient("Ledger  Oldbeard") and not Core.ValidRecipient(" Ledger") and not Core.ValidRecipient("Led|ger"))
end)

test("legacy header accepts DEPOSIT and WITHDRAW in space and pipe forms", function()
 local parsed, errors = Core.ParsePlan("GEARX_BANK_PLAN_V1\nDEPOSIT|2589|20\nWITHDRAW||4306||5\nDEPOSIT 1205 3")
 assert(parsed, errors and errors[1])
 assert(parsed.legacy and #parsed.actions == 3)
 assert(parsed.actions[2].verb == "WITHDRAW" and parsed.actions[2].itemID == 4306 and parsed.actions[2].quantity == 5)
end)

test("legacy header rejects SELL, DELETE and MAIL with line numbers", function()
 local parsed, errors = Core.ParsePlan("GEARX_BANK_PLAN_V1\nDEPOSIT|2589|20\nSELL|1205|3\nDELETE 2934 1\nMAIL 2589 1 Bob")
 assert(not parsed and #errors == 3)
 assert(has(errors[1], "Line 3:") and has(errors[1], "legacy"))
 assert(has(errors[2], "Line 4:") and has(errors[3], "Line 5:"))
end)

test("missing or wrong header is rejected on line 1", function()
 for _, text in ipairs({ "", "DEPOSIT 2589 1", "BAGPLAN_V2\nDEPOSIT 2589 1", "bagplan_v1\nDEPOSIT 2589 1" }) do
  local parsed, errors = Core.ParsePlan(text)
  assert(not parsed and has(errors[1], "Line 1:"), text)
 end
 assert(Core.ParsePlan("\239\187\191BAGPLAN_V1\r\nDEPOSIT 2589 1\r\n"), "BOM and CRLF are tolerated")
end)

test("bad lines are all rejected with their line numbers", function()
 local parsed, errors = Core.ParsePlan(plan(
  "DEPOSIT 2589 1", "# fine", "TRADE 2589 1", "DEPOSIT abc 1", "DEPOSIT 2589 ALL", "MAIL 2589 1",
  "DELETE 2934 1 PLEASE", "SELL 1205 0", "MAIL 2589 1 9Bob", "WITHDRAW 2589 1 extra"))
 assert(not parsed, "plan with bad lines must not import")
 local expected = { 4, 5, 6, 7, 8, 9, 10, 11 }
 assert(#errors == #expected, "got " .. #errors .. " errors: " .. table.concat(errors, " / "))
 for i, line in ipairs(expected) do assert(has(errors[i], "Line " .. line .. ":"), errors[i]) end
 assert(not Core.ParsePlan(plan("# only comments")), "a plan with no actions is rejected")
end)

test("ChooseStack prefers exact, then largest smaller stack, then splits the smallest larger", function()
 local s5, s8, s20 = { count = 5 }, { count = 8 }, { count = 20 }
 local kind, chosen, amount = Core.ChooseStack({ s20, s8, s5 }, 8)
 assert(kind == "whole" and chosen == s8)
 kind, chosen = Core.ChooseStack({ s20, s5 }, 9)
 assert(kind == "whole" and chosen == s5)
 kind, chosen, amount = Core.ChooseStack({ s20, s8 }, 3)
 assert(kind == "split" and chosen == s8 and amount == 3)
 assert(Core.ChooseStack({}, 3) == nil)
end)

test("MailBatch groups consecutive lines by recipient, case-insensitively", function()
 local parsed = Core.ParsePlan(plan("MAIL 2589 1 Bob", "MAIL 4306 1 bob", "MAIL 1205 1 Alice", "MAIL 2934 1 Bob"))
 local batch = Core.MailBatch(parsed.actions, 1)
 assert(#batch == 2 and batch[1] == 1 and batch[2] == 2)
 assert(#Core.MailBatch(parsed.actions, 3) == 1)
end)

---------------------------------------------------------------------------
-- Mocked client
---------------------------------------------------------------------------

test("nothing executes on import or from events", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(1205, 5), stack(2934, 3) }, [1] = { stack(4306, 4) } } })
 c.slash()
 c.fire("BANKFRAME_OPENED"); c.fire("MERCHANT_SHOW"); c.fire("MAIL_SHOW")
 c.import(plan("DEPOSIT 2589 20", "SELL 1205 ALL", "DELETE 2934 ALL", "MAIL 4306 ALL Bob", "WITHDRAW 2589 1"))
 assert(c.plan(), "plan should import: " .. tostring(c.status.text))
 for _, event in ipairs({ "BAG_UPDATE", "BAG_UPDATE_DELAYED", "ITEM_LOCK_CHANGED", "GET_ITEM_INFO_RECEIVED",
  "PLAYERBANKSLOTS_CHANGED", "MAIL_SEND_SUCCESS", "BANKFRAME_CLOSED", "MERCHANT_CLOSED", "BANKFRAME_OPENED" }) do
  c.fire(event)
 end
 c.tick(20)
 assert(c.callCount() == 0, "no inventory API may run on import")
 assert(c.count(2589) == 20 and c.count(1205) == 5)
 for index = 1, 5 do assert(c.action(index).done == 0) end
 assert(c.action(1).state == "Current" and c.action(2).state == "Pending")
end)

test("preview shows item names, icons, counts and notes", function()
 local c = client({ bags = { [0] = { stack(2589, 7) } } })
 c.import(plan("DEPOSIT 2589 5 -- keep two", "SELL 6948 1"))
 local text = c.preview.text
 assert(has(text, "Linen Cloth") and has(text, "|T134400:14:14|t") and has(text, "bags 7") and has(text, "bank closed"))
 assert(has(text, "-- keep two"))
 assert(has(text, "no sell price"), "SELL of a no-price item is flagged in preview")
end)

test("bank closed refuses DEPOSIT without touching items", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.import(plan("DEPOSIT 2589 20"))
 assert(not c.doNextButton.enabled, "Do Next is disabled while the bank is closed")
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "Open your bank"))
 assert(c.action(1).state == "Current")
end)

test("Bagnon: BankFrame hidden but BANKFRAME_OPENED fired still deposits", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.blizzardBankShown = false
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20"))
 c.step()
 assert(c.action(1).state == "Complete", tostring(c.status.text))
 assert(c.count(2589) == 0 and c.count(2589, true) == 20)
 local call = c.calls[1]
 assert(call.name == "UseContainerItem" and call.args[4] == 0, "deposit names the character bank type")
 assert(has(c.status.text, "Plan complete"))
end)

test("BankFrame shown without BANKFRAME_OPENED is not treated as open", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.blizzardBankShown = true
 c.import(plan("DEPOSIT 2589 20"))
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0)
end)

test("WITHDRAW moves a whole stack from the bank to bags", function()
 local c = client({ bags = { [6] = { stack(4306, 10) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("WITHDRAW 4306 10"))
 c.step()
 assert(c.action(1).state == "Complete" and c.count(4306) == 10 and c.count(4306, true) == 0)
end)

test("partial DEPOSIT splits the stack into an empty bank slot", function()
 local c = client({ bags = { [0] = { stack(2589, 20) }, [6] = { stack(4306, 1) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 5"))
 c.step()
 assert(c.action(1).state == "Complete", tostring(c.status.text))
 assert(c.count(2589) == 15 and c.count(2589, true) == 5)
 assert(c.calls[1].name == "SplitContainerItem" and c.calls[1].args[3] == 5)
 assert(c.calls[2].name == "PickupContainerItem" and c.calls[2].args[1] == 6 and c.calls[2].args[2] == 2)
end)

test("partial quantity with no free slot says so and stops the plan", function()
 local full = {}
 for slot = 1, 4 do full[slot] = stack(4306, 1) end
 local c = client({ bags = { [0] = { stack(2589, 20) }, [6] = full, [7] = full }, bankSize = 4 })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 5", "DEPOSIT 4306 1"))
 c.forceClick(c.doNextButton)
 assert(c.action(1).state == "Failed" and has(c.status.text, "No free bank slot"), tostring(c.status.text))
 assert(c.action(2).state == "Pending" and select(2, c.plan()) == nil)
 assert(c.callCount() == 0 and not c.doNextButton.enabled and not c.skipButton.enabled)
end)

test("multi-stack quantities move whole stacks first, one per click, then split the rest", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(2589, 20), stack(2589, 3) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 25"))
 c.step()
 assert(c.action(1).state == "Current" and c.action(1).done == 20)
 c.step()
 assert(c.action(1).state == "Current" and c.action(1).done == 23)
 c.step()
 assert(c.action(1).state == "Complete" and c.count(2589, true) == 25 and c.count(2589) == 18)
 assert(c.callCount("SplitContainerItem") == 1 and c.callCount("UseContainerItem") == 2)
end)

test("SELL refuses items with no sell price", function()
 local c = client({ bags = { [0] = { stack(6948, 1) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("SELL 6948 1"))
 c.forceClick(c.doNextButton)
 assert(c.action(1).state == "Failed" and has(c.status.text, "no sell price"))
 assert(c.callCount() == 0 and c.count(6948) == 1)
end)

test("SELL ALL sells each stack on its own click and verifies", function()
 local c = client({ bags = { [0] = { stack(1205, 5), stack(1205, 7) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("SELL 1205 ALL"))
 c.step()
 assert(c.action(1).state == "Current" and c.action(1).target == 12)
 c.step()
 assert(c.action(1).state == "Complete" and c.sold[1205] == 12 and c.count(1205) == 0)
end)

test("partial SELL splits into an empty bag slot first, then sells that stack", function()
 local c = client({ bags = { [0] = { stack(1205, 10) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("SELL 1205 4"))
 c.step()
 assert(c.action(1).state == "Current" and c.count(1205) == 10 and c.sold[1205] == nil)
 assert(c.containers[0][2] and c.containers[0][2].count == 4)
 c.step()
 assert(c.action(1).state == "Complete" and c.sold[1205] == 4 and c.count(1205) == 6)
end)

test("SELL needs the merchant open and refuses while the bank is open", function()
 local c = client({ bags = { [0] = { stack(1205, 5) } } })
 c.import(plan("SELL 1205 5"))
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "Open a merchant"))
 c.fire("MERCHANT_SHOW"); c.fire("BANKFRAME_OPENED")
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "Close the bank"))
end)

test("DELETE refuses non-gray items without CONFIRM and warns in red", function()
 local c = client({ bags = { [0] = { stack(4306, 5) } } })
 c.import(plan("DELETE 4306 5"))
 assert(has(c.preview.text, "|cffff4444WARNING: not a gray item"))
 c.forceClick(c.doNextButton)
 assert(c.action(1).state == "Failed" and has(c.status.text, "add CONFIRM"))
 assert(c.callCount() == 0 and c.count(4306) == 5)
end)

test("DELETE with CONFIRM destroys a non-gray item; gray needs no flag", function()
 local c = client({ bags = { [0] = { stack(4306, 5), stack(2934, 3) } } })
 c.import(plan("DELETE 4306 5 CONFIRM", "DELETE 2934 ALL"))
 assert(has(c.preview.text, "|cffff4444WARNING: not a gray item. CONFIRM is set"))
 c.step()
 assert(c.action(1).state == "Complete" and c.deleted[4306] == 5)
 c.step()
 assert(c.action(2).state == "Complete" and c.deleted[2934] == 3 and c.count(2934) == 0)
end)

test("MAIL batches consecutive lines per recipient: attach click, then send click", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(2589, 6), stack(4306, 5) }, [1] = { stack(1205, 2) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 ALL Bob", "MAIL 4306 5 bob", "MAIL 1205 2 Alice"))
 c.step()
 assert(c.doNextButton.text == "Send Mail" and #c.mails == 0)
 local attached = 0
 for _ in pairs(c.attach) do attached = attached + 1 end
 assert(attached == 3, "Bob's three stacks share one mail")
 c.step()
 assert(#c.mails == 1 and c.mails[1].recipient == "Bob" and c.mails[1].subject == "BagPlan")
 assert(c.mails[1].money == 0 and c.mails[1].cod == 0 and #c.mails[1].items == 3)
 assert(c.action(1).state == "Complete" and c.action(2).state == "Complete" and c.action(3).state == "Current")
 assert(c.count(2589) == 0 and c.count(4306) == 0)
 c.step(); c.step()
 assert(#c.mails == 2 and c.mails[2].recipient == "Alice" and c.action(3).state == "Complete")
 assert(c.callCount("SetSendMailMoney") == 2 and c.callCount("SetSendMailCOD") == 2)
end)

test("MAIL caps each mail at 12 attachments and continues in the next mail", function()
 local bag0, bag1 = {}, {}
 for slot = 1, 8 do bag0[slot] = stack(2589, 1) end
 for slot = 1, 6 do bag1[slot] = stack(4306, 1) end
 local c = client({ bags = { [0] = bag0, [1] = bag1 }, bagSizes = { [0] = 8, [1] = 8 } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 8 Bob", "MAIL 4306 6 Bob"))
 c.step(); c.step()
 assert(#c.mails == 1 and #c.mails[1].items == 12)
 assert(c.action(1).state == "Complete" and c.action(2).state == "Current" and c.action(2).done == 4)
 c.step(); c.step()
 assert(#c.mails == 2 and #c.mails[2].items == 2 and c.action(2).state == "Complete")
end)

test("MAIL partial quantity splits first, then attaches the exact stack", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 3 Bob"))
 c.step()
 assert(c.doNextButton.text == "Do Next" and c.containers[0][2].count == 3)
 c.step(); c.step()
 assert(#c.mails == 1 and c.mails[1].items[1].count == 3 and c.count(2589) == 17)
end)

test("MAIL refuses soulbound items with a reason", function()
 local c = client({ bags = { [0] = { stack(5000, 1, { bound = true }) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 5000 1 Bob"))
 assert(has(c.preview.text, "soulbound"))
 c.forceClick(c.doNextButton)
 assert(c.action(1).state == "Failed" and has(c.status.text, "soulbound"))
 assert(c.callCount() == 0)
end)

test("MAIL ALL leaves soulbound copies behind", function()
 local c = client({ bags = { [0] = { stack(2589, 5, { bound = true }), stack(2589, 4) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 ALL Bob"))
 c.step(); c.step()
 assert(#c.mails == 1 and c.mails[1].items[1].count == 4 and c.count(2589) == 5)
end)

test("MAIL needs the Send Mail tab", function()
 local c = client({ bags = { [0] = { stack(2589, 5) } } })
 c.fire("MAIL_SHOW")
 c.sendTab = false
 c.import(plan("MAIL 2589 5 Bob"))
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "Send Mail tab"))
end)

test("MAIL_FAILED fails the line and stops the plan", function()
 local c = client({ bags = { [0] = { stack(2589, 5) } } })
 c.fire("MAIL_SHOW")
 c.mailFails = true
 c.import(plan("MAIL 2589 5 Bob", "MAIL 2589 1 Alice"))
 c.step(); c.step()
 assert(c.action(1).state == "Failed" and has(c.status.text, "MAIL_FAILED"))
 assert(c.action(2).state == "Pending")
end)

test("verification failure stops the plan", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(4306, 2) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20", "DEPOSIT 4306 2"))
 c.brokenActions = true
 c.step()
 c.tick(10)
 assert(c.action(1).state == "Failed" and has(c.status.text, "not confirmed"), tostring(c.status.text))
 assert(c.action(2).state == "Pending" and not c.doNextButton.enabled)
 local calls = c.callCount()
 c.brokenActions = false
 c.forceClick(c.doNextButton)
 assert(c.callCount() == calls and c.count(4306) == 2, "nothing runs after a failure")
end)

test("Do Next is disabled in combat and its handler refuses", function()
 local c = client({ bags = { [0] = { stack(2934, 3) } } })
 c.import(plan("DELETE 2934 3"))
 assert(c.doNextButton.enabled)
 c.fire("PLAYER_REGEN_DISABLED")
 assert(not c.doNextButton.enabled)
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "combat"))
 c.fire("PLAYER_REGEN_ENABLED")
 assert(c.doNextButton.enabled)
end)

test("locked stacks are never acted on", function()
 local c = client({ bags = { [0] = { stack(2934, 3, { locked = true }) } } })
 c.import(plan("DELETE 2934 3"))
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and has(c.status.text, "locked"))
 assert(c.action(1).state == "Current", "a locked stack is a wait, not a failure")
end)

test("UseContainerItem is never used for bank moves while a merchant is open", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.fire("BANKFRAME_OPENED"); c.fire("MERCHANT_SHOW")
 c.import(plan("DEPOSIT 2589 20"))
 c.forceClick(c.doNextButton)
 assert(c.callCount() == 0 and c.count(2589) == 20)
end)

test("Skip and Cancel never touch items", function()
 local c = client({ bags = { [0] = { stack(2934, 3), stack(4306, 1) } } })
 c.import(plan("DELETE 2934 3", "DELETE 4306 1 CONFIRM"))
 c.click(c.skipButton)
 assert(c.action(1).state == "Skipped" and c.action(2).state == "Current")
 c.click(c.cancelButton)
 assert(c.plan() == nil and c.callCount() == 0 and c.count(2934) == 3)
end)

test("window position is saved on drag and restored on load", function()
 local c = client()
 c.frame.dragTo = { "TOPLEFT", c.env.UIParent, "TOPLEFT", 120, -80 }
 c.frame.scripts.OnDragStop(c.frame)
 local saved = c.env.BagPlanDB.position
 assert(saved.point == "TOPLEFT" and saved.x == 120 and saved.y == -80)
 local again = client({ saved = { position = saved } })
 local point, _, _, x, y = again.frame:GetPoint()
 assert(point == "TOPLEFT" and x == 120 and y == -80)
end)

if not quiet then print(string.format("%d passed, %d failed", passed, failed)) end
if rawget(_G, "BAGPLAN_EMBEDDED") then return { passed = passed, failed = failed } end
if failed > 0 then os.exit(1) end

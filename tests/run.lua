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

test("multi-stack quantities move all whole stacks in one click, then split the rest", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(2589, 20), stack(2589, 3) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 25"))
 c.step()
 assert(c.action(1).state == "Current" and c.action(1).done == 23)
 assert(c.callCount("UseContainerItem") == 2 and c.callCount("SplitContainerItem") == 0)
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

test("SELL ALL sells every stack in one click and verifies", function()
 local c = client({ bags = { [0] = { stack(1205, 5), stack(1205, 7) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("SELL 1205 ALL"))
 c.step()
 assert(c.action(1).target == 12 and c.callCount("UseContainerItem") == 2)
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

test("MAIL partial splits into a bag slot on its own click, then attaches whole stacks", function()
 -- In-game repro: Linen stacks 1 + 20, MAIL 5. The client attaches a cursor split as the
 -- whole source stack, so the split must land in a bag slot first.
 local c = client({ bags = { [0] = { stack(2589, 1), stack(2589, 20) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 5 Ledger Oldbeard"))
 c.step()
 assert(c.doNextButton.text == "Do Next" and next(c.attach) == nil, "the split click attaches nothing")
 assert(c.callCount("SplitContainerItem") == 1 and c.callCount("ClickSendMailItemButton") == 0)
 assert(c.containers[0][3] and c.containers[0][3].count == 4 and c.containers[0][2].count == 16)
 c.step()
 assert(c.doNextButton.text == "Send Mail", tostring(c.status.text))
 assert(c.callCount("SplitContainerItem") == 1, "the attach click never splits")
 local attached = 0
 for _, a in pairs(c.attach) do attached = attached + a.count; assert(a.count ~= 16) end
 assert(attached == 5)
 c.step()
 assert(#c.mails == 1 and c.mails[1].recipient == "Ledger Oldbeard" and c.count(2589) == 16)
 assert(c.action(1).state == "Complete")
end)

test("MAIL attach picks the exact split stack instead of re-splitting", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 4 Bob"))
 c.step(); c.step()
 assert(c.doNextButton.text == "Send Mail" and c.callCount("SplitContainerItem") == 1)
 assert(c.attach[1].count == 4 and c.attach[1].slot == 2)
 c.step()
 assert(#c.mails == 1 and c.mails[1].items[1].count == 4 and c.count(2589) == 16)
end)

-- Forever is Mainline-family: closing the mailbox fires PLAYER_INTERACTION_MANAGER_FRAME_HIDE
-- (MailInfo = 17) and never MAIL_CLOSED. c.closeMailForever fires only that event.
local function runMailToCompletion(c, lastMailIndex)
 for _ = 1, 10 do
  if c.action(lastMailIndex).state == "Complete" then return end
  c.step()
 end
 error("mail lines did not complete; status: " .. tostring(c.status.text))
end

test("Forever mailbox close (no MAIL_CLOSED) lets SELL run at the next merchant", function()
 local c = client({ bags = { [0] = { stack(4306, 5), stack(2589, 20), stack(2934, 3), stack(1205, 2) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 4306 ALL Bob", "MAIL 2589 5 Bob", "SELL 2934 ALL", "SELL 1205 ALL"))
 runMailToCompletion(c, 2)
 assert(#c.mails >= 1 and c.action(3).state == "Current")
 c.closeMailForever()
 assert(c.state().mailOpen == false)
 c.fire("MERCHANT_SHOW")
 assert(c.doNextButton.enabled, "Do Next stays disabled; status: " .. tostring(c.status.text))
 c.step()
 assert(c.action(3).state == "Complete" and c.action(4).state == "Complete", tostring(c.status.text))
 assert(c.count(2934) == 0 and c.count(1205) == 0)
end)

test("a bank DEPOSIT line is enabled after the Forever mailbox close", function()
 local c = client({ bags = { [0] = { stack(4306, 5), stack(2589, 20) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 4306 ALL Bob", "DEPOSIT 2589 20"))
 runMailToCompletion(c, 1)
 c.closeMailForever()
 c.fire("BANKFRAME_OPENED")
 assert(c.doNextButton.enabled, "Do Next stays disabled; status: " .. tostring(c.status.text))
 c.step()
 assert(c.action(2).state == "Complete" and c.count(2589) == 0)
end)

test("Forever mailbox close with mail attached resets Do Next and reports the items went back", function()
 local c = client({ bags = { [0] = { stack(4306, 5) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 4306 ALL Bob"))
 c.step()
 assert(c.doNextButton.text == "Send Mail")
 c.closeMailForever()
 assert(c.doNextButton.text == "Do Next")
 assert(has(c.status.text, "Mailbox closed; attached items went back"), tostring(c.status.text))
 assert(next(c.attach) == nil and #c.mails == 0)
end)

test("an auto-opened window closes on the Forever mail hide event", function()
 local c = client()
 c.frame:Hide()
 c.fire("MAIL_SHOW")
 assert(c.frame.shown and c.state().autoOpenedBy == "mailOpen")
 c.closeMailForever()
 assert(not c.frame.shown)
 c.closeMailForever()
 c.fire("MAIL_CLOSED")
 assert(not c.frame.shown and c.state().mailOpen == false, "duplicate closes are harmless")
end)

test("interaction-manager hide for a merchant or banker does not touch mailOpen", function()
 local c = client()
 c.fire("MAIL_SHOW")
 c.fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 5)
 c.fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 8)
 assert(c.state().mailOpen == true)
end)

test("MAIL partial with full bags fails with a clear reason", function()
 local full = { stack(2589, 20) }
 for slot = 2, 4 do full[slot] = stack(4306, 1) end
 local c = client({ bags = { [0] = full, [1] = { stack(1205, 1), stack(1205, 1), stack(1205, 1), stack(1205, 1) } } })
 c.fire("MAIL_SHOW")
 c.import(plan("MAIL 2589 3 Bob"))
 c.forceClick(c.doNextButton)
 assert(c.action(1).state == "Failed" and has(c.status.text, "No free bag slot to split 3"), tostring(c.status.text))
 assert(c.callCount() == 0)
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

test("single-step verification failure (DELETE, split) stops the plan", function()
 local c = client({ bags = { [0] = { stack(2934, 3), stack(1205, 10) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("DELETE 2934 3", "SELL 1205 4"))
 c.brokenActions = true
 c.step(); c.tick(10)
 assert(c.action(1).state == "Failed" and has(c.status.text, "not confirmed"), tostring(c.status.text))
 local d = client({ bags = { [0] = { stack(1205, 10) } } })
 d.fire("MERCHANT_SHOW")
 d.import(plan("SELL 1205 4"))
 d.brokenActions = true
 d.step(); d.tick(10)
 assert(d.action(1).state == "Failed" and has(d.status.text, "split"), tostring(d.status.text))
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

test("one bank click runs every runnable DEPOSIT and WITHDRAW whole stack", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(1205, 5) }, [6] = { stack(4306, 10) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20", "DEPOSIT 1205 5", "WITHDRAW 4306 10", "DELETE 2934 1"))
 c.step()
 assert(c.callCount("UseContainerItem") == 3, "all three whole stacks in one click")
 for index = 1, 3 do assert(c.action(index).state == "Complete", "line " .. index .. " " .. c.action(index).state) end
 assert(c.count(2589, true) == 20 and c.count(1205, true) == 5 and c.count(4306) == 10)
 assert(c.action(4).state == "Current", "the batch stops at a line for another window")
end)

test("one merchant click sells every runnable SELL stack of any quality", function()
 local c = client({ bags = { [0] = { stack(1205, 5), stack(2934, 3), stack(4306, 2) }, [1] = { stack(6948, 1) } } })
 c.fire("MERCHANT_SHOW")
 c.import(plan("SELL 1205 ALL", "SELL 2934 ALL", "SELL 4306 2", "SELL 6948 1"))
 c.step()
 assert(c.sold[1205] == 5 and c.sold[2934] == 3 and c.sold[4306] == 2 and c.callCount("UseContainerItem") == 3)
 assert(c.action(4).state == "Current" and c.count(6948) == 1, "no-price line is left for its own turn")
 c.forceClick(c.doNextButton)
 assert(c.action(4).state == "Failed" and has(c.status.text, "no sell price") and c.callCount("UseContainerItem") == 3)
end)

test("a click with whole stacks never also splits; one split per later click", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(1205, 10), stack(4306, 8) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 5", "DEPOSIT 1205 10", "DEPOSIT 4306 3"))
 c.step()
 assert(c.callCount("SplitContainerItem") == 0 and c.callCount("UseContainerItem") == 1)
 assert(c.action(2).state == "Complete" and c.action(1).state == "Current")
 c.step()
 assert(c.callCount("SplitContainerItem") == 1 and c.action(1).state == "Complete" and c.action(3).state == "Current")
 c.step()
 assert(c.callCount("SplitContainerItem") == 2 and c.action(3).state == "Complete")
 assert(c.count(2589, true) == 5 and c.count(4306, true) == 3 and c.count(1205, true) == 10)
end)

test("batches skip locked stacks and still move the rest", function()
 local c = client({ bags = { [0] = { stack(2589, 20, { locked = true }), stack(1205, 5) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20", "DEPOSIT 1205 5"))
 c.step()
 assert(c.callCount("UseContainerItem") == 1 and c.calls[1].args[2] == 2, "only the unlocked stack is used")
 assert(c.action(1).state == "Current" and c.action(1).done == 0 and c.action(2).state == "Complete")
end)

test("batch verification names the failing line and stops the plan", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(1205, 5), stack(4306, 2) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20", "DEPOSIT 1205 5", "DEPOSIT 4306 2"))
 c.brokenItems = { [1205] = true }
 c.step(); c.tick(10)
 assert(c.action(2).state == "Failed", "line 2 is blamed, got " .. c.action(2).state)
 assert(has(c.status.text, "FAILED line 3:") and has(c.status.text, "item 1205"), tostring(c.status.text))
 assert(c.action(1).state ~= "Failed" and c.action(3).state ~= "Failed" and select(2, c.plan()) == nil)
end)

test("batches respect free slots on the destination side", function()
 local c = client({ bags = { [0] = { stack(2589, 20), stack(1205, 5) }, [6] = { stack(4306, 1), stack(4306, 1), stack(4306, 1) },
  [7] = { stack(4306, 1), stack(4306, 1), stack(4306, 1), stack(4306, 1) } } })
 c.fire("BANKFRAME_OPENED")
 c.import(plan("DEPOSIT 2589 20", "DEPOSIT 1205 5"))
 c.step()
 assert(c.callCount("UseContainerItem") == 1 and c.action(1).state == "Complete", tostring(c.status.text))
 c.forceClick(c.doNextButton)
 assert(c.action(2).state == "Failed" and has(c.status.text, "No room in the bank"), tostring(c.status.text))
 assert(c.callCount("UseContainerItem") == 1)
end)

test("paste box has a bordered dark backdrop, a placeholder and click-to-focus", function()
 local c = client()
 assert(#c.pasteArea.edges == 4 and c.placeholder.text == "Click here and paste a BAGPLAN_V1 plan (Ctrl+V)")
 assert(c.placeholder.shown and c.placeholder.color[1] == 0.5)
 c.pasteArea.scripts.OnMouseDown(c.pasteArea, "LeftButton")
 assert(c.importBox:HasFocus() and not c.placeholder.shown, "clicking the bordered area focuses the box")
 c.importBox:ClearFocus()
 assert(c.placeholder.shown, "empty and unfocused shows the placeholder")
 c.importBox:SetText("BAGPLAN_V1")
 assert(not c.placeholder.shown)
 c.importBox:SetText("")
 assert(c.placeholder.shown)
end)

test("a successful import clears the paste box and drops focus; a rejected one keeps the text", function()
 local c = client()
 local bad = plan("DEPOSIT 2589 1", "TRADE 2589 1")
 c.importBox:SetFocus()
 c.import(bad)
 assert(c.plan() == nil and c.importBox.text == bad, "rejected text stays for fixing")
 c.importBox:SetFocus()
 c.import(plan("DEPOSIT 2589 1"))
 assert(c.plan() and c.importBox.text == "" and not c.importBox:HasFocus())
 assert(c.placeholder.shown, "placeholder returns after the box is cleared")
end)

test("auto-opens at a window with runnable lines and closes with it", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.import(plan("DEPOSIT 2589 20"))
 c.frame:Hide()
 c.fire("MERCHANT_SHOW")
 assert(not c.frame.shown, "no SELL lines: the merchant does not open it")
 c.fire("MERCHANT_CLOSED")
 c.fire("BANKFRAME_OPENED")
 assert(c.frame.shown and c.callCount() == 0, "auto-open never acts")
 c.fire("BANKFRAME_CLOSED")
 assert(not c.frame.shown)
end)

test("a manually opened window stays open when the bank closes", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.import(plan("DEPOSIT 2589 20"))
 c.frame:Hide()
 c.fire("BANKFRAME_OPENED")
 c.slash("")
 c.fire("BANKFRAME_CLOSED")
 assert(c.frame.shown, "opening it by hand cancels auto-close")
 c.frame:Hide()
 c.slash("")
 c.fire("BANKFRAME_OPENED"); c.fire("BANKFRAME_CLOSED")
 assert(c.frame.shown)
end)

test("/bagplan auto off disables auto-open and is saved", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.import(plan("DEPOSIT 2589 20"))
 c.frame:Hide()
 assert(c.env.BagPlanDB.autoOpen == true)
 c.slash("auto off")
 assert(c.env.BagPlanDB.autoOpen == false)
 c.fire("BANKFRAME_OPENED")
 assert(not c.frame.shown)
 c.fire("BANKFRAME_CLOSED")
 c.slash("auto on")
 c.fire("BANKFRAME_OPENED")
 assert(c.frame.shown)
end)

test("minimap button registers with LibDBIcon, toggles the window and shows progress", function()
 local c = client({ bags = { [0] = { stack(2934, 3) } } })
 local entry = c.minimap.registered.BagPlan
 assert(entry and entry.db == c.env.BagPlanDB.minimap and entry.object.type == "launcher")
 c.frame:Hide()
 entry.object.OnClick(nil, "LeftButton")
 assert(c.frame.shown)
 entry.object.OnClick(nil, "LeftButton")
 assert(not c.frame.shown)
 c.import(plan("DELETE 2934 3", "DELETE 2934 ALL"))
 local lines = {}
 entry.object.OnTooltipShow({ AddLine = function(_, text) lines[#lines + 1] = text end })
 assert(lines[1] == "BagPlan" and has(lines[2], "0 of 2 line(s) done") and has(lines[2], "next: line 2 DELETE"))
 assert(c.callCount() == 0)
end)

test("auto-opens at the bank with no plan so the paste box is ready, and closes with it", function()
 local c = client()
 c.frame:Hide()
 c.fire("BANKFRAME_OPENED")
 assert(c.frame.shown and c.state().autoOpenedBy == "bankOpen")
 c.fire("BANKFRAME_CLOSED")
 assert(not c.frame.shown)
 c.fire("MERCHANT_SHOW")
 assert(c.frame.shown and c.state().autoOpenedBy == "merchantOpen")
 c.fire("MERCHANT_CLOSED")
 c.fire("MAIL_SHOW")
 assert(c.frame.shown and c.state().autoOpenedBy == "mailOpen")
 c.fire("MAIL_CLOSED")
 assert(not c.frame.shown and c.callCount() == 0)
end)

test("a finished plan auto-opens anywhere for the next paste", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.import(plan("DEPOSIT 2589 20"))
 c.click(c.skipButton)
 c.frame:Hide()
 c.fire("MERCHANT_SHOW")
 assert(c.frame.shown, "nothing left to run: the paste box is useful")
end)

test("importing a plan with its window already open shows the window and closes with it", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.fire("BANKFRAME_OPENED")
 c.frame:Hide()
 c.import(plan("DEPOSIT 2589 20"))
 assert(c.frame.shown and c.state().autoOpenedBy == "bankOpen" and c.callCount() == 0)
 c.fire("BANKFRAME_CLOSED")
 assert(not c.frame.shown)
 c.fire("MERCHANT_SHOW")
 c.frame:Hide()
 c.import(plan("DEPOSIT 2589 20"))
 assert(not c.frame.shown, "a DEPOSIT plan does not need the merchant")
end)

test("auto off never auto-shows, with or without a plan", function()
 local c = client({ bags = { [0] = { stack(2589, 20) } } })
 c.slash("auto off")
 c.frame:Hide()
 c.fire("BANKFRAME_OPENED")
 assert(not c.frame.shown, "no plan")
 c.import(plan("DEPOSIT 2589 20"))
 assert(not c.frame.shown, "import with the bank open")
 c.fire("BANKFRAME_CLOSED"); c.fire("BANKFRAME_OPENED")
 assert(not c.frame.shown, "runnable lines")
end)

test("manual /bagplan with no plan stays up when the bank closes", function()
 local c = client()
 c.frame:Hide()
 c.fire("BANKFRAME_OPENED")
 assert(c.state().autoOpenedBy == "bankOpen")
 c.slash("")
 assert(c.state().autoOpenedBy == nil)
 c.fire("BANKFRAME_CLOSED")
 assert(c.frame.shown)
end)

test("/bagplan minimap toggles the button and saves the hidden state", function()
 local c = client()
 assert(c.minimap.shown.BagPlan == true)
 c.slash("minimap")
 assert(c.env.BagPlanDB.minimap.hide == true and c.minimap.shown.BagPlan == false)
 local again = client({ saved = c.env.BagPlanDB })
 assert(again.minimap.shown.BagPlan == false, "hidden state survives a reload")
 again.slash("minimap")
 assert(again.minimap.shown.BagPlan == true and not again.env.BagPlanDB.minimap.hide)
end)

test("embedded LibStub, CallbackHandler and LibDataBroker load in TOC order", function()
 local toc = readSource("BagPlan.toc")
 local order = {}
 for line in toc:gmatch("[^\r\n]+") do if not line:match("^##") and line:match("%S") then order[#order + 1] = line end end
 assert(order[1] == "Libs\\LibStub\\LibStub.lua" and order[4] == "Libs\\LibDBIcon-1.0\\LibDBIcon-1.0.lua")
 assert(order[5] == "BagPlanCore.lua" and order[6] == "BagPlan.lua")
 local env = setmetatable({}, { __index = _G })
 env._G = env
 env.geterrorhandler = function() return print end
 env.strmatch = string.match
 for index = 1, 3 do
  local chunk = loadSource((order[index]:gsub("\\", "/")))
  setfenv(chunk, env)
  chunk("BagPlan", {})
 end
 local broker = env.LibStub("LibDataBroker-1.1")
 local object = broker:NewDataObject("BagPlanTest", { type = "launcher", text = "x" })
 assert(object and broker:GetDataObjectByName("BagPlanTest") == object)
end)

if not quiet then print(string.format("%d passed, %d failed", passed, failed)) end
if rawget(_G, "BAGPLAN_EMBEDDED") then return { passed = passed, failed = failed } end
if failed > 0 then os.exit(1) end

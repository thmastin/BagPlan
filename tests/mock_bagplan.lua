-- Mocked WoW Forever client for BagPlan. Simulates bags, character bank tabs,
-- merchant, mailbox and cursor well enough to drive the real addon files.
-- Every inventory-changing API records whether it was called inside a click.
return function(loadSource)
 local M = { clients = {} }
 local BANK_TABS = { 6, 7 }

 function M.new(config)
  config = config or {}
  local c = { now = 100, combat = false, bankOpen = false, merchantOpen = false, mailOpen = false,
   sendTab = true, blizzardBankShown = false, inClick = false, calls = {}, violations = {}, chat = {},
   attach = {}, mails = {}, queued = {}, sold = {}, deleted = {}, brokenActions = false, mailFails = false,
   items = config.items or {}, containers = {}, widgets = {} }
  M.clients[#M.clients + 1] = c
  local numBagSlots = config.numBagSlots or 1
  for bag = 0, numBagSlots do c.containers[bag] = { size = (config.bagSizes or {})[bag] or 4 } end
  for _, tab in ipairs(BANK_TABS) do c.containers[tab] = { size = (config.bankSize or 4) } end
  for bag, slots in pairs(config.bags or {}) do
   for slot, item in pairs(slots) do c.containers[bag][slot] = item end
  end

  local function isBank(bag) return bag >= 6 end
  local function visible(bag) return c.containers[bag] and (not isBank(bag) or c.bankOpen) end
  local function meta(id) return c.items[id] or {} end
  local function record(name, ...)
   c.calls[#c.calls + 1] = { name = name, args = { ... } }
   if not c.inClick then c.violations[#c.violations + 1] = name end
  end
  function c.callCount(name)
   local n = 0
   for _, call in ipairs(c.calls) do if not name or call.name == name then n = n + 1 end end
   return n
  end

  local function slotItem(bag, slot) return visible(bag) and c.containers[bag][slot] or nil end
  local function removeCount(bag, slot, count)
   local item = c.containers[bag][slot]
   item.count = item.count - count
   if item.count <= 0 then c.containers[bag][slot] = nil end
  end
  local function sideBags(bank)
   local list = {}
   if bank then for _, tab in ipairs(BANK_TABS) do list[#list + 1] = tab end
   else for bag = 0, numBagSlots do list[#list + 1] = bag end end
   return list
  end
  local function store(bank, itemID, count, template)
   local maxStack = meta(itemID).maxStack or 20
   local plan, left = {}, count
   for _, bag in ipairs(sideBags(bank)) do
    for slot = 1, c.containers[bag].size do
     local item = c.containers[bag][slot]
     if left > 0 and item and item.itemID == itemID and item.count < maxStack then
      local add = math.min(maxStack - item.count, left); plan[#plan + 1] = { item = item, add = add }; left = left - add
     end
    end
   end
   for _, bag in ipairs(sideBags(bank)) do
    for slot = 1, c.containers[bag].size do
     if left > 0 and not c.containers[bag][slot] then
      local add = math.min(maxStack, left)
      plan[#plan + 1] = { bag = bag, slot = slot, add = add }; left = left - add
     end
    end
   end
   if left > 0 then return false end
   for _, step in ipairs(plan) do
    if step.item then step.item.count = step.item.count + step.add
    else c.containers[step.bag][step.slot] = { itemID = itemID, count = step.add, bound = template.bound, noValue = template.noValue } end
   end
   return true
  end

  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.BagPlanDB = config.saved
  env.NUM_BAG_SLOTS = numBagSlots
  env.NUM_REAGENTBAG_SLOTS = 0
  env.ATTACHMENTS_MAX_SEND = 12
  env.Enum = { BankType = { Character = 0, Guild = 1, Account = 2 }, BagIndex = { ReagentBag = 5 },
   PlayerInteractionType = { Merchant = 5, Banker = 8, MailInfo = 17 } }
  env.Constants = { InventoryConstants = { NumBagSlots = numBagSlots, NumReagentBagSlots = 0 } }
  c.minimap = { registered = {}, shown = {} }
  if not config.noLibs then
   local broker = { objects = {} }
   function broker:NewDataObject(name, data) self.objects[name] = data; c.minimap.object = data; return data end
   local icon = {}
   function icon:Register(name, object, db) c.minimap.registered[name] = { object = object, db = db }; c.minimap.shown[name] = not db.hide end
   function icon:Show(name) c.minimap.shown[name] = true end
   function icon:Hide(name) c.minimap.shown[name] = false end
   local libs = { ["LibDataBroker-1.1"] = broker, ["LibDBIcon-1.0"] = icon }
   env.LibStub = setmetatable({}, { __call = function(_, name, silent)
    if not libs[name] and not silent then error("no lib " .. name) end
    return libs[name]
   end })
  end
  env.GetTime = function() return c.now end
  env.InCombatLockdown = function() return c.combat end
  env.UIParent = { name = "UIParent" }
  env.UISpecialFrames = {}
  env.SlashCmdList = {}
  env.ChatFontNormal = {}
  env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) c.chat[#c.chat + 1] = text end }
  env.BankFrame = { IsShown = function() return c.blizzardBankShown end }
  env.SendMailFrame = { IsVisible = function() return c.mailOpen and c.sendTab end }
  env.C_Bank = { FetchPurchasedBankTabIDs = function(bankType)
   assert(bankType == 0, "only the character bank is read")
   return { BANK_TABS[1], BANK_TABS[2] }
  end }
  env.C_Item = {
   GetItemInfo = function(id)
    local m = c.items[id]
    if not m or m.uncached then return nil end
    return m.name, "|Hitem:" .. id .. "|h", m.quality, 1, 1, "Type", "Sub", m.maxStack or 20, "", m.icon or 134400, m.sellPrice
   end,
   GetItemIconByID = function() return 134400 end,
   RequestLoadItemDataByID = function(id) c.requested = id end,
  }
  env.C_Container = {
   GetContainerNumSlots = function(bag) return visible(bag) and c.containers[bag].size or 0 end,
   GetContainerNumFreeSlots = function(bag)
    local free = 0
    if visible(bag) then for slot = 1, c.containers[bag].size do if not c.containers[bag][slot] then free = free + 1 end end end
    return free, 0
   end,
   GetContainerItemInfo = function(bag, slot)
    local item = slotItem(bag, slot)
    if not item then return nil end
    return { itemID = item.itemID, stackCount = item.count, isLocked = item.locked or false, quality = meta(item.itemID).quality,
     isBound = item.bound or false, hasNoValue = item.noValue or false, hyperlink = "|Hitem:" .. item.itemID .. "|h",
     iconFileID = 134400, itemName = meta(item.itemID).name or "" }
   end,
   PickupContainerItem = function(bag, slot)
    record("PickupContainerItem", bag, slot)
    local item = slotItem(bag, slot)
    if c.cursor then
     local cursor = c.cursor
     if c.brokenActions then c.cursor = nil; return end
     if item then error("mock: placing onto an occupied slot is not simulated") end
     c.containers[bag][slot] = { itemID = cursor.itemID, count = cursor.count, bound = cursor.bound }
     removeCount(cursor.bag, cursor.slot, cursor.count)
     c.cursor = nil
    elseif item then
     c.cursor = { bag = bag, slot = slot, itemID = item.itemID, count = item.count, bound = item.bound }
    end
   end,
   SplitContainerItem = function(bag, slot, amount)
    record("SplitContainerItem", bag, slot, amount)
    local item = slotItem(bag, slot)
    assert(item and amount < item.count and not item.locked, "mock: invalid split")
    c.cursor = { bag = bag, slot = slot, itemID = item.itemID, count = amount, bound = item.bound }
   end,
   UseContainerItem = function(bag, slot, unit, bankType)
    record("UseContainerItem", bag, slot, unit, bankType)
    local item = slotItem(bag, slot)
    if not item or item.locked or c.brokenActions or (c.brokenItems and c.brokenItems[item.itemID]) then return end
    if c.merchantOpen and not isBank(bag) then
     if item.noValue or (meta(item.itemID).sellPrice or 0) <= 0 then return end
     c.sold[item.itemID] = (c.sold[item.itemID] or 0) + item.count
     c.containers[bag][slot] = nil
    elseif c.bankOpen then
     if not isBank(bag) and bankType ~= 0 then return end
     if store(not isBank(bag), item.itemID, item.count, item) then c.containers[bag][slot] = nil end
    end
   end,
  }
  env.GetCursorInfo = function()
   if c.cursor then return "item", c.cursor.itemID, "|Hitem:" .. c.cursor.itemID .. "|h" end
  end
  env.ClearCursor = function() c.cursor = nil end
  env.DeleteCursorItem = function()
   record("DeleteCursorItem")
   local cursor = c.cursor
   if not cursor or c.brokenActions then return end
   c.deleted[cursor.itemID] = (c.deleted[cursor.itemID] or 0) + cursor.count
   removeCount(cursor.bag, cursor.slot, cursor.count)
   c.cursor = nil
  end
  env.ClickSendMailItemButton = function(index)
   record("ClickSendMailItemButton", index)
   local cursor = c.cursor
   assert(cursor and not c.attach[index], "mock: invalid attach")
   if not c.brokenActions then
    -- Like the Forever client: the attachment is the cursor item's whole SOURCE stack,
    -- even when the cursor holds a split of it.
    local source = c.containers[cursor.bag][cursor.slot]
    c.attach[index] = { bag = cursor.bag, slot = cursor.slot, itemID = source.itemID, count = source.count }
    source.locked = true
   end
   c.cursor = nil
  end
  env.GetSendMailItem = function(index)
   local a = c.attach[index]
   if a then return meta(a.itemID).name, a.itemID, 134400, a.count, meta(a.itemID).quality end
  end
  env.SetSendMailCOD = function(value) record("SetSendMailCOD", value); c.cod = value end
  env.SetSendMailMoney = function(value) record("SetSendMailMoney", value); c.money = value end
  env.SendMail = function(recipient, subject, body)
   record("SendMail", recipient, subject, body)
   local mail = { recipient = recipient, subject = subject, body = body, money = c.money, cod = c.cod, items = {} }
   if c.mailFails then c.queued[#c.queued + 1] = { "MAIL_FAILED" }; return end
   for index, a in pairs(c.attach) do
    mail.items[#mail.items + 1] = { itemID = a.itemID, count = a.count }
    removeCount(a.bag, a.slot, a.count)
   end
   c.attach = {}
   c.mails[#c.mails + 1] = mail
   c.queued[#c.queued + 1] = { "MAIL_SEND_SUCCESS" }
  end

  local function widget(kind, name, parent, template)
   local obj = { kind = kind, name = name, parent = parent, template = template, scripts = {}, events = {},
    text = "", shown = kind ~= "Frame" or true, enabled = true }
   local methods = {}
   for _, noop in ipairs({ "SetSize", "SetFrameStrata", "SetMovable", "SetClampedToScreen", "EnableMouse",
    "RegisterForDrag", "SetAllPoints", "SetJustifyH", "SetMultiLine", "SetAutoFocus",
    "SetFontObject", "SetWidth", "SetHeight", "SetScrollChild", "StartMoving" }) do
    methods[noop] = function() end
   end
   function methods.SetPoint(self, ...) self.point = { ... } end
   function methods.ClearAllPoints(self) self.point = nil end
   function methods.GetPoint(self)
    local p = self.point or { "CENTER" }
    if type(p[2]) == "table" then return p[1], p[2], p[3], p[4], p[5] end
    return p[1], nil, p[1], p[2] or 0, p[3] or 0
   end
   function methods.StopMovingOrSizing(self) if self.dragTo then self.point = self.dragTo end end
   function methods.SetScript(self, key, fn) self.scripts[key] = fn end
   function methods.RegisterEvent(self, event) self.events[event] = true end
   function methods.SetText(self, value)
    self.text = value
    if self.kind == "EditBox" and self.scripts.OnTextChanged then self.scripts.OnTextChanged(self, false) end
   end
   function methods.GetText(self) return self.text end
   function methods.GetStringHeight(self) return 14 end
   function methods.Show(self)
    local was = self.shown; self.shown = true
    if not was and self.scripts.OnShow then self.scripts.OnShow(self) end
   end
   function methods.Hide(self)
    local was = self.shown; self.shown = false
    if was and self.scripts.OnHide then self.scripts.OnHide(self) end
   end
   function methods.SetShown(self, value) if value then self:Show() else self:Hide() end end
   function methods.SetFocus(self)
    self.focused = true
    if self.scripts.OnEditFocusGained then self.scripts.OnEditFocusGained(self) end
   end
   function methods.ClearFocus(self)
    local was = self.focused; self.focused = false
    if was and self.scripts.OnEditFocusLost then self.scripts.OnEditFocusLost(self) end
   end
   function methods.HasFocus(self) return self.focused and true or false end
   function methods.SetTextColor(self, r, g, b) self.color = { r, g, b } end
   function methods.SetColorTexture(self, r, g, b, a) self.color = { r, g, b, a } end
   function methods.IsShown(self) return self.shown end
   function methods.Enable(self) self.enabled = true end
   function methods.Disable(self) self.enabled = false end
   function methods.IsEnabled(self) return self.enabled end
   function methods.CreateTexture(self) return widget("Texture", nil, self) end
   function methods.CreateFontString(self, _, _, fontTemplate)
    local fs = widget("FontString", nil, self, fontTemplate)
    c.widgets[#c.widgets + 1] = fs
    return fs
   end
   setmetatable(obj, { __index = function(_, key)
    if methods[key] then return methods[key] end
    if not tostring(key):match("^%u") then return nil end
    error("unknown mock widget method: " .. tostring(key) .. " on " .. kind, 2)
   end })
   return obj
  end
  env.CreateFrame = function(kind, name, parent, template)
   local frame = widget(kind, name, parent, template)
   if kind == "Frame" and name then frame.shown = true end
   c.widgets[#c.widgets + 1] = frame
   if name then env[name] = frame end
   return frame
  end

  local ns = {}
  for _, file in ipairs({ "BagPlanCore.lua", "BagPlan.lua" }) do
   local chunk = loadSource(file)
   setfenv(chunk, env)
   chunk("BagPlan", ns)
  end
  c.env, c.ns = env, ns
  c.frame = env.BagPlanFrame
  local buttons = {}
  for _, w in ipairs(c.widgets) do
   if w.kind == "Button" and w.template == "UIPanelButtonTemplate" then buttons[#buttons + 1] = w end
   if w.kind == "Frame" and not w.name and w.events.ADDON_LOADED then c.eventFrame = w end
  end
  local widgets = ns.Widgets
  c.importBox, c.preview, c.status = widgets.importBox, widgets.preview, widgets.status
  c.pasteArea, c.placeholder = widgets.pasteArea, widgets.placeholder
  c.importButton, c.doNextButton, c.skipButton, c.cancelButton = buttons[1], buttons[2], buttons[3], buttons[4]
  assert(c.eventFrame and c.preview and c.status and c.cancelButton, "mock could not find addon widgets")

  function c.fire(event, ...)
   if event == "BANKFRAME_OPENED" then c.bankOpen = true elseif event == "BANKFRAME_CLOSED" then c.bankOpen = false
   elseif event == "MERCHANT_SHOW" then c.merchantOpen = true elseif event == "MERCHANT_CLOSED" then c.merchantOpen = false
   elseif event == "MAIL_SHOW" then c.mailOpen = true
   elseif event == "MAIL_CLOSED" or (event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" and ... == 17) then
    c.mailOpen = false
    for _, a in pairs(c.attach) do local item = c.containers[a.bag][a.slot]; if item then item.locked = false end end
    c.attach = {}
   elseif event == "PLAYER_REGEN_DISABLED" then c.combat = true elseif event == "PLAYER_REGEN_ENABLED" then c.combat = false end
   c.eventFrame.scripts.OnEvent(c.eventFrame, event, ...)
  end
  -- Forever closes the mailbox through the interaction manager only; MAIL_CLOSED never fires.
  function c.closeMailForever() c.fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 17) end
  -- Advance time, delivering queued server events, then run OnUpdate.
  function c.tick(seconds)
   local steps = math.floor((seconds or 2) / 0.25)
   for stepIndex = 1, steps do
    c.now = c.now + 0.25
    local queued = c.queued; c.queued = {}
    for _, event in ipairs(queued) do c.fire(event[1]) end
    if stepIndex == 1 then c.fire("BAG_UPDATE_DELAYED") end
    c.eventFrame.scripts.OnUpdate(c.eventFrame, 0.25)
   end
  end
  -- A real click: disabled buttons do nothing.
  function c.click(button)
   if not button.enabled then return false end
   return c.forceClick(button)
  end
  -- Calls the handler even if the button is disabled (tests the handler's own guards).
  function c.forceClick(button)
   c.inClick = true
   local ok, err = pcall(button.scripts.OnClick, button, "LeftButton")
   c.inClick = false
   if not ok then error(err, 0) end
   return true
  end
  function c.import(text)
   c.importBox:SetText(text)
   c.click(c.importButton)
  end
  function c.step()
   assert(c.click(c.doNextButton), "Do Next was disabled; status: " .. tostring(c.status.text))
   c.tick(2)
  end
  function c.slash(message) env.SlashCmdList.BAGPLAN(message or "") end
  function c.plan() return ns.GetPlan() end
  function c.state() return { autoOpenedBy = ns.AutoOpenedBy(), mailOpen = ns.State.mailOpen, bankOpen = ns.State.bankOpen, merchantOpen = ns.State.merchantOpen } end
  function c.action(index) local plan = ns.GetPlan(); return plan and plan.actions[index] end
  function c.count(itemID, bank)
   local total = 0
   for _, bag in ipairs(sideBags(bank)) do
    for slot = 1, c.containers[bag].size do
     local item = c.containers[bag][slot]
     if item and item.itemID == itemID then total = total + item.count end
    end
   end
   return total
  end
  c.fire("ADDON_LOADED", "BagPlan")
  return c
 end
 return M
end

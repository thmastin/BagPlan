-- BagPlan: paste a plan, preview it, then run one inventory action per click.
-- Every inventory call below is made from a button OnClick handler. Event and
-- OnUpdate handlers only observe and verify an action the player already clicked.

local addonName, ns = ...
local Core = ns.Core
local PREFIX = "|cff66ccffBagPlan:|r "
local SETTLE_SECONDS = 1.0
local TIMEOUT_SECONDS = 8
local MAIL_SUBJECT = "BagPlan"
local RED, GREEN, YELLOW, GRAY = "|cffff4444", "|cff66ff99", "|cffffd100", "|cff9d9d9d"

local state = { bankOpen = false, merchantOpen = false, mailOpen = false }
local plan, currentIndex, verification, pendingMail
local PLACEHOLDER = "Click here and paste a " .. Core.HEADER .. " plan (Ctrl+V)"
local frame, importBox, previewText, previewChild, statusText, pasteArea, placeholder
local autoOpenedBy, minimapIcon
local importButton, doNextButton, skipButton, cancelButton

---------------------------------------------------------------------------
-- Client API layer (C_Container first, global container API as fallback)
---------------------------------------------------------------------------

local function NumSlots(bag)
    if C_Container and C_Container.GetContainerNumSlots then return C_Container.GetContainerNumSlots(bag) or 0 end
    if GetContainerNumSlots then return GetContainerNumSlots(bag) or 0 end
    return 0
end

local function ItemAt(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if not info then return nil end
        local link = info.hyperlink
        return { itemID = info.itemID or (link and tonumber(link:match("item:(%d+)"))), link = link,
            count = info.stackCount or 1, locked = info.isLocked and true or false, quality = info.quality,
            bound = info.isBound and true or false, noValue = info.hasNoValue and true or false }
    elseif GetContainerItemInfo then
        local texture, count, locked, quality, _, _, link, _, noValue, itemID, bound = GetContainerItemInfo(bag, slot)
        if not texture and not itemID then return nil end
        return { itemID = itemID or (link and tonumber(link:match("item:(%d+)"))), link = link, count = count or 1,
            locked = locked and true or false, quality = quality, bound = bound and true or false,
            noValue = noValue and true or false }
    end
end

local function ContainerCall(name, ...)
    local fn = C_Container and C_Container[name] or _G[name]
    if type(fn) ~= "function" then error("container API " .. name .. " is unavailable", 0) end
    return fn(...)
end

local function FreeSlotFamily(bag)
    if C_Container and C_Container.GetContainerNumFreeSlots then
        local _, family = C_Container.GetContainerNumFreeSlots(bag)
        return family or 0
    elseif GetContainerNumFreeSlots then
        local _, family = GetContainerNumFreeSlots(bag)
        return family or 0
    end
    return 0
end

local function BagContainers()
    local list = {}
    local constants = Constants and Constants.InventoryConstants
    local last = NUM_BAG_SLOTS or (constants and constants.NumBagSlots) or 4
    for bag = 0, last do list[#list + 1] = { id = bag, destination = true } end
    local reagentBag = Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag
    local reagentSlots = NUM_REAGENTBAG_SLOTS or (constants and constants.NumReagentBagSlots) or 0
    if reagentBag and reagentSlots > 0 then list[#list + 1] = { id = reagentBag, destination = false } end
    return list
end

local function UsesBankTabs()
    return C_Bank and type(C_Bank.FetchPurchasedBankTabIDs) == "function"
        and Enum and Enum.BankType and Enum.BankType.Character ~= nil
end

local function BankContainers()
    local list = {}
    if UsesBankTabs() then
        local ok, ids = pcall(C_Bank.FetchPurchasedBankTabIDs, Enum.BankType.Character)
        if ok and type(ids) == "table" then
            for _, id in ipairs(ids) do list[#list + 1] = { id = id, destination = true } end
        end
        return list
    end
    list[1] = { id = BANK_CONTAINER or -1, destination = true }
    local first = (NUM_BAG_SLOTS or 4) + 1
    for bag = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do list[#list + 1] = { id = bag, destination = true } end
    return list
end

local function BankOpen()
    return state.bankOpen
end

local function Containers(side)
    if side == "bank" then return BankOpen() and BankContainers() or {} end
    return BagContainers()
end

local function Stacks(side, itemID)
    local stacks = {}
    for _, container in ipairs(Containers(side)) do
        for slot = 1, NumSlots(container.id) do
            local item = ItemAt(container.id, slot)
            if item and item.itemID == itemID then
                item.container, item.slot = container.id, slot
                stacks[#stacks + 1] = item
            end
        end
    end
    return stacks
end

local function Count(side, itemID)
    if side == "bank" and not BankOpen() then return nil end
    local total = 0
    for _, stack in ipairs(Stacks(side, itemID)) do total = total + stack.count end
    return total
end

local function ItemInfo(itemID)
    local getInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
    local name, quality, maxStack, icon, sellPrice
    if getInfo then
        local _
        name, _, quality, _, _, _, _, maxStack, _, icon, sellPrice = getInfo(itemID)
    end
    if not name and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
    if not icon then
        local getIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon
        icon = getIcon and getIcon(itemID)
    end
    return { name = name, quality = quality, maxStack = tonumber(maxStack), icon = icon, sellPrice = sellPrice }
end

local function FindEmptySlot(side, itemLink)
    for _, container in ipairs(Containers(side)) do
        if container.destination then
            local family = FreeSlotFamily(container.id)
            local itemFamily = GetItemFamily and itemLink and (GetItemFamily(itemLink) or 0) or 0
            if family == 0 or (bit and bit.band(itemFamily, family) ~= 0) then
                for slot = 1, NumSlots(container.id) do
                    if not ItemAt(container.id, slot) then return container.id, slot end
                end
            end
        end
    end
end

local function CursorItem()
    if not GetCursorInfo then return nil end
    local kind, itemID = GetCursorInfo()
    return kind, itemID
end

local function MaxAttachments()
    return math.min(Core.MAX_ATTACHMENTS, ATTACHMENTS_MAX_SEND or Core.MAX_ATTACHMENTS)
end

local function SendMailAttachments()
    local list = {}
    if not GetSendMailItem then return list end
    for index = 1, MaxAttachments() do
        local _, itemID, _, count = GetSendMailItem(index)
        if itemID then list[index] = { itemID = itemID, count = count or 1 } end
    end
    return list
end

local function SendTabShown()
    if SendMailFrame and SendMailFrame.IsVisible then return SendMailFrame:IsVisible() and true or false end
    return MailFrame and MailFrame.selectedTab == 2 or false
end

---------------------------------------------------------------------------
-- Presentation
---------------------------------------------------------------------------

local function Chat(message)
    if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(message)) end
end

local function SetStatus(message, isError)
    statusText:SetText((isError and RED or GREEN) .. tostring(message) .. "|r")
    if isError then Chat(message) end
end

local function ItemLabel(itemID)
    local info = ItemInfo(itemID)
    local icon = info.icon and ("|T" .. info.icon .. ":14:14|t ") or ""
    return icon .. (info.name or ("item " .. itemID .. " (loading)")) .. " (" .. itemID .. ")"
end

local function QuantityText(action)
    if action.all then
        return action.target and ("ALL (" .. action.target .. ")") or "ALL"
    end
    return tostring(action.quantity)
end

-- Warnings visible in preview. Refusals here are re-checked at execution time.
local function ActionWarnings(action)
    local warnings = {}
    local info = ItemInfo(action.itemID)
    if action.verb == "DELETE" then
        if info.quality == nil then
            warnings[#warnings + 1] = YELLOW .. "Quality not loaded yet; checked again before deleting.|r"
        elseif info.quality ~= 0 and action.confirm then
            warnings[#warnings + 1] = RED .. "WARNING: not a gray item. CONFIRM is set: it will be destroyed permanently.|r"
        elseif info.quality ~= 0 then
            warnings[#warnings + 1] = RED .. "WARNING: not a gray item. Refused unless the line ends with CONFIRM.|r"
        end
    elseif action.verb == "SELL" and info.sellPrice == 0 then
        warnings[#warnings + 1] = RED .. "Refused: this item has no sell price.|r"
    elseif action.verb == "MAIL" then
        local bound = 0
        for _, stack in ipairs(Stacks("bags", action.itemID)) do if stack.bound then bound = bound + stack.count end end
        if bound > 0 then warnings[#warnings + 1] = RED .. bound .. " soulbound in bags; those are never mailed.|r" end
    end
    return warnings
end

local function StateColor(name)
    if name == "Complete" then return GREEN end
    if name == "Failed" then return RED end
    if name == "Current" then return YELLOW end
    return GRAY
end

local function BuildPreview()
    if not plan then return "No plan imported." end
    local output = {}
    for index, action in ipairs(plan.actions) do
        local marker = index == currentIndex and ">> " or "   "
        local target = action.verb == "MAIL" and (" to " .. action.recipient) or ""
        local flag = action.confirm and " CONFIRM" or ""
        output[#output + 1] = string.format("%s%d. %s[%s]|r %s %s x %s%s%s", marker, index, StateColor(action.state),
            action.state, action.verb, QuantityText(action), ItemLabel(action.itemID), target, flag)
        local bank = Count("bank", action.itemID)
        output[#output + 1] = string.format("      line %d   bags %d   bank %s%s", action.lineNumber,
            Count("bags", action.itemID), bank and tostring(bank) or "closed",
            action.done > 0 and ("   done " .. action.done) or "")
        if action.note then output[#output + 1] = "      -- " .. action.note end
        if action.state == "Pending" or action.state == "Current" then
            for _, warning in ipairs(ActionWarnings(action)) do output[#output + 1] = "      " .. warning end
        end
        if action.message then output[#output + 1] = "      " .. action.message end
    end
    local counts = { Complete = 0, Skipped = 0, Failed = 0 }
    for _, action in ipairs(plan.actions) do counts[action.state] = (counts[action.state] or 0) + 1 end
    output[#output + 1] = ""
    output[#output + 1] = string.format("Complete %d   Skipped %d   Failed %d   of %d",
        counts.Complete, counts.Skipped, counts.Failed, #plan.actions)
    return table.concat(output, "\n")
end

local ContextProblem

local function RefreshButtons()
    local action = plan and currentIndex and plan.actions[currentIndex]
    local idle = action and not verification
    doNextButton:SetText(pendingMail and "Send Mail" or "Do Next")
    if idle and not InCombatLockdown() and not ContextProblem(action) then doNextButton:Enable() else doNextButton:Disable() end
    if idle and not pendingMail then skipButton:Enable() else skipButton:Disable() end
    if plan and not verification then cancelButton:Enable() else cancelButton:Disable() end
end

local function Refresh()
    if not frame then return end
    previewText:SetText(BuildPreview())
    previewChild:SetHeight(math.max(200, (previewText:GetStringHeight() or 0) + 12))
    RefreshButtons()
end

---------------------------------------------------------------------------
-- Plan progression
---------------------------------------------------------------------------

local function Advance()
    currentIndex = nil
    for index, action in ipairs(plan.actions) do
        if action.state == "Pending" or action.state == "Current" then
            action.state = "Current"
            currentIndex = index
            break
        end
    end
    Refresh()
    if not currentIndex then SetStatus("Plan complete.", false) end
end

local function FailAction(action, message)
    action.state = "Failed"
    action.message = RED .. "FAILED: " .. message .. "|r"
    verification, pendingMail = nil, nil
    currentIndex = nil
    SetStatus("FAILED line " .. action.lineNumber .. ": " .. message .. " Plan stopped.", true)
    Refresh()
end

local function FailCurrent(message)
    FailAction(plan.actions[currentIndex], message)
end

function ContextProblem(action)
    local verb = action.verb
    if verb == "DEPOSIT" or verb == "WITHDRAW" then
        if not BankOpen() then return "Open your bank to " .. verb:lower() .. "." end
        if state.merchantOpen or state.mailOpen then return "Close the merchant or mailbox before using the bank." end
    elseif verb == "SELL" then
        if not state.merchantOpen then return "Open a merchant to sell." end
        if state.bankOpen or state.mailOpen then return "Close the bank or mailbox before selling." end
    elseif verb == "MAIL" then
        if not state.mailOpen then return "Open a mailbox to mail." end
        if not SendTabShown() then return "Switch the mailbox to the Send Mail tab." end
        if state.bankOpen or state.merchantOpen then return "Close the bank or merchant before mailing." end
    end
    return nil
end

local function ResolveTarget(action, available)
    if action.all and not action.target then action.target = available end
    if not action.all then action.target = action.quantity end
end

-- Content checks shared by every verb. Returns eligible stacks and remaining,
-- or nil, message, hard (hard = fail the line).
local function EligibleStacks(action)
    local side = action.verb == "WITHDRAW" and "bank" or "bags"
    local info = ItemInfo(action.itemID)
    if action.verb == "SELL" then
        if info.sellPrice == nil then return nil, "Item info for " .. action.itemID .. " is still loading; click again." end
        if info.sellPrice <= 0 then return nil, ItemLabel(action.itemID) .. " has no sell price; refusing to sell.", true end
    elseif action.verb == "DELETE" then
        if info.quality == nil then return nil, "Item quality for " .. action.itemID .. " is still loading; click again." end
        if info.quality ~= 0 and not action.confirm then
            return nil, ItemLabel(action.itemID) .. " is not gray; add CONFIRM to the line to delete it.", true
        end
    end
    local eligible, unlocked, locked, bound = {}, 0, 0, 0
    for _, stack in ipairs(Stacks(side, action.itemID)) do
        if action.verb == "MAIL" and stack.bound then
            bound = bound + stack.count
        elseif action.verb == "SELL" and stack.noValue then
            -- the client says this stack cannot be sold
        elseif stack.locked then
            locked = locked + stack.count
        else
            unlocked = unlocked + stack.count
            eligible[#eligible + 1] = stack
        end
    end
    ResolveTarget(action, unlocked + locked)
    local remaining = Core.Remaining(action)
    if remaining <= 0 then
        if action.verb == "MAIL" and bound > 0 and action.done == 0 then
            return nil, ItemLabel(action.itemID) .. " is soulbound; soulbound items are never mailed.", true
        end
        return nil, "Nothing of " .. ItemLabel(action.itemID) .. " left to act on.", true
    end
    if unlocked < remaining then
        if unlocked + locked >= remaining then
            return nil, "A stack of " .. ItemLabel(action.itemID) .. " is locked; wait a moment and click again."
        end
        if action.verb == "MAIL" and bound > 0 then
            return nil, string.format("Need %d unbound %s; %d are soulbound and are never mailed.",
                remaining, ItemLabel(action.itemID), bound), true
        end
        return nil, string.format("Need %d %s in %s; only %d available.", remaining, ItemLabel(action.itemID),
            side == "bank" and "the bank" or "bags", unlocked), true
    end
    return eligible, remaining
end

local function Snapshot(itemIDs)
    local counts = {}
    for itemID in pairs(itemIDs) do
        counts[itemID] = { bags = Count("bags", itemID), bank = Count("bank", itemID) }
    end
    return counts
end

local function StartVerification(record)
    record.started = GetTime()
    record.lastEvent = record.started
    verification = record
    RefreshButtons()
end

local function PickUpExactly(stack, amount)
    if amount and amount < stack.count then
        ContainerCall("SplitContainerItem", stack.container, stack.slot, amount)
    else
        ContainerCall("PickupContainerItem", stack.container, stack.slot)
    end
    local kind, cursorID = CursorItem()
    if kind ~= "item" or cursorID ~= stack.itemID then
        if ClearCursor then ClearCursor() end
        return false
    end
    return true
end

local function OtherSide(verb)
    return verb == "DEPOSIT" and "bank" or verb == "WITHDRAW" and "bags" or nil
end

-- Splits `amount` off `stack` into an empty slot: on the other side for
-- DEPOSIT/WITHDRAW (that completes the amount), in the bags otherwise (a
-- preparation step; the next click acts on the split stack).
local function StartSplit(action, stack, amount)
    local otherSide = OtherSide(action.verb)
    local destSide = otherSide or "bags"
    local destBag, destSlot = FindEmptySlot(destSide, stack.link)
    if not destBag then
        FailAction(action, string.format("No free %s slot to split %d from a stack of %d. Free a slot and re-import.",
            destSide == "bank" and "bank" or "bag", amount, stack.count))
        return
    end
    local record = { action = action, itemID = action.itemID, before = Snapshot({ [action.itemID] = true }),
        dest = { container = destBag, slot = destSlot, count = amount }, prepOnly = otherSide == nil }
    record.moved = record.prepOnly and 0 or amount
    local before = record.before[action.itemID]
    record.expectBags = before.bags + (action.verb == "WITHDRAW" and record.moved or -record.moved)
    record.expectBank = before.bank
    if record.expectBank and otherSide then
        record.expectBank = record.expectBank + (action.verb == "DEPOSIT" and record.moved or -record.moved)
    end
    local ok, problem = pcall(function()
        if not PickUpExactly(stack, amount) then error("split did not put the expected item on the cursor", 0) end
        ContainerCall("PickupContainerItem", destBag, destSlot)
    end)
    if not ok then FailAction(action, tostring(problem)); return end
    record.description = string.format("split %d %s into %s %d slot %d", amount, ItemLabel(action.itemID),
        destSide == "bank" and "bank tab" or "bag", destBag, destSlot)
    SetStatus("Working: " .. record.description .. ". Verifying...", false)
    StartVerification(record)
end

-- DELETE: one stack per click.
local function DoDeleteStep(action)
    local eligible, remaining, hard = EligibleStacks(action)
    if not eligible then
        if hard then FailCurrent(remaining) else SetStatus(remaining, true) end
        return
    end
    local kind, stack, amount = Core.ChooseStack(eligible, remaining)
    if kind == "split" then StartSplit(action, stack, amount); return end
    local record = { action = action, itemID = action.itemID, before = Snapshot({ [action.itemID] = true }), moved = stack.count }
    record.expectBags = record.before[action.itemID].bags - stack.count
    record.expectBank = record.before[action.itemID].bank
    local ok, problem = pcall(function()
        if not PickUpExactly(stack) then error("cursor did not hold the expected item; nothing deleted", 0) end
        DeleteCursorItem()
    end)
    if not ok then FailCurrent(tostring(problem)); return end
    record.description = string.format("DELETE %d %s", stack.count, ItemLabel(action.itemID))
    SetStatus("Working: " .. record.description .. ". Verifying...", false)
    StartVerification(record)
end

local BATCH_GROUP = { DEPOSIT = "bank", WITHDRAW = "bank", SELL = "merchant" }

-- Room on a destination side while planning a batch: each whole-stack move
-- needs one existing stack with enough space, or one empty slot.
local function RoomTracker(side)
    local tracker = { empty = 0, space = {} }
    for _, container in ipairs(Containers(side)) do
        if container.destination and FreeSlotFamily(container.id) == 0 then
            for slot = 1, NumSlots(container.id) do
                local item = ItemAt(container.id, slot)
                if not item then
                    tracker.empty = tracker.empty + 1
                elseif not item.locked then
                    local maxStack = ItemInfo(item.itemID).maxStack
                    if maxStack and maxStack > item.count then
                        tracker.space[item.itemID] = tracker.space[item.itemID] or {}
                        table.insert(tracker.space[item.itemID], maxStack - item.count)
                    end
                end
            end
        end
    end
    function tracker.Take(itemID, count)
        local spaces = tracker.space[itemID] or {}
        for index, space in ipairs(spaces) do
            if space >= count then spaces[index] = space - count; return true end
        end
        if tracker.empty <= 0 then return false end
        tracker.empty = tracker.empty - 1
        return true
    end
    return tracker
end

-- Plans one click at the bank or a merchant: every whole-stack move that is
-- runnable now, across consecutive lines of the same window. A line that
-- needs a split offers it as `split`; it runs only on a click with no moves.
local function PlanBatch()
    local group = BATCH_GROUP[plan.actions[currentIndex].verb]
    local moves, used, direction, rooms = {}, {}, {}, {}
    local split, waiting, noRoom
    for index = currentIndex, #plan.actions do
        local action = plan.actions[index]
        if BATCH_GROUP[action.verb] ~= group or (action.state ~= "Pending" and action.state ~= "Current") then break end
        if direction[action.itemID] and direction[action.itemID] ~= action.verb then break end
        direction[action.itemID] = action.verb
        local eligible, remaining, hard = EligibleStacks(action)
        if not eligible then
            if hard then
                if index == currentIndex then return { fail = action, message = remaining } end
                break
            end
            waiting = waiting or remaining
        else
            local otherSide = OtherSide(action.verb)
            local left = remaining
            while left > 0 do
                local available = {}
                for _, stack in ipairs(eligible) do
                    if not used[stack.container .. ":" .. stack.slot] then available[#available + 1] = stack end
                end
                local kind, stack, amount = Core.ChooseStack(available, left)
                if kind ~= "whole" then
                    if kind == "split" and not split then split = { action = action, stack = stack, amount = amount } end
                    break
                end
                if otherSide then
                    rooms[otherSide] = rooms[otherSide] or RoomTracker(otherSide)
                    if not rooms[otherSide].Take(action.itemID, stack.count) then
                        noRoom = noRoom or { action = action, side = otherSide, count = stack.count }
                        break
                    end
                end
                used[stack.container .. ":" .. stack.slot] = true
                moves[#moves + 1] = { action = action, stack = stack, count = stack.count }
                left = left - stack.count
            end
        end
    end
    return { moves = moves, split = split, waiting = waiting, noRoom = noRoom }
end

local function RunMoves(moves)
    local itemIDs, lines = {}, {}
    for _, move in ipairs(moves) do itemIDs[move.action.itemID] = true; lines[move.action] = true end
    local record = { kind = "batch", moves = moves, before = Snapshot(itemIDs), action = moves[1].action, expected = {} }
    for itemID, counts in pairs(record.before) do record.expected[itemID] = { bags = counts.bags, bank = counts.bank } end
    for _, move in ipairs(moves) do
        local expected = record.expected[move.action.itemID]
        if move.action.verb == "WITHDRAW" then
            expected.bags, expected.bank = expected.bags + move.count, expected.bank - move.count
        elseif move.action.verb == "DEPOSIT" then
            expected.bags, expected.bank = expected.bags - move.count, expected.bank + move.count
        else
            expected.bags = expected.bags - move.count
        end
    end
    local ok, problem = pcall(function()
        for _, move in ipairs(moves) do
            if move.action.verb == "DEPOSIT" and UsesBankTabs() then
                ContainerCall("UseContainerItem", move.stack.container, move.stack.slot, nil, Enum.BankType.Character, false)
            else
                ContainerCall("UseContainerItem", move.stack.container, move.stack.slot)
            end
        end
    end)
    if not ok then FailCurrent(tostring(problem)); return end
    local lineCount = 0
    for _ in pairs(lines) do lineCount = lineCount + 1 end
    record.description = string.format("%s %d stack(s) across %d line(s)",
        moves[1].action.verb == "SELL" and "sold" or "moved", #moves, lineCount)
    SetStatus("Working: " .. record.description .. ". Verifying...", false)
    StartVerification(record)
end

local function DoBatch()
    local result = PlanBatch()
    if result.fail then FailAction(result.fail, result.message); return end
    if #result.moves > 0 then RunMoves(result.moves); return end
    if result.split then StartSplit(result.split.action, result.split.stack, result.split.amount); return end
    if result.noRoom then
        FailAction(result.noRoom.action, "No room in the " .. (result.noRoom.side == "bank" and "bank" or "bags")
            .. " for a stack of " .. result.noRoom.count .. ".")
        return
    end
    SetStatus(result.waiting or "Nothing can run here right now.", true)
end

local function MailLines(batch)
    local lines, pools = {}, {}
    for _, index in ipairs(batch) do
        local action = plan.actions[index]
        local eligible, remaining, hard = EligibleStacks(action)
        if not eligible then
            if index == currentIndex then return nil, remaining, hard end
            break
        end
        if not pools[action.itemID] then pools[action.itemID] = eligible end
        lines[#lines + 1] = { index = index, itemID = action.itemID, remaining = remaining }
    end
    return lines, pools
end

local function DoMailAttach(action)
    if next(SendMailAttachments()) then
        SetStatus("The Send Mail form already has attachments. Remove them first.", true)
        return
    end
    local lines, pools, hard = MailLines(Core.MailBatch(plan.actions, currentIndex))
    if not lines then
        if hard then FailCurrent(pools) else SetStatus(pools, true) end
        return
    end
    local result = Core.PlanAttachments(lines, pools, MaxAttachments())
    if result.short then FailAction(plan.actions[result.short], "Not enough unlocked items to mail."); return end
    if result.split then
        -- Own click: split into an empty bag slot. The next click attaches the exact stack.
        local split = result.split
        local splitAction = plan.actions[split.lineIndex]
        local destBag, destSlot = FindEmptySlot("bags", split.stack.link)
        if not destBag then
            FailAction(splitAction, string.format("No free bag slot to split %d from a stack of %d for mailing. "
                .. "Free one bag slot and re-import.", split.amount, split.stack.count))
            return
        end
        local record = { action = splitAction, itemID = splitAction.itemID, before = Snapshot({ [splitAction.itemID] = true }),
            dest = { container = destBag, slot = destSlot, count = split.amount }, prepOnly = true, moved = 0 }
        record.expectBags = record.before[splitAction.itemID].bags
        record.expectBank = record.before[splitAction.itemID].bank
        local ok, problem = pcall(function()
            if not PickUpExactly(split.stack, split.amount) then error("split did not put the expected item on the cursor", 0) end
            ContainerCall("PickupContainerItem", destBag, destSlot)
        end)
        if not ok then FailAction(splitAction, tostring(problem)); return end
        record.description = string.format("split %d %s into bag %d slot %d for mailing", split.amount,
            ItemLabel(splitAction.itemID), destBag, destSlot)
        SetStatus("Working: " .. record.description .. ". Verifying...", false)
        StartVerification(record)
        return
    end
    local itemIDs, expected = {}, {}
    for _, attachment in ipairs(result.attachments) do itemIDs[attachment.stack.itemID] = true end
    local record = { kind = "attach", action = action, before = Snapshot(itemIDs), recipient = action.recipient,
        perLine = result.perLine, expected = expected }
    local ok, problem = pcall(function()
        for slotIndex, attachment in ipairs(result.attachments) do
            -- Whole stacks only: the client attaches the cursor item's whole source stack.
            if not PickUpExactly(attachment.stack) then error("cursor did not hold the expected item while attaching", 0) end
            ClickSendMailItemButton(slotIndex)
            expected[slotIndex] = { itemID = attachment.stack.itemID, count = attachment.stack.count }
        end
    end)
    if not ok then FailCurrent(tostring(problem)); return end
    record.description = string.format("attached %d stack(s) for %s", #result.attachments, action.recipient)
    SetStatus("Working: " .. record.description .. ". Verifying...", false)
    StartVerification(record)
end

local function DoMailSend(action)
    local attached = SendMailAttachments()
    for index = 1, MaxAttachments() do
        local want, have = pendingMail.expected[index], attached[index]
        if (want and not have) or (have and not want) or (want and (want.itemID ~= have.itemID or want.count ~= have.count)) then
            FailCurrent("Send Mail attachments changed since they were attached; nothing was sent.")
            return
        end
    end
    local record = { kind = "send", action = action, before = pendingMail.before, recipient = pendingMail.recipient,
        perLine = pendingMail.perLine, expected = pendingMail.expected }
    local ok, problem = pcall(function()
        SetSendMailCOD(0)
        SetSendMailMoney(0)
        SendMail(pendingMail.recipient, MAIL_SUBJECT, "")
    end)
    if not ok then FailCurrent(tostring(problem)); return end
    pendingMail = nil
    record.description = "sent mail to " .. record.recipient
    SetStatus("Sending mail to " .. record.recipient .. ". Verifying...", false)
    StartVerification(record)
end

local function DoNext()
    if verification then SetStatus("Wait for the current action to be verified.", true); return end
    if InCombatLockdown() then SetStatus("Not available in combat.", true); RefreshButtons(); return end
    local action = plan and currentIndex and plan.actions[currentIndex]
    if not action then SetStatus("There is no current action.", true); return end
    local problem = ContextProblem(action)
    if problem then SetStatus(problem, true); RefreshButtons(); return end
    if GetCursorInfo and GetCursorInfo() then SetStatus("Your cursor is holding something. Clear it first.", true); return end
    if action.verb == "MAIL" then
        if pendingMail then DoMailSend(action) else DoMailAttach(action) end
    elseif action.verb == "DELETE" then
        DoDeleteStep(action)
    else
        DoBatch()
    end
    Refresh()
end

---------------------------------------------------------------------------
-- Verification (observes only; never acts)
---------------------------------------------------------------------------

local function Verify(check)
    if check.kind == "attach" then
        local attached = SendMailAttachments()
        for index, want in pairs(check.expected) do
            local have = attached[index]
            if not have or have.itemID ~= want.itemID or have.count ~= want.count then
                return false, "attachment slot " .. index .. " does not hold the expected item"
            end
        end
        return true
    end
    if check.kind == "send" then
        if check.mailFailed then return false, "the server reported MAIL_FAILED" end
        if not check.mailSent then return nil end
        local sent = {}
        for _, want in pairs(check.expected) do sent[want.itemID] = (sent[want.itemID] or 0) + want.count end
        for itemID, count in pairs(sent) do
            local now = Count("bags", itemID)
            if now ~= check.before[itemID].bags - count then
                return false, string.format("bags hold %d of item %d; expected %d", now, itemID, check.before[itemID].bags - count)
            end
        end
        return true
    end
    if check.kind == "batch" then
        -- Moves are in plan order, so the first mismatch names the first failing line.
        for _, move in ipairs(check.moves) do
            local itemID, expected = move.action.itemID, check.expected[move.action.itemID]
            local bags, bank = Count("bags", itemID), Count("bank", itemID)
            if bags ~= expected.bags or (expected.bank and bank ~= expected.bank) then
                return false, string.format("item %d: expected bags %d bank %s; observed bags %d bank %s", itemID,
                    expected.bags, tostring(expected.bank), bags, tostring(bank)), move.action
            end
        end
        return true
    end
    local bags, bank = Count("bags", check.itemID), Count("bank", check.itemID)
    if bags ~= check.expectBags or (check.expectBank and bank ~= check.expectBank) then
        return false, string.format("expected bags %d bank %s; observed bags %d bank %s", check.expectBags,
            tostring(check.expectBank), bags, tostring(bank))
    end
    if check.dest then
        local item = ItemAt(check.dest.container, check.dest.slot)
        if not item or item.itemID ~= check.itemID or item.count ~= check.dest.count then
            return false, "split stack did not land in the expected slot"
        end
    end
    return true
end

local function FinishVerification(check)
    verification = nil
    if check.kind == "attach" then
        pendingMail = { recipient = check.recipient, perLine = check.perLine, expected = check.expected, before = check.before }
        check.action.message = GREEN .. "OK: " .. check.description .. ". Click Send Mail.|r"
        SetStatus("OK: " .. check.description .. ". Click Send Mail to send.", false)
        Refresh()
        return
    end
    if check.kind == "send" then
        for index, quantity in pairs(check.perLine) do
            local action = plan.actions[index]
            action.done = action.done + quantity
            action.message = GREEN .. "OK: mailed " .. action.done .. " to " .. check.recipient .. ".|r"
            if Core.Remaining(action) <= 0 then action.state = "Complete" end
        end
        SetStatus("OK: " .. check.description .. ".", false)
    elseif check.kind == "batch" then
        for _, move in ipairs(check.moves) do
            local action = move.action
            action.done = action.done + move.count
            action.message = GREEN .. "OK: " .. (action.verb == "SELL" and "sold " or "moved ") .. action.done .. ".|r"
            if Core.Remaining(action) <= 0 then action.state = "Complete" end
        end
        SetStatus("OK: " .. check.description .. ".", false)
    else
        local action = check.action
        action.done = action.done + check.moved
        action.message = GREEN .. "OK: " .. check.description .. ".|r"
        if not check.prepOnly and Core.Remaining(action) <= 0 then action.state = "Complete" end
        SetStatus("OK: " .. check.description .. ".", false)
    end
    local current = plan.actions[currentIndex]
    if current and current.state == "Current" then Refresh() else Advance() end
end

local function OnUpdate()
    local check = verification
    if not check then return end
    local now = GetTime()
    local verified, reason, blame = nil, nil, nil
    if now - check.lastEvent >= SETTLE_SECONDS then
        verified, reason, blame = Verify(check)
        if verified then FinishVerification(check); return end
        if verified == false and check.kind ~= "send" and now - check.started < TIMEOUT_SECONDS then
            check.lastReason, check.lastBlame = reason, blame
            verified = nil
        end
        if verified == false then
            if check.reportedError then reason = reason .. "; client error: " .. check.reportedError end
            FailAction(blame or check.action, check.description .. " not confirmed: " .. reason)
            return
        end
    end
    if now - check.started >= TIMEOUT_SECONDS then
        FailAction(check.lastBlame or check.action, check.description .. " timed out without confirmation" .. (check.lastReason and (": " .. check.lastReason) or ".") .. (check.reportedError and ("; client error: " .. check.reportedError) or ""))
    end
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

local function SavePosition()
    local point, _, relativePoint, x, y = frame:GetPoint()
    BagPlanDB = BagPlanDB or {}
    BagPlanDB.position = { point = point, relativePoint = relativePoint, x = x, y = y }
end

local function RestorePosition()
    local position = BagPlanDB and BagPlanDB.position
    frame:ClearAllPoints()
    if position and position.point then
        frame:SetPoint(position.point, UIParent, position.relativePoint or position.point, position.x or 0, position.y or 0)
    else
        frame:SetPoint("CENTER")
    end
end

local function Button(text, width)
    local button = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    button:SetSize(width, 24)
    button:SetText(text)
    return button
end

local function BuildFrame()
    frame = CreateFrame("Frame", "BagPlanFrame", UIParent)
    frame:SetSize(640, 560)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePosition() end)
    frame:SetScript("OnHide", function() autoOpenedBy = nil end)
    frame:Hide()

    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(0, 0, 0, 0.92)

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -12)
    title:SetText("BagPlan")

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 0)

    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", 16, -38)
    label:SetText("Paste a " .. Core.HEADER .. " plan. Importing never touches your items.")

    -- Bordered paste area: dark backdrop, 1px border, placeholder; any click inside focuses the box.
    pasteArea = CreateFrame("Frame", nil, frame)
    pasteArea:SetPoint("TOPLEFT", 16, -56)
    pasteArea:SetSize(608, 104)
    pasteArea:EnableMouse(true)
    local pasteBackground = pasteArea:CreateTexture(nil, "BACKGROUND")
    pasteBackground:SetAllPoints()
    pasteBackground:SetColorTexture(0.07, 0.07, 0.09, 1)
    pasteArea.edges = {}
    for _, edge in ipairs({ { "TOPLEFT", "TOPRIGHT", true }, { "BOTTOMLEFT", "BOTTOMRIGHT", true },
        { "TOPLEFT", "BOTTOMLEFT", false }, { "TOPRIGHT", "BOTTOMRIGHT", false } }) do
        local line = pasteArea:CreateTexture(nil, "BORDER")
        line:SetColorTexture(0.55, 0.55, 0.6, 1)
        line:SetPoint(edge[1])
        line:SetPoint(edge[2])
        if edge[3] then line:SetHeight(1) else line:SetWidth(1) end
        pasteArea.edges[#pasteArea.edges + 1] = line
    end
    placeholder = pasteArea:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    placeholder:SetPoint("TOPLEFT", 10, -9)
    placeholder:SetTextColor(0.5, 0.5, 0.5)
    placeholder:SetText(PLACEHOLDER)

    local importScroll = CreateFrame("ScrollFrame", nil, pasteArea, "UIPanelScrollFrameTemplate")
    importScroll:SetPoint("TOPLEFT", 6, -6)
    importScroll:SetPoint("BOTTOMRIGHT", -28, 6)
    importBox = CreateFrame("EditBox", nil, importScroll)
    importBox:SetMultiLine(true)
    importBox:SetAutoFocus(false)
    importBox:SetFontObject(ChatFontNormal)
    importBox:SetWidth(570)
    importBox:SetHeight(92)
    importBox:EnableMouse(true)
    local function FocusBox() importBox:SetFocus() end
    pasteArea:SetScript("OnMouseDown", FocusBox)
    importScroll:EnableMouse(true)
    importScroll:SetScript("OnMouseDown", FocusBox)
    local function UpdatePlaceholder()
        placeholder:SetShown(importBox:GetText() == "" and not importBox:HasFocus())
    end
    importBox:SetScript("OnTextChanged", UpdatePlaceholder)
    importBox:SetScript("OnEditFocusGained", UpdatePlaceholder)
    importBox:SetScript("OnEditFocusLost", UpdatePlaceholder)
    importBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    importScroll:SetScrollChild(importBox)

    importButton = Button("Import", 90)
    importButton:SetPoint("TOPLEFT", 16, -164)
    statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    statusText:SetPoint("LEFT", importButton, "RIGHT", 10, 0)
    statusText:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
    statusText:SetJustifyH("LEFT")

    local previewScroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    previewScroll:SetPoint("TOPLEFT", 16, -196)
    previewScroll:SetPoint("BOTTOMRIGHT", -36, 48)
    previewChild = CreateFrame("Frame", nil, previewScroll)
    previewChild:SetSize(584, 200)
    previewText = previewChild:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    previewText:SetPoint("TOPLEFT", 4, -4)
    previewText:SetWidth(576)
    previewText:SetJustifyH("LEFT")
    previewScroll:SetScrollChild(previewChild)

    doNextButton = Button("Do Next", 110)
    doNextButton:SetPoint("BOTTOMLEFT", 16, 14)
    skipButton = Button("Skip", 80)
    skipButton:SetPoint("LEFT", doNextButton, "RIGHT", 8, 0)
    cancelButton = Button("Cancel", 80)
    cancelButton:SetPoint("LEFT", skipButton, "RIGHT", 8, 0)
end

---------------------------------------------------------------------------
-- Auto-open (shows or hides the window only; never acts)
---------------------------------------------------------------------------

local WINDOW_FOR_VERB = { DEPOSIT = "bankOpen", WITHDRAW = "bankOpen", SELL = "merchantOpen", MAIL = "mailOpen" }
local WINDOW_KEYS = { "bankOpen", "merchantOpen", "mailOpen" }

-- windowKey nil: any unfinished line at all.
local function HasRunnableLines(windowKey)
    if not plan then return false end
    for _, action in ipairs(plan.actions) do
        if (action.state == "Pending" or action.state == "Current")
            and (windowKey == nil or WINDOW_FOR_VERB[action.verb] == windowKey) then
            return true
        end
    end
    return false
end

-- Useful at a window: it has lines to run there, or there is nothing left to run,
-- so the paste box is ready for the next plan.
local function UsefulAt(windowKey)
    return HasRunnableLines(windowKey) or not HasRunnableLines(nil)
end

-- Showing or hiding the window is the only thing an open/close event may do besides tracking state.
local function AutoShow(windowKey)
    if BagPlanDB.autoOpen == false or frame:IsShown() or not UsefulAt(windowKey) then return end
    frame:Show()
    autoOpenedBy = windowKey
end

-- After an import: show the window if a window the new plan needs is already open.
local function AutoShowForOpenWindows()
    for _, windowKey in ipairs(WINDOW_KEYS) do
        if state[windowKey] then AutoShow(windowKey) end
    end
end

local function Import()
    if verification then SetStatus("Wait for the current action to be verified.", true); return end
    if pendingMail then SetStatus("Mail is attached. Send it or close the mailbox before importing.", true); return end
    local parsed, errors = Core.ParsePlan(importBox:GetText())
    if not parsed then
        plan, currentIndex = nil, nil
        SetStatus(#errors .. " problem(s); nothing imported. " .. errors[1], true)
        previewText:SetText(RED .. "Plan rejected:|r\n" .. table.concat(errors, "\n"))
        RefreshButtons()
        return
    end
    plan, currentIndex = parsed, 1
    plan.actions[1].state = "Current"
    -- Imported: clear the box for the next paste. A rejected plan keeps its text for fixing.
    importBox:SetText("")
    importBox:ClearFocus()
    SetStatus(string.format("Imported %d action(s)%s. Review, then click Do Next.", #plan.actions,
        plan.legacy and " (legacy header)" or ""), false)
    AutoShowForOpenWindows()
    Refresh()
end

local function Skip()
    if verification or pendingMail then SetStatus("Cannot skip while an action is in progress.", true); return end
    local action = plan and currentIndex and plan.actions[currentIndex]
    if not action then return end
    action.state = "Skipped"
    action.message = GRAY .. "Skipped; nothing was done.|r"
    SetStatus("Skipped line " .. action.lineNumber .. ".", false)
    Advance()
end

local function Cancel()
    if verification then SetStatus("Cannot cancel while an action is being verified.", true); return end
    local hadMail = pendingMail
    plan, currentIndex, pendingMail = nil, nil, nil
    SetStatus(hadMail and "Plan cancelled. Attached items are still on the Send Mail form; remove them or close the mailbox."
        or "Plan cancelled. Nothing was done.", false)
    Refresh()
end

BuildFrame()
importButton:SetScript("OnClick", Import)
doNextButton:SetScript("OnClick", DoNext)
skipButton:SetScript("OnClick", Skip)
cancelButton:SetScript("OnClick", Cancel)
SetStatus("Paste a plan and click Import.", false)

---------------------------------------------------------------------------
-- Events (state tracking and verification only)
---------------------------------------------------------------------------

local OPEN_EVENTS = {
    BANKFRAME_OPENED = { "bankOpen", true }, BANKFRAME_CLOSED = { "bankOpen", false },
    MERCHANT_SHOW = { "merchantOpen", true }, MERCHANT_CLOSED = { "merchantOpen", false },
    MAIL_SHOW = { "mailOpen", true }, MAIL_CLOSED = { "mailOpen", false },
}

local function ShowManually()
    autoOpenedBy = nil
    frame:Show()
    Refresh()
end

local function ToggleWindow()
    if frame:IsShown() then frame:Hide() else ShowManually() end
end

local function AutoHide(windowKey)
    if autoOpenedBy == windowKey then frame:Hide() end
end

local function ProgressText()
    if not plan then return "No plan imported." end
    local complete, failed = 0, 0
    for _, action in ipairs(plan.actions) do
        if action.state == "Complete" or action.state == "Skipped" then complete = complete + 1 end
        if action.state == "Failed" then failed = failed + 1 end
    end
    local text = string.format("%d of %d line(s) done", complete, #plan.actions)
    if failed > 0 then return text .. ", stopped on a failure" end
    local action = currentIndex and plan.actions[currentIndex]
    if action then text = text .. string.format("; next: line %d %s", action.lineNumber, action.verb) end
    return text
end

local function SetupMinimap()
    local stub = LibStub
    local broker = stub and stub("LibDataBroker-1.1", true)
    local icon = stub and stub("LibDBIcon-1.0", true)
    BagPlanDB.minimap = type(BagPlanDB.minimap) == "table" and BagPlanDB.minimap or {}
    if not broker or not icon then return end
    local launcher = broker:NewDataObject("BagPlan", {
        type = "launcher",
        text = "BagPlan",
        icon = "Interface\\Icons\\INV_Misc_Bag_08",
        OnClick = function(_, button) if button == "LeftButton" then ToggleWindow() end end,
        OnTooltipShow = function(tooltip)
            tooltip:AddLine("BagPlan")
            tooltip:AddLine(ProgressText(), 1, 1, 1)
            tooltip:AddLine("Left-click to open or close.", 0.7, 0.7, 0.7)
        end,
    })
    icon:Register("BagPlan", launcher, BagPlanDB.minimap)
    minimapIcon = icon
end

local function ToggleMinimap()
    BagPlanDB.minimap.hide = not BagPlanDB.minimap.hide
    if minimapIcon then
        if BagPlanDB.minimap.hide then minimapIcon:Hide("BagPlan") else minimapIcon:Show("BagPlan") end
    end
    Chat("Minimap button " .. (BagPlanDB.minimap.hide and "hidden" or "shown") .. ".")
end

local eventFrame = CreateFrame("Frame")
for _, event in ipairs({ "ADDON_LOADED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MERCHANT_SHOW", "MERCHANT_CLOSED",
    "MAIL_SHOW", "MAIL_CLOSED", "MAIL_SEND_SUCCESS", "MAIL_FAILED", "MAIL_SEND_INFO_UPDATE", "BAG_UPDATE",
    "BAG_UPDATE_DELAYED", "ITEM_LOCK_CHANGED", "PLAYERBANKSLOTS_CHANGED", "GET_ITEM_INFO_RECEIVED",
    "UI_ERROR_MESSAGE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
    pcall(eventFrame.RegisterEvent, eventFrame, event)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... == addonName then
            BagPlanDB = type(BagPlanDB) == "table" and BagPlanDB or {}
            if BagPlanDB.autoOpen == nil then BagPlanDB.autoOpen = true end
            RestorePosition()
            SetupMinimap()
        end
        return
    end
    -- Forever (Mainline family) no longer fires MAIL_CLOSED; the mailbox closes through the
    -- interaction manager. MAIL_CLOSED stays in OPEN_EVENTS for clients that still fire it, and
    -- the wasOpen guard below makes a duplicate close harmless.
    if event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        local mailType = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo or 17
        if ... ~= mailType then return end
        event = "MAIL_CLOSED"
    end
    local open = OPEN_EVENTS[event]
    if open then
        local windowKey = open[1]
        local wasOpen = state[windowKey]
        state[windowKey] = open[2]
        if open[2] then AutoShow(windowKey) end
        if not open[2] and wasOpen then
            if verification and verification.kind ~= "send" and WINDOW_FOR_VERB[verification.action.verb] == windowKey then
                FailAction(verification.action, "Window closed before the action could be verified.")
                return
            end
            if windowKey == "mailOpen" and pendingMail then
                pendingMail = nil
                SetStatus("Mailbox closed; attached items went back to your bags. Click Do Next to attach again.", false)
            end
            AutoHide(windowKey)
        end
        Refresh()
        return
    end
    if verification then
        verification.lastEvent = GetTime()
        if event == "MAIL_SEND_SUCCESS" then verification.mailSent = true end
        if event == "MAIL_FAILED" then verification.mailFailed = true end
        if event == "UI_ERROR_MESSAGE" then
            local count = select("#", ...)
            verification.reportedError = tostring(count > 0 and select(count, ...) or "unknown")
        end
        return
    end
    Refresh()
end)
eventFrame:SetScript("OnUpdate", OnUpdate)

SLASH_BAGPLAN1 = "/bagplan"
SlashCmdList.BAGPLAN = function(message)
    local command, argument = tostring(message or ""):lower():match("^%s*(%S*)%s*(%S*)")
    if command == "" then
        ShowManually()
    elseif command == "auto" then
        if argument == "on" or argument == "off" then BagPlanDB.autoOpen = argument == "on" end
        Chat("Auto-open at the bank, merchant and mailbox is " .. (BagPlanDB.autoOpen and "on" or "off") .. ".")
    elseif command == "minimap" then
        ToggleMinimap()
    else
        Chat("Usage: /bagplan | /bagplan auto on|off | /bagplan minimap")
    end
end
table.insert(UISpecialFrames, "BagPlanFrame")

ns.GetPlan = function() return plan, currentIndex end
ns.State = state
ns.AutoOpenedBy = function() return autoOpenedBy end
ns.Widgets = { frame = frame, importBox = importBox, preview = previewText, status = statusText,
    pasteArea = pasteArea, placeholder = placeholder }

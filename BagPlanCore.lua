-- BagPlan core: plan parsing and pure planning helpers. No game API calls.
local _, ns = ...
ns = ns or {}
local Core = {}
ns.Core = Core

Core.HEADER = "BAGPLAN_V1"
Core.LEGACY_HEADER = "GEARX_BANK_PLAN_V1"
Core.MAX_ATTACHMENTS = 12
Core.MAX_ID = 2147483647

Core.VERBS = { DEPOSIT = true, WITHDRAW = true, SELL = true, DELETE = true, MAIL = true }
Core.LEGACY_VERBS = { DEPOSIT = true, WITHDRAW = true }
local ALLOWS_ALL = { SELL = true, DELETE = true, MAIL = true }

local function Trim(text)
    return (text:match("^%s*(.-)%s*$"))
end

local function SplitFields(body)
    local fields = {}
    if body:find("|", 1, true) then
        -- WoW edit boxes store a pasted literal pipe as ||.
        body = body:gsub("||", "|")
        for field in (body .. "|"):gmatch("([^|]*)|") do fields[#fields + 1] = Trim(field) end
    else
        for field in body:gmatch("%S+") do fields[#fields + 1] = field end
    end
    return fields
end

local function PositiveInteger(text)
    if type(text) ~= "string" or not text:match("^%d+$") then return nil end
    local value = tonumber(text)
    if not value or value <= 0 or value > Core.MAX_ID then return nil end
    return value
end

function Core.ValidRecipient(name)
    if type(name) ~= "string" or #name < 2 or #name > 48 then return false end
    if name:find("[|%c]") or name:find("^%s") or name:find("%s$") or name:find("%s%s") or name:match("^%d") then return false end
    return true
end

local function ParseLine(lineNumber, body, legacy)
    local fields = SplitFields(body)
    local verb = fields[1] or ""
    local function Bad(message) return nil, string.format("Line %d: %s", lineNumber, message) end
    if not Core.VERBS[verb] then return Bad("unknown action '" .. verb .. "'.") end
    if legacy and not Core.LEGACY_VERBS[verb] then
        return Bad(verb .. " is not allowed under the legacy " .. Core.LEGACY_HEADER .. " header (DEPOSIT and WITHDRAW only).")
    end
    local itemID = PositiveInteger(fields[2])
    if not itemID then return Bad("item ID must be a positive integer.") end
    local quantity, all = PositiveInteger(fields[3]), false
    if not quantity then
        if fields[3] == "ALL" and ALLOWS_ALL[verb] then
            all = true
        elseif fields[3] == "ALL" then
            return Bad(verb .. " needs a number, not ALL.")
        else
            return Bad("quantity must be a positive integer" .. (ALLOWS_ALL[verb] and " or ALL." or "."))
        end
    end
    local action = { verb = verb, itemID = itemID, quantity = quantity, all = all,
        lineNumber = lineNumber, state = "Pending", done = 0 }
    local extra = #fields - 3
    if verb == "DELETE" then
        if extra == 1 and fields[4] == "CONFIRM" then
            action.confirm = true
        elseif extra ~= 0 then
            return Bad("DELETE takes <itemID> <qty|ALL> [CONFIRM].")
        end
    elseif verb == "MAIL" then
        if extra < 1 then return Bad("MAIL takes <itemID> <qty|ALL> <Recipient Name>.") end
        local recipient = table.concat(fields, " ", 4)
        if not Core.ValidRecipient(recipient) then return Bad("invalid recipient name '" .. tostring(recipient) .. "'.") end
        action.recipient = recipient
    elseif extra ~= 0 then
        return Bad(verb .. " takes <itemID> <qty" .. (ALLOWS_ALL[verb] and "|ALL" or "") .. ">.")
    end
    return action
end

-- Returns plan, nil on success, or nil, { "Line N: ..." } on failure.
function Core.ParsePlan(text)
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    local header = Trim((lines[1] or ""):gsub("^\239\187\191", ""))
    local legacy
    if header == Core.HEADER then
        legacy = false
    elseif header == Core.LEGACY_HEADER then
        legacy = true
    else
        return nil, { "Line 1: header must be " .. Core.HEADER .. " (or legacy " .. Core.LEGACY_HEADER .. ")." }
    end
    local actions, errors = {}, {}
    for lineNumber = 2, #lines do
        local raw = Trim(lines[lineNumber])
        local body, note = raw, nil
        local before, after = raw:match("^(.-)%s*%-%-%s*(.-)$")
        if before then body, note = before, (after ~= "" and after or nil) end
        if body ~= "" and not body:match("^#") then
            local action, problem = ParseLine(lineNumber, body, legacy)
            if action then
                action.note = note
                actions[#actions + 1] = action
            else
                errors[#errors + 1] = problem
            end
        end
    end
    if #errors > 0 then return nil, errors end
    if #actions == 0 then return nil, { "The plan contains no actions." } end
    return { legacy = legacy, actions = actions }
end

-- Consecutive unfinished MAIL actions to the same recipient, starting at index.
function Core.MailBatch(actions, index)
    local first = actions[index]
    if not first or first.verb ~= "MAIL" then return {} end
    local batch, key = {}, first.recipient:lower()
    for i = index, #actions do
        local action = actions[i]
        if action.verb ~= "MAIL" or action.recipient:lower() ~= key then break end
        if action.state ~= "Pending" and action.state ~= "Current" then break end
        batch[#batch + 1] = i
    end
    return batch
end

-- stacks: { { count = n, ... } } (all eligible). Returns the stack to act on whole,
-- or the stack to split and the split amount.
function Core.ChooseStack(stacks, needed)
    local exact, under, over
    for _, stack in ipairs(stacks) do
        if stack.count == needed then
            exact = exact or stack
        elseif stack.count < needed then
            if not under or stack.count > under.count then under = stack end
        elseif not over or stack.count < over.count then
            over = stack
        end
    end
    if exact then return "whole", exact end
    if under then return "whole", under end
    if over then return "split", over, needed end
    return nil
end

-- lines: { { index = i, itemID = id, remaining = n } } in plan order.
-- pools: itemID -> list of eligible stacks (consumed by this call's copy).
-- Returns { attachments = { { stack, lineIndex } }, perLine = { [index] = qty } } (whole
-- stacks only), { split = { stack = s, amount = n, lineIndex = i } }, or { short = index }.
function Core.PlanAttachments(lines, pools, maxAttachments)
    local used, attachments, perLine = {}, {}, {}
    for _, line in ipairs(lines) do
        local remaining = line.remaining
        while remaining > 0 do
            if #attachments >= maxAttachments then
                return { attachments = attachments, perLine = perLine }
            end
            local available = {}
            for _, stack in ipairs(pools[line.itemID] or {}) do
                if not used[stack] then available[#available + 1] = stack end
            end
            local kind, stack, amount = Core.ChooseStack(available, remaining)
            if not kind then return { short = line.index } end
            -- The client attaches a cursor split as its whole source stack, so a
            -- partial amount is split into a bag slot first, on its own click.
            if kind == "split" then return { split = { stack = stack, amount = amount, lineIndex = line.index } } end
            used[stack] = true
            attachments[#attachments + 1] = { stack = stack, lineIndex = line.index }
            perLine[line.index] = (perLine[line.index] or 0) + stack.count
            remaining = remaining - stack.count
        end
    end
    return { attachments = attachments, perLine = perLine }
end

function Core.Remaining(action)
    if not action.target then return action.quantity and (action.quantity - action.done) or nil end
    return action.target - action.done
end

return Core

-- The price steps on the Auctioning editor's price line (Retail and WoW Forever): prices found
-- listed in the row's own reading. A press posts at exactly that price, matched and never undercut,
-- and never in or under the bait the reading passed. The Post press still makes its own final
-- check.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local PostSteps = {}
UI.PostSteps = PostSteps

PostSteps.MOST = 4

-- `PAD` is a chip's inner room beside its words, `GAP` the room between chips.
PostSteps.PAD = 6
PostSteps.GAP = 4

local function call(object, method, ...)
    if type(object) ~= "table" or type(object[method]) ~= "function" then return nil end
    local ok, a, b = pcall(object[method], object, ...)
    if ok then return a, b end
    return nil
end

local function space(token, fallback)
    local surface = UI.Surface
    if type(surface) == "table" and type(surface.themeSpace) == "function" then
        local ok, value = pcall(surface.themeSpace, token, fallback)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function textWidth(region)
    if type(UI.TextWidth) ~= "function" or type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    return ok and tonumber(width) or 0
end

local function retailOrForever()
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

local TEXT = {}

function TEXT.lead() return label("AUC_STEPS_LEAD", "Match") end

-- "listed" is spelled out because a bare "×20" reads as the stack the press posts.
function TEXT.units(count) return BBB.FormatLabel("AUC_STEP_UNITS", "%d listed", count) end

-- In place of the count where only the player's own units stand at the step, which is not the
-- market's price.
function TEXT.own() return label("SHOP_STEP_YOURS", "Yours") end

function TEXT.pick(copper, units)
    return BBB.FormatLabel("AUC_STEP_PICK", "Post at %s each, matching %d listed.",
        BBB:FormatMoneyIcons(copper) or "", units)
end

function TEXT.yours(count)
    return BBB.FormatLabel("SHOP_STEP_YOURS_TIP", "%d of them are yours.", count)
end

function TEXT.read(seconds)
    local age = type(BBB.AgeAgoText) == "function" and BBB.AgeAgoText(seconds) or nil
    if type(age) ~= "string" then return nil end
    return BBB.FormatLabel("UI_DASH_AUC_READ", "read %s", age)
end

-- The game's own tip that a match sells first, or nil where the client has none.
function TEXT.noUndercut()
    local text = BBB.PlainValue(rawget(_G, "AUCTION_HOUSE_UNDERCUT_TUTORIAL"))
    if type(text) ~= "string" or text == "" or text:find("%", 1, true) then return nil end
    return text
end

--- --- The steps the row may be posted at, cheapest first, with the price as `post` and none under
--- `floor`. nil where there are none.
function PostSteps.steps(row, floor)
    if type(row) ~= "table" or type(row.ladder) ~= "table" or not retailOrForever()
        or type(BBB.PriceStepsOfLevels) ~= "function" then
        return nil
    end
    floor = tonumber(floor)
    local all = BBB.PriceStepsOfLevels(row.ladder, row.ladderBait)
    local out = {}
    for _, step in ipairs(all or {}) do
        local price = BBB.PriceStepPostPrice(step, row.ladderBait)
        if price ~= nil and (floor == nil or price >= floor) then
            step.post = price
            out[#out + 1] = step
            if #out >= PostSteps.MOST then break end
        end
    end
    return #out > 0 and out or nil
end

-- Built at the first paint: a lead word and the chips.
function PostSteps.ensure(editor)
    if type(editor) ~= "table" then return nil end
    if editor._postSteps ~= nil then return editor._postSteps end
    local strip = { chips = {} }
    strip.lead = UI.Label(editor, { font = "small", color = "text.mid" })
    call(strip.lead, "Hide")
    for index = 1, PostSteps.MOST do
        local chip = UI.Button(editor, { kind = "ghost", height = editor._press or 22,
            onClick = function(self) PostSteps.pick(editor, self) end })
        if chip ~= nil then
            chip.money = UI.MoneyText(chip, { mode = "table", justify = "LEFT" })
            chip.units = UI.Label(chip, { font = "small", color = "text.mid", cell = true })
            chip._hintFn = function() return PostSteps.hint(editor, chip) end
            call(chip, "Hide")
            strip.chips[index] = chip
        end
    end
    editor._postSteps = strip
    -- A hidden editor must carry no figure.
    call(editor, "HookScript", "OnHide", function() PostSteps.clear(editor) end)
    return strip
end

function PostSteps.clear(editor)
    local strip = type(editor) == "table" and editor._postSteps or nil
    if strip == nil then return end
    call(strip.lead, "Clear")
    call(strip.lead, "Hide")
    for _, chip in ipairs(strip.chips) do
        chip._step, chip._uid = nil, nil
        call(chip.money, "SetCopper", nil)
        call(chip.money, "Clear")
        call(chip.units, "Clear")
        call(chip, "Hide")
    end
    strip.shown = 0
end

-- Answers the chip's width. `form` is "counts" (the count, or Yours), "yours" (Yours where only the
-- player lists, else the price alone) or "bare" (the price alone). A count left off stays on the
-- hover.
local function fillChip(chip, step, uid, form)
    chip._step, chip._uid = step, uid
    call(chip.money, "SetCopper", step.post)
    local pad, gap = PostSteps.PAD, space("xs", 2) + 2
    local money = math.ceil(textWidth(chip.money))
    call(chip.money, "ClearAllPoints")
    call(chip.money, "SetPoint", "LEFT", chip, "LEFT", pad, 0)
    call(chip.money, "SetWidth", math.max(1, money))
    local units, own = tonumber(step.units) or 0, tonumber(step.own) or 0
    local mine = own > 0 and own >= units
    if form == "bare" or (form == "yours" and not mine) then
        call(chip.units, "Clear")
        return pad + money + pad
    end
    call(chip.units, "SetResolver", mine and TEXT.own
        or function() return TEXT.units(units) end)
    call(chip.units, "SetInk", own > 0 and "accent" or "text.mid")
    local count = math.ceil(textWidth(chip.units))
    call(chip.units, "ClearAllPoints")
    call(chip.units, "SetPoint", "LEFT", chip.money, "RIGHT", gap, 0)
    call(chip.units, "SetWidth", math.max(1, count))
    return pad + money + gap + count + pad
end

--- --- `take(editor, terms)` is the editor's own way to take a price and `priceLine` the price
--- line's widest width. Draws only where the price has a line of its own, and only chips that fit
--- whole. Answers how many it drew.
function PostSteps.paint(editor, row, lines, width, take, priceLine, floor)
    local strip = PostSteps.ensure(editor)
    if strip == nil then return 0 end
    strip.take = type(take) == "function" and take or nil
    local steps = (tonumber(lines) or 1) >= 2 and PostSteps.steps(row, floor) or nil
    width, priceLine = tonumber(width), tonumber(priceLine)
    if steps == nil or strip.take == nil or width == nil or priceLine == nil then
        PostSteps.clear(editor)
        return 0
    end
    local wide, gap = space("lg", 12), PostSteps.GAP
    local right = width
    if call(editor.sold, "IsShown") then
        right = right - wide - textWidth(editor.soldLabel) - space("sm", 4) - textWidth(editor.sold)
    end
    local x = priceLine + wide
    call(strip.lead, "SetResolver", TEXT.lead)
    local lead = math.ceil(textWidth(strip.lead))
    local line = editor._line or 28
    local function lay(form)
        local placed, at = {}, x + lead + gap
        for index, step in ipairs(steps) do
            local chip = strip.chips[index]
            if chip == nil then break end
            local chipWidth = fillChip(chip, step, row.taskUid, form)
            chip._at = tonumber(row.ladderAt)
            if at + chipWidth > right then
                chip._step, chip._uid = nil, nil
                break
            end
            placed[#placed + 1] = { chip = chip, x = at, width = chipWidth }
            at = at + chipWidth + gap
        end
        return placed
    end
    -- Words never cost a step: where the counts would push one off they give way, and then Yours.
    local placed = lay("counts")
    if #placed < #steps then
        local bare = #lay("bare")
        if bare <= #placed then
            placed = lay("counts")
        else
            placed = lay("yours")
            if #placed < bare then placed = lay("bare") end
        end
    end
    if #placed == 0 then
        PostSteps.clear(editor)
        return 0
    end
    call(strip.lead, "ClearAllPoints")
    call(strip.lead, "SetPoint", "LEFT", editor, "TOPLEFT", x, -0.5 * line)
    call(strip.lead, "SetWidth", math.max(1, lead))
    call(strip.lead, "Show")
    -- Share spare room only after choosing the steps, so wider coins never cost a price or a count.
    local last, shift = placed[#placed], 0
    local spare = BBB.IS_RETAIL and right - last.x - last.width or 0
    for index, spot in ipairs(placed) do
        local extra = 0
        if spare > 0 then
            local text = BBB.PlainValue(call(spot.chip.money, "GetText"))
            local coins = 0
            if type(text) == "string" then
                for size in text:gmatch("|TInterface\\MoneyFrame\\UI%-%a+Icon:%d+:(%d+)") do
                    coins = coins + tonumber(size)
                end
            end
            extra = math.min(math.floor(spare / (#placed - index + 1)),
                math.ceil(coins * (UI.LIST_FIGURES_COIN_ROOM - 1)))
            if extra > 0 then
                call(spot.chip.money, "SetWidth", math.ceil(textWidth(spot.chip.money)) + extra)
            end
        end
        call(spot.chip, "ClearAllPoints")
        call(spot.chip, "SetPoint", "LEFT", editor, "TOPLEFT", spot.x + shift, -0.5 * line)
        call(spot.chip, "SetWidth", spot.width + extra)
        call(spot.chip, "Show")
        shift, spare = shift + extra, spare - extra
    end
    -- A chip that was filled but did not fit is cleared.
    for index = #placed + 1, #strip.chips do
        local chip = strip.chips[index]
        chip._step, chip._uid = nil, nil
        call(chip.money, "SetCopper", nil)
        call(chip.money, "Clear")
        call(chip.units, "Clear")
        call(chip, "Hide")
    end
    strip.shown = #placed
    return #placed
end

-- The age at the hover, not the paint: a chip can stand unpainted for minutes.
local function ageNow(at)
    if at == nil or type(BBB.AHPostReadingAge) ~= "function" then return nil end
    local ok, age = pcall(BBB.AHPostReadingAge, BBB, at)
    return ok and tonumber(age) or nil
end

function PostSteps.hint(editor, chip)
    local step = chip._step
    if type(step) ~= "table" then return nil end
    local lines = { TEXT.pick(step.post, tonumber(step.units) or 0) }
    local age = ageNow(chip._at)
    local read = age and TEXT.read(age) or nil
    if read ~= nil then lines[#lines + 1] = read end
    if (tonumber(step.own) or 0) > 0 then lines[#lines + 1] = TEXT.yours(step.own) end
    lines[#lines + 1] = TEXT.noUndercut()
    return table.concat(lines, "\n")
end

--- --- Reads the row again and takes the price only where the step still stands in its reading and
--- over the row's present floor. Answers whether it was taken.
function PostSteps.pick(editor, chip)
    local strip = type(editor) == "table" and editor._postSteps or nil
    local step = type(chip) == "table" and chip._step or nil
    if strip == nil or strip.take == nil or type(step) ~= "table" or chip._uid == nil
        or chip._uid ~= editor._uid or type(BBB.AHPostRow) ~= "function" then
        return false
    end
    local row = BBB:AHPostRow(chip._uid)
    for _, now in ipairs(PostSteps.steps(row, type(row) == "table" and row.matchFloor) or {}) do
        if now.post == step.post then
            return strip.take(editor, { unitCopper = now.post }) == true
        end
    end
    return false
end

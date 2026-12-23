-- UI/PostSteps.lua — the price steps a bag row's post price is picked from, on the Auctioning
-- editor's price line (Retail and WoW Forever; docs/addon-design.md decision 110). A step is a
-- price the row's own reading found listed (AHPost.lua's kept ladder, on the row's model), with
-- how many are listed there; a press on one posts the row at exactly that price
-- (BBB.PriceStepPostPrice: matched, never undercut, never in or under the bait the reading
-- passed) through the editor's own take of a price, as "Use this price" does, and the Post
-- press then arms over it after its own final check. The strip draws only where the price line
-- has room beside its controls at their widest, so it moves nothing and covers nothing; it
-- reads no held price and sends nothing.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local PostSteps = {}
UI.PostSteps = PostSteps

-- The most steps the line offers: the reading's own, bounded as the Shopping band is.
PostSteps.MOST = 4

-- A chip's inner room beside its words, and the gap between chips.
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

-- Named as listed units: a bare "×20" read as the stack the press posts, which the bar
-- spells the same way.
function TEXT.units(count) return BBB.FormatLabel("AUC_STEP_UNITS", "%d listed", count) end

-- In place of the count where only the player's own units stand at the step: "Match" read as
-- the market's price.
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

-- The game's own word that a match sells first (its Sell tab's tip), or nil where the client
-- has none.
function TEXT.noUndercut()
    local text = BBB.PlainValue(rawget(_G, "AUCTION_HOUSE_UNDERCUT_TUTORIAL"))
    if type(text) ~= "string" or text == "" or text:find("%", 1, true) then return nil end
    return text
end

--- The steps a row may be posted at, cheapest first, at most PostSteps.MOST: each a step of
--- the row's reading that BBB.PriceStepPostPrice allows, with its price as `post`, and none
--- under `floor` where given. Nil where the row has no reading of the market or the client has
--- no rule.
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

-- The strip on `editor`, built at its first paint: a lead word and the chips, each a press with
-- the step's price in coins and its count beside them.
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
    -- A hidden editor carries no figure: the strip empties with it.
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
    strip.shown, strip.floor = 0, nil
end

-- One chip filled for `step` in `form`: "counts" with its count or Yours, "yours" with Yours
-- on a step only the player lists at and the price alone on any other, "bare" with the price
-- alone (a count left off stays on the hover); answers its width.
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

--- The strip painted over `row` (UI/Auctioning.lua's editor paint): `lines` the editor's lines,
--- `width` its width, `take(editor, terms)` the editor's own take of a price, `priceLine` the
--- price line's widest width, `floor` a price no step under is offered at. Draws only on a
--- line of the price's own (two or more lines), between its controls and the estimate at its
--- right end, as many chips as fit whole. Answers how many it drew.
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
    -- A strip never holds fewer steps for its words: where "N listed" would push off a step
    -- the price alone keeps, every count gives way, and Yours too where it would cost a step.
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
    for _, spot in ipairs(placed) do
        call(spot.chip, "ClearAllPoints")
        call(spot.chip, "SetPoint", "LEFT", editor, "TOPLEFT", spot.x, -0.5 * line)
        call(spot.chip, "SetWidth", spot.width)
        call(spot.chip, "Show")
    end
    -- What was filled and did not fit carries nothing.
    for index = #placed + 1, #strip.chips do
        local chip = strip.chips[index]
        chip._step, chip._uid = nil, nil
        call(chip.money, "SetCopper", nil)
        call(chip.money, "Clear")
        call(chip.units, "Clear")
        call(chip, "Hide")
    end
    strip.shown, strip.floor = #placed, tonumber(floor)
    return #placed
end

-- The reading's age as of the hover, not the paint: a chip can stand unpainted for minutes.
local function ageNow(at)
    if at == nil or type(BBB.AHPostReadingAge) ~= "function" then return nil end
    local ok, age = pcall(BBB.AHPostReadingAge, BBB, at)
    return ok and tonumber(age) or nil
end

-- A chip's hover: what a press posts, how old the reading is, and whose units stand there.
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

--- A chip pressed: the row the editor speaks for is read again, and its price taken only where
--- the step still stands in its reading and over the floor the row now has (AHPost.lua
--- steps.matchFloor), and the rule still allows it. Answers whether it was.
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

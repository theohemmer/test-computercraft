
-- Blaze Cake Ingredient Monitor
-- Computer: computer_2
-- Monitor: monitor_2
-- Production relay: redstone_relay_1
-- Consumption relay: redstone_relay_2

local MONITOR_NAME = "monitor_2"
local PRODUCTION_RELAY = "redstone_relay_2"
local CONSUMPTION_RELAY = "redstone_relay_1"

local HISTORY_FILE = "blaze_history.dat"
local CONFIG_FILE = "blaze_config.dat"

local HISTORY_SECONDS = 7200
local GRAPH_SECONDS = 600
local RATE_SECONDS = 160
local SAVE_INTERVAL = 10
local REFRESH_INTERVAL = 1

local ingredients = {
    { key = "egg",    name = "Egg Powder",  side = "front" },
    { key = "sugar",  name = "Sugar",       side = "bottom" },
    { key = "cinder", name = "Cinder Flour", side = "back" }
}

local flows = {
    { key = "P", name = "PRODUCTION", relay = PRODUCTION_RELAY },
    { key = "C", name = "CONSUMPTION", relay = CONSUMPTION_RELAY }
}

local function requirePeripheral(name, expectedType)
    if not peripheral.isPresent(name) then
        error("Missing peripheral: " .. name)
    end

    local actualType = peripheral.getType(name)
    if actualType ~= expectedType then
        error(name .. " has type " .. tostring(actualType)
            .. ", expected " .. expectedType)
    end

    return peripheral.wrap(name)
end

local monitor = requirePeripheral(MONITOR_NAME, "monitor")
local productionRelay =
    requirePeripheral(PRODUCTION_RELAY, "redstone_relay")
local consumptionRelay =
    requirePeripheral(CONSUMPTION_RELAY, "redstone_relay")

local relays = {
    P = productionRelay,
    C = consumptionRelay
}

monitor.setTextScale(0.5)

-- Threshold configuration is kept separate from history.
local thresholds = {
    egg = 18,
    sugar = 18,
    cinder = 18
}

local function loadConfig()
    if not fs.exists(CONFIG_FILE) then return end

    local file = fs.open(CONFIG_FILE, "r")
    if not file then return end

    local ok, saved = pcall(textutils.unserialize, file.readAll())
    file.close()

    if ok and type(saved) == "table" then
        for key, value in pairs(saved) do
            if thresholds[key] and type(value) == "number"
                and value >= 0 then
                thresholds[key] = value
            end
        end
    end
end

local function saveConfig()
    local file = fs.open(CONFIG_FILE, "w")
    if file then
        file.write(textutils.serialize(thresholds))
        file.close()
    end
end

-- Each history entry is {t=timestamp, ingredient="egg", flow="P"}.
local history = {}

local function loadHistory()
    if not fs.exists(HISTORY_FILE) then return end

    local file = fs.open(HISTORY_FILE, "r")
    if not file then return end

    local ok, saved = pcall(textutils.unserialize, file.readAll())
    file.close()

    if ok and type(saved) == "table" then
        history = saved
    end
end

local function nowSeconds()
    return math.floor(os.epoch("utc") / 1000)
end

local function trimHistory(now)
    local kept = {}

    for _, event in ipairs(history) do
        if type(event) == "table"
            and type(event.t) == "number"
            and now - event.t <= HISTORY_SECONDS
            and now >= event.t
            and (event.flow == "P" or event.flow == "C")
            and (event.ingredient == "egg"
                or event.ingredient == "sugar"
                or event.ingredient == "cinder") then
            kept[#kept + 1] = event
        end
    end

    history = kept
end

local function saveHistory()
    local file = fs.open(HISTORY_FILE, "w")
    if file then
        file.write(textutils.serialize(history))
        file.close()
    end
end

local function saveAll()
    saveHistory()
    saveConfig()
end

loadConfig()
loadHistory()

local function countEvents(ingredient, flow, since, now)
    local count = 0

    for _, event in ipairs(history) do
        if event.ingredient == ingredient
            and event.flow == flow
            and event.t >= since
            and event.t <= now then
            count = count + 1
        end
    end

    return count
end

local function readInput(flow, ingredient)
    local relay = relays[flow]
    return relay.getInput(ingredient.side) == true
end

-- Establish the initial states without counting them.
local previous = { P = {}, C = {} }

for _, flow in ipairs(flows) do
    for _, ingredient in ipairs(ingredients) do
        previous[flow.key][ingredient.key] =
            readInput(flow.key, ingredient)
    end
end

local function recordRisingEdges()
    local now = nowSeconds()

    for _, flow in ipairs(flows) do
        for _, ingredient in ipairs(ingredients) do
            local current = readInput(flow.key, ingredient)
            local old = previous[flow.key][ingredient.key]

            if current and not old then
                history[#history + 1] = {
                    t = now,
                    ingredient = ingredient.key,
                    flow = flow.key
                }
            end

            previous[flow.key][ingredient.key] = current
        end
    end

    trimHistory(now)
end

-- Drawing helpers.
local oldTerm = term.redirect(monitor)

local function writeAt(x, y, value, fg, bg)
    local width, height = term.getSize()

    if y < 1 or y > height or x > width then return end

    value = tostring(value)
    if x < 1 then
        value = value:sub(2 - x)
        x = 1
    end

    value = value:sub(1, width - x + 1)

    term.setCursorPos(x, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    term.write(value)
end

local function graphLine(ingredient, flow, now, width)
    local bins = {}
    local maximum = 0

    for i = 1, 20 do
        local binStart = now - (20 - i) * 30
        local binEnd = binStart + 30
        local count = 0

        for _, event in ipairs(history) do
            if event.ingredient == ingredient
                and event.flow == flow
                and event.t >= binStart
                and event.t < binEnd then
                count = count + 1
            end
        end

        bins[i] = count
        if count > maximum then maximum = count end
    end

    local output = ""
    local shown = math.min(20, width)

    for i = 1, shown do
        local binIndex = math.floor((i - 1) * 20 / shown) + 1
        local value = bins[binIndex]
        local digit = 0

        if maximum > 0 then
            digit = math.floor(value / maximum * 9 + 0.5)
        end

        output = output .. tostring(digit)
    end

    return output
end

local function render()
    local now = nowSeconds()
    trimHistory(now)

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()

    local width, height = term.getSize()

    writeAt(2, 1, "BLAZE CAKE INGREDIENT MONITOR",
        colors.orange, colors.black)

    writeAt(2, 2, "160s RATE  |  10m GRAPH  |  2h HISTORY",
        colors.lightGray, colors.black)

    local panelWidth = math.floor((width - 2) / 3)
    local graphWidth = math.max(1, math.min(20, panelWidth - 5))

    for index, ingredient in ipairs(ingredients) do
        local x = 2 + (index - 1) * panelWidth
        local pCount = countEvents(
            ingredient.key, "P", now - RATE_SECONDS, now)
        local cCount = countEvents(
            ingredient.key, "C", now - RATE_SECONDS, now)

        local threshold = thresholds[ingredient.key]
        local pAlert = pCount >= threshold
        local cAlert = cCount >= threshold

        writeAt(x, 4, ingredient.name,
            colors.yellow, colors.black)

        writeAt(x, 6, "PRODUCED: " .. pCount .. "/" .. threshold,
            pAlert and colors.red or colors.lime, colors.black)

        writeAt(x, 7, "USED:     " .. cCount .. "/" .. threshold,
            cAlert and colors.red or colors.cyan, colors.black)

        if pAlert or cAlert then
            writeAt(x, 9, "THRESHOLD REACHED",
                colors.white, colors.red)
        else
            writeAt(x, 9, "Below threshold",
                colors.green, colors.black)
        end

        writeAt(x, 11, "10-MIN GRAPH (30s bins)",
            colors.lightGray, colors.black)

        writeAt(x, 12, "P ",
            colors.lime, colors.black)
        writeAt(x + 2, 12,
            graphLine(ingredient.key, "P", now, graphWidth),
            colors.lime, colors.black)

        writeAt(x, 13, "C ",
            colors.cyan, colors.black)
        writeAt(x + 2, 13,
            graphLine(ingredient.key, "C", now, graphWidth),
            colors.cyan, colors.black)

        writeAt(x, 15, "P = Production",
            colors.lime, colors.black)
        writeAt(x, 16, "C = Consumption",
            colors.cyan, colors.black)
    end

    writeAt(2, height - 2,
        "Thresholds are per ingredient and per direction",
        colors.lightGray, colors.black)

    writeAt(2, height - 1,
        "Last update: " .. textutils.formatTime(os.time(), true),
        colors.gray, colors.black)
end

-- Event-driven sensor counting; timer is only for display and saving.
render()

local timer = os.startTimer(REFRESH_INTERVAL)
local lastSave = nowSeconds()

while true do
    local event = { os.pullEvent() }

    if event[1] == "redstone" then
        recordRisingEdges()

    elseif event[1] == "timer" and event[2] == timer then
        local now = nowSeconds()
        trimHistory(now)

        if now - lastSave >= SAVE_INTERVAL then
            saveAll()
            lastSave = now
        end

        render()
        timer = os.startTimer(REFRESH_INTERVAL)

    elseif event[1] == "terminate" then
        saveAll()
        term.redirect(oldTerm)
        error("Monitor stopped.")
    end
end

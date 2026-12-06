
-- ============================================================
-- BLAZE CAKE INGREDIENT MONITOR
-- ============================================================
-- Computer: computer_2
-- Monitor: monitor_2
-- Production relay: redstone_relay_1
-- Consumption relay: redstone_relay_2
--
-- Counting: redstone events, rising edges only
-- Graph: paintutils connected lines, 5-second bins
-- Graph history: 10 minutes
-- Event history: 2 hours
-- Save interval: 10 seconds
-- ============================================================

local MONITOR_NAME = "monitor_2"
local PRODUCTION_RELAY = "redstone_relay_2"
local CONSUMPTION_RELAY = "redstone_relay_1"

local HISTORY_FILE = "blaze_history.dat"
local CONFIG_FILE = "blaze_config.dat"

local HISTORY_SECONDS = 7200
local GRAPH_SECONDS = 600
local GRAPH_BIN_SECONDS = 5
local GRAPH_BINS = 120
local RATE_SECONDS = 160

local REFRESH_INTERVAL = 1
local SAVE_INTERVAL = 10

-- ------------------------------------------------------------
-- INGREDIENT CONFIGURATION
-- ------------------------------------------------------------

local ingredients = {
    {
        key = "egg",
        name = "EGG POWDER",
        side = "front"
    },
    {
        key = "sugar",
        name = "SUGAR",
        side = "bottom"
    },
    {
        key = "cinder",
        name = "CINDER FLOUR",
        side = "back"
    }
}

local thresholds = {
    egg = 18,
    sugar = 18,
    cinder = 18
}

-- ------------------------------------------------------------
-- PERIPHERAL SETUP
-- ------------------------------------------------------------

local function getPeripheral(name, expectedType)
    if not peripheral.isPresent(name) then
        error("Peripheral not found: " .. name)
    end

    local actual = peripheral.getType(name)

    if actual ~= expectedType then
        error(
            name .. " has type " .. tostring(actual) ..
            ", expected " .. expectedType
        )
    end

    return peripheral.wrap(name)
end

local monitor = getPeripheral(MONITOR_NAME, "monitor")

local productionRelay =
    getPeripheral(PRODUCTION_RELAY, "redstone_relay")

local consumptionRelay =
    getPeripheral(CONSUMPTION_RELAY, "redstone_relay")

local relays = {
    P = productionRelay,
    C = consumptionRelay
}

monitor.setTextScale(0.5)

local oldTerm = term.redirect(monitor)

-- ------------------------------------------------------------
-- TIME
-- ------------------------------------------------------------

local function nowSeconds()
    return math.floor(os.epoch("utc") / 1000)
end

-- ------------------------------------------------------------
-- CONFIGURATION SAVE / LOAD
-- ------------------------------------------------------------

local function loadConfig()
    if not fs.exists(CONFIG_FILE) then
        return
    end

    local file = fs.open(CONFIG_FILE, "r")
    if not file then
        return
    end

    local ok, saved =
        pcall(textutils.unserialize, file.readAll())

    file.close()

    if ok and type(saved) == "table" then
        for key, value in pairs(saved) do
            if thresholds[key]
                and type(value) == "number"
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

-- ------------------------------------------------------------
-- HISTORY SAVE / LOAD
-- ------------------------------------------------------------

-- Each event:
-- { t = timestamp, ingredient = "egg", flow = "P" }

local history = {}

local function loadHistory()
    if not fs.exists(HISTORY_FILE) then
        return
    end

    local file = fs.open(HISTORY_FILE, "r")

    if not file then
        return
    end

    local ok, saved =
        pcall(textutils.unserialize, file.readAll())

    file.close()

    if ok and type(saved) == "table" then
        history = saved
    end
end

local function trimHistory(now)
    local kept = {}

    for _, event in ipairs(history) do
        if type(event) == "table"
            and type(event.t) == "number"
            and event.t <= now
            and event.t >= now - HISTORY_SECONDS
            and (event.flow == "P" or event.flow == "C")
            and (
                event.ingredient == "egg"
                or event.ingredient == "sugar"
                or event.ingredient == "cinder"
            ) then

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

trimHistory(nowSeconds())

-- ------------------------------------------------------------
-- COUNTER FUNCTIONS
-- ------------------------------------------------------------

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
    return relays[flow].getInput(ingredient.side) == true
end

-- Remember the current state without counting it.
local previous = {
    P = {},
    C = {}
}

for _, ingredient in ipairs(ingredients) do
    previous.P[ingredient.key] =
        readInput("P", ingredient)

    previous.C[ingredient.key] =
        readInput("C", ingredient)
end

-- Called only after a redstone event.
local function processRedstone()
    local now = nowSeconds()

    for _, ingredient in ipairs(ingredients) do
        for _, flow in ipairs({"P", "C"}) do

            local current = readInput(flow, ingredient)
            local old = previous[flow][ingredient.key]

            -- Count only OFF -> ON transitions.
            if current and not old then
                history[#history + 1] = {
                    t = now,
                    ingredient = ingredient.key,
                    flow = flow
                }
            end

            previous[flow][ingredient.key] = current
        end
    end

    trimHistory(now)
end

-- ------------------------------------------------------------
-- DISPLAY HELPERS
-- ------------------------------------------------------------

local function writeAt(x, y, value, foreground, background)
    local width, height = term.getSize()

    if y < 1 or y > height then
        return
    end

    if x > width then
        return
    end

    value = tostring(value)

    if x < 1 then
        value = value:sub(2 - x)
        x = 1
    end

    value = value:sub(1, width - x + 1)

    term.setCursorPos(x, y)

    term.setTextColor(foreground or colors.white)
    term.setBackgroundColor(background or colors.black)

    term.write(value)
end

local function horizontalLine(x1, y, x2, colour)
    if x2 > x1 then
        paintutils.drawLine(x1, y, x2, y, colour)
    end
end

-- ------------------------------------------------------------
-- GRAPH DATA
-- ------------------------------------------------------------

local function getGraphBins(ingredient, flow, now)
    local bins = {}

    for i = 1, GRAPH_BINS do
        bins[i] = 0
    end

    -- Align bins to fixed five-second clock boundaries.
    local graphEnd = math.floor(now / GRAPH_BIN_SECONDS)
        * GRAPH_BIN_SECONDS

    local graphStart = graphEnd - GRAPH_SECONDS

    for _, event in ipairs(history) do
        if event.ingredient == ingredient
            and event.flow == flow
            and event.t >= graphStart
            and event.t <= graphEnd then

            local index = math.floor(
                (event.t - graphStart) / GRAPH_BIN_SECONDS
            ) + 1

            -- Include events exactly on the latest boundary.
            index = math.min(index, GRAPH_BINS)

            if index >= 1 then
                bins[index] = bins[index] + 1
            end
        end
    end

    return bins
end

-- ------------------------------------------------------------
-- PAINTUTILS GRAPH RENDERER
-- ------------------------------------------------------------

local function drawGraph(
    productionBins,
    consumptionBins,
    x,
    y,
    width,
    height,
    maximum
)
    if width < 2 or height < 2 then
        return
    end

    maximum = math.max(maximum, 1)

    -- Grid lines.
    local gridPositions = {
        0,
        math.floor((height - 1) / 2),
        height - 1
    }

    for _, offset in ipairs(gridPositions) do
        horizontalLine(
            x,
            y + offset,
            x + width - 1,
            colors.gray
        )
    end

    -- Draw production line.
    local lastX, lastY = nil, nil

    for i = 1, GRAPH_BINS do
        local px = x + math.floor(
            (i - 1) * (width - 1) / (GRAPH_BINS - 1) + 0.5
        )

        local py = y + height - 1 - math.floor(
            productionBins[i] / maximum * (height - 1) + 0.5
        )

        if lastX then
            paintutils.drawLine(
                lastX, lastY,
                px, py,
                colors.lime
            )
        end

        lastX, lastY = px, py
    end

    -- Draw consumption line.
    lastX, lastY = nil, nil

    for i = 1, GRAPH_BINS do
        local px = x + math.floor(
            (i - 1) * (width - 1) / (GRAPH_BINS - 1) + 0.5
        )

        local py = y + height - 1 - math.floor(
            consumptionBins[i] / maximum * (height - 1) + 0.5
        )

        if lastX then
            paintutils.drawLine(
                lastX, lastY,
                px, py,
                colors.cyan
            )
        end

        lastX, lastY = px, py
    end
end

-- ------------------------------------------------------------
-- COMPLETE DASHBOARD
-- ------------------------------------------------------------

local function render()
    local now = nowSeconds()

    trimHistory(now)

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()

    local width, height = term.getSize()

    -- Header.
    writeAt(
        2, 1,
        "BLAZE CAKE  /  INGREDIENT FLOW",
        colors.orange
    )

    writeAt(
        2, 2,
        "10 MIN GRAPH  |  5 SEC SAMPLES  |  2 HOUR HISTORY",
        colors.lightGray
    )

    -- Layout adapts to monitor dimensions.
    local graphX = 5
    local graphWidth = width - graphX - 2

    local graphHeight = 5
    local sectionHeight = math.floor((height - 5) / 3)

    if graphWidth < 10 then
        error("Monitor is too narrow. Increase monitor size.")
    end

    if sectionHeight < 9 then
        error("Monitor is too short. Increase monitor size.")
    end

    for index, ingredient in ipairs(ingredients) do
        local top = 4 + (index - 1) * sectionHeight

        local productionBins =
            getGraphBins(ingredient.key, "P", now)

        local consumptionBins =
            getGraphBins(ingredient.key, "C", now)

        -- Shared vertical scale.
        local maximum = 1

        for i = 1, GRAPH_BINS do
            maximum = math.max(
                maximum,
                productionBins[i],
                consumptionBins[i]
            )
        end

        -- Rolling 160-second counters.
        local productionCount = countEvents(
            ingredient.key,
            "P",
            now - RATE_SECONDS,
            now
        )

        local consumptionCount = countEvents(
            ingredient.key,
            "C",
            now - RATE_SECONDS,
            now
        )

        local threshold = thresholds[ingredient.key]

        -- Ingredient title.
        writeAt(
            2,
            top,
            ingredient.name,
            colors.yellow
        )

        -- Production and consumption counts.
        writeAt(
            2,
            top + 1,
            "P " .. productionCount .. "/" .. threshold,
            productionCount < threshold
                and colors.red or colors.lime
        )

        writeAt(
            15,
            top + 1,
            "C " .. consumptionCount .. "/" .. threshold,
            consumptionCount < threshold
                and colors.red or colors.cyan
        )

        -- Graph.
        local graphY = top + 2

        drawGraph(
            productionBins,
            consumptionBins,
            graphX,
            graphY,
            graphWidth,
            graphHeight,
            maximum
        )

        -- Time labels.
        writeAt(
            graphX,
            graphY + graphHeight,
            "-10m",
            colors.lightGray
        )

        writeAt(
            graphX + math.floor(graphWidth / 2) - 2,
            graphY + graphHeight,
            "-5m",
            colors.lightGray
        )

        writeAt(
            graphX + graphWidth - 3,
            graphY + graphHeight,
            "NOW",
            colors.lightGray
        )

        local productionLow = productionCount < threshold
        local consumptionLow = consumptionCount < threshold
        
        local status = "OK"
        local statusColour = colors.green
        
        if productionLow or consumptionLow then
            status = "LOW FLOW"
            statusColour = colors.red
        end

        writeAt(
            2,
            graphY + graphHeight + 1,
            status,
            statusColour
        )
    end

    -- Footer.
    writeAt(
        2,
        height,
        "GREEN: PRODUCTION   CYAN: CONSUMPTION",
        colors.lightGray
    )
end

-- ------------------------------------------------------------
-- MAIN EVENT LOOP
-- ------------------------------------------------------------

local lastSave = nowSeconds()

render()

local timer = os.startTimer(REFRESH_INTERVAL)

while true do
    local event = { os.pullEventRaw() }

    if event[1] == "redstone" then
        -- Sensor counting is event-driven.
        processRedstone()

    elseif event[1] == "timer" and event[2] == timer then
        local now = nowSeconds()

        trimHistory(now)

        -- Periodic saving.
        if now - lastSave >= SAVE_INTERVAL then
            saveAll()
            lastSave = now
        end

        -- Refresh the graphs.
        render()

        timer = os.startTimer(REFRESH_INTERVAL)

    elseif event[1] == "terminate" then
        saveAll()
        term.redirect(oldTerm)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        print("Blaze Cake monitor stopped.")
        return
    end
end

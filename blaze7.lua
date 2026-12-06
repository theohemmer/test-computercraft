
--[[
    BLAZE CAKE PRODUCTION MONITOR
    ComputerCraft: Tweaked

    HARDWARE
    Computer: computer_2
    Monitor: monitor_2
    Production relay: redstone_relay_1
    Consumption relay: redstone_relay_2

    RELAY INPUTS
    Egg Powder: front
    Sugar: bottom
    Cinder Flour: back

    SHORT TERM THRESHOLD
    18 items per 160 seconds

    LONG TERM THRESHOLD
    810 items per 2 hours

    GRAPH
    Last 10 minutes
    5-second bins
    Production: green
    Consumption: cyan
    Background: black

    COUNTING
    Event-driven redstone detection.
    Only OFF -> ON transitions count.
]]

--------------------------------------------------
-- CONFIGURATION
--------------------------------------------------

local MONITOR_NAME = "monitor_2"

local RELAYS = {
    production = "redstone_relay_1",
    consumption = "redstone_relay_2"
}

local INGREDIENTS = {
    {
        id = "egg",
        name = "Egg Powder",
        side = "front"
    },
    {
        id = "sugar",
        name = "Sugar",
        side = "bottom"
    },
    {
        id = "cinder",
        name = "Cinder Flour",
        side = "back"
    }
}

local SHORT_WINDOW = 160
local SHORT_TARGET = 18

local LONG_WINDOW = 7200
local LONG_TARGET = 810

local HISTORY_FILE = "blaze_history.dat"
local CONFIG_FILE = "blaze_config.dat"

local GRAPH_WINDOW = 600
local GRAPH_BIN_SIZE = 5
local GRAPH_BIN_COUNT =
    GRAPH_WINDOW / GRAPH_BIN_SIZE

local SAVE_INTERVAL = 10
local REFRESH_INTERVAL = 1

--------------------------------------------------
-- COLORS
--------------------------------------------------

local COLOR_BACKGROUND = colors.black
local COLOR_TEXT = colors.white
local COLOR_OK = colors.lime
local COLOR_LOW = colors.red
local COLOR_PRODUCTION = colors.green
local COLOR_CONSUMPTION = colors.cyan
local COLOR_MUTED = colors.lightGray
local COLOR_TITLE = colors.yellow

--------------------------------------------------
-- PERIPHERAL SETUP
--------------------------------------------------

local function requirePeripheral(name)
    if not peripheral.isPresent(name) then
        error("Missing peripheral: " .. name)
    end

    return peripheral.wrap(name)
end

local monitor = requirePeripheral(MONITOR_NAME)

local productionRelay =
    requirePeripheral(RELAYS.production)

local consumptionRelay =
    requirePeripheral(RELAYS.consumption)

local relays = {
    production = productionRelay,
    consumption = consumptionRelay
}

-- Use maximum recommended monitor resolution.
monitor.setTextScale(0.5)

--------------------------------------------------
-- CONFIGURATION FILE
--------------------------------------------------

local config = {
    shortTarget = SHORT_TARGET,
    longTarget = LONG_TARGET
}

local function loadConfig()

    if not fs.exists(CONFIG_FILE) then
        return
    end

    local file = fs.open(CONFIG_FILE, "r")

    if not file then
        return
    end

    local data =
        textutils.unserialize(file.readAll())

    file.close()

    if type(data) == "table" then

        if type(data.shortTarget) == "number"
            and data.shortTarget >= 0 then

            config.shortTarget = data.shortTarget
        end

        if type(data.longTarget) == "number"
            and data.longTarget >= 0 then

            config.longTarget = data.longTarget
        end
    end
end

local function saveConfig()

    local file = fs.open(CONFIG_FILE, "w")

    if not file then
        return
    end

    file.write(textutils.serialize(config))
    file.close()
end

loadConfig()

--------------------------------------------------
-- HISTORY
--------------------------------------------------

-- Each event:
--
-- {
--     t = timestamp,
--     ingredient = "egg",
--     flow = "production"
-- }

local history = {}

local function currentTime()
    return os.epoch("utc") / 1000
end

local function loadHistory()

    if not fs.exists(HISTORY_FILE) then
        return
    end

    local file = fs.open(HISTORY_FILE, "r")

    if not file then
        return
    end

    local data =
        textutils.unserialize(file.readAll())

    file.close()

    if type(data) == "table" then
        history = data
    end
end

local function saveHistory()

    local file = fs.open(HISTORY_FILE, "w")

    if not file then
        return
    end

    file.write(textutils.serialize(history))
    file.close()
end

-- Keep only events from the last two hours.

local function pruneHistory(now)

    local cutoff = now - LONG_WINDOW
    local cleaned = {}

    for _, event in ipairs(history) do

        if type(event) == "table"
            and type(event.t) == "number"
            and type(event.ingredient) == "string"
            and type(event.flow) == "string"
            and event.t >= cutoff then

            table.insert(cleaned, event)
        end
    end

    history = cleaned
end

loadHistory()
pruneHistory(currentTime())

--------------------------------------------------
-- EVENT-DRIVEN SENSOR COUNTING
--------------------------------------------------

local function readInput(flow, ingredient)

    local relay = relays[flow]

    return relay.getInput(ingredient.side)
end

-- Record initial input states.
-- This prevents phantom counts at startup.

local previousStates = {
    production = {},
    consumption = {}
}

for _, ingredient in ipairs(INGREDIENTS) do

    for flow, _ in pairs(relays) do

        previousStates[flow][ingredient.id] =
            readInput(flow, ingredient)
    end
end

local function recordEvent(ingredient, flow)

    table.insert(history, {
        t = currentTime(),
        ingredient = ingredient.id,
        flow = flow
    })
end

local function checkInputs()

    for flow, _ in pairs(relays) do

        for _, ingredient in ipairs(INGREDIENTS) do

            local currentState =
                readInput(flow, ingredient)

            local previousState =
                previousStates[flow][ingredient.id]

            -- Count only OFF -> ON transitions.

            if currentState and not previousState then
                recordEvent(ingredient, flow)
            end

            previousStates[flow][ingredient.id] =
                currentState
        end
    end
end

--------------------------------------------------
-- COUNTING FUNCTIONS
--------------------------------------------------

local function getCount(
    ingredientId,
    flow,
    window,
    now
)

    local count = 0
    local cutoff = now - window

    for _, event in ipairs(history) do

        if event.ingredient == ingredientId
            and event.flow == flow
            and event.t >= cutoff
            and event.t <= now then

            count = count + 1
        end
    end

    return count
end

--------------------------------------------------
-- SCREEN HELPERS
--------------------------------------------------

local function writeAt(x, y, value, color)

    local width, height = monitor.getSize()

    if y < 1 or y > height then
        return
    end

    if x < 1 or x > width then
        return
    end

    monitor.setCursorPos(x, y)
    monitor.setTextColor(color or COLOR_TEXT)
    monitor.write(
        tostring(value):sub(1, width - x + 1)
    )
end

local function writeRight(value, y, color)

    local width = monitor.getSize()

    value = tostring(value)

    local x = width - #value + 1

    if x >= 1 then
        writeAt(x, y, value, color)
    end
end

--------------------------------------------------
-- FIXED COUNTER LAYOUT
--------------------------------------------------

-- Fixed-width production field.
-- Exactly 10 spaces between production and consumption.
--
-- Production column never changes position.
-- Consumption column never changes position.

local PRODUCTION_FIELD_WIDTH = 12
local COUNTER_GAP = 10

local function writeCounterRow(
    y,
    label,
    productionCount,
    productionTarget,
    consumptionCount,
    consumptionTarget
)

    local labelText = label
    local productionText =
        tostring(productionCount)
        .. "/"
        .. tostring(productionTarget)

    local consumptionText =
        tostring(consumptionCount)
        .. "/"
        .. tostring(consumptionTarget)

    -- Label.
    writeAt(1, y, labelText, COLOR_MUTED)

    -- Production label.
    writeAt(7, y, "P ", COLOR_TEXT)

    -- Production value.
    writeAt(
        9,
        y,
        string.format(
            "%-" .. PRODUCTION_FIELD_WIDTH .. "s",
            productionText
        ),
        productionCount < productionTarget
            and COLOR_LOW or COLOR_PRODUCTION
    )

    -- Consumption column position is fixed.
    local consumptionX =
        9
        + PRODUCTION_FIELD_WIDTH
        + COUNTER_GAP

    -- Consumption label.
    writeAt(
        consumptionX,
        y,
        "C ",
        COLOR_TEXT
    )

    -- Consumption value.
    writeAt(
        consumptionX + 2,
        y,
        consumptionText,
        consumptionCount < consumptionTarget
            and COLOR_LOW or COLOR_CONSUMPTION
    )
end

--------------------------------------------------
-- GRAPH DATA
--------------------------------------------------

local function getGraphBins(ingredientId, now)

    local bins = {}

    for i = 1, GRAPH_BIN_COUNT do

        bins[i] = {
            production = 0,
            consumption = 0
        }
    end

    local graphEnd =
        math.floor(now / GRAPH_BIN_SIZE)
        * GRAPH_BIN_SIZE

    local graphStart =
        graphEnd - GRAPH_WINDOW

    for _, event in ipairs(history) do

        if event.ingredient == ingredientId
            and event.t >= graphStart
            and event.t < graphEnd then

            local index =
                math.floor(
                    (event.t - graphStart)
                    / GRAPH_BIN_SIZE
                ) + 1

            if index >= 1 and index <= GRAPH_BIN_COUNT then

                if event.flow == "production" then

                    bins[index].production =
                        bins[index].production + 1

                elseif event.flow == "consumption" then

                    bins[index].consumption =
                        bins[index].consumption + 1
                end
            end
        end
    end

    return bins
end

--------------------------------------------------
-- GRAPH DRAWING
-- CLEAN COLOURED PIXEL RENDERER
--
-- No special characters.
-- No grey grid.
-- No grey background.
-- Black background.
--------------------------------------------------

local function drawGraph(
    ingredientId,
    top,
    graphHeight,
    now
)

    local width = monitor.getSize()

    local left = 2
    local right = width - 1

    local graphWidth = right - left + 1

    if graphWidth < 2 or graphHeight < 2 then
        return
    end

    local bins =
        getGraphBins(ingredientId, now)

    --------------------------------------------------
    -- BLACK PIXEL CANVAS
    --------------------------------------------------

    local canvas = {}

    for y = 1, graphHeight do

        canvas[y] = {}

        for x = 1, graphWidth do
            canvas[y][x] = colors.black
        end
    end

    --------------------------------------------------
    -- SHARED GRAPH SCALE
    --------------------------------------------------

    local maximum = 1

    for _, bin in ipairs(bins) do

        maximum = math.max(
            maximum,
            bin.production,
            bin.consumption
        )
    end

    --------------------------------------------------
    -- BRESENHAM LINE DRAWING
    --------------------------------------------------

    local function drawLine(
        x1,
        y1,
        x2,
        y2,
        color
    )

        local dx = math.abs(x2 - x1)
        local dy = math.abs(y2 - y1)

        local sx = x1 < x2 and 1 or -1
        local sy = y1 < y2 and 1 or -1

        local err = dx - dy

        while true do

            if x1 >= 1 and x1 <= graphWidth
                and y1 >= 1 and y1 <= graphHeight then

                canvas[y1][x1] = color
            end

            if x1 == x2 and y1 == y2 then
                break
            end

            local e2 = 2 * err

            if e2 > -dy then

                err = err - dy
                x1 = x1 + sx
            end

            if e2 < dx then

                err = err + dx
                y1 = y1 + sy
            end
        end
    end

    --------------------------------------------------
    -- GENERATE DATA POINTS
    --------------------------------------------------

    local productionPoints = {}
    local consumptionPoints = {}

    for x = 1, graphWidth do

        local index = math.floor(
            ((x - 1) / (graphWidth - 1))
            * (GRAPH_BIN_COUNT - 1)
        ) + 1

        local bin = bins[index]

        productionPoints[x] =
            graphHeight
            - math.floor(
                (bin.production / maximum)
                * (graphHeight - 1)
            )

        consumptionPoints[x] =
            graphHeight
            - math.floor(
                (bin.consumption / maximum)
                * (graphHeight - 1)
            )
    end

    --------------------------------------------------
    -- DRAW PRODUCTION
    --------------------------------------------------

    for x = 1, graphWidth - 1 do

        drawLine(
            x,
            productionPoints[x],
            x + 1,
            productionPoints[x + 1],
            COLOR_PRODUCTION
        )
    end

    --------------------------------------------------
    -- DRAW CONSUMPTION
    --------------------------------------------------

    for x = 1, graphWidth - 1 do

        drawLine(
            x,
            consumptionPoints[x],
            x + 1,
            consumptionPoints[x + 1],
            COLOR_CONSUMPTION
        )
    end

    --------------------------------------------------
    -- RENDER PIXELS TO MONITOR
    --------------------------------------------------

    for y = 1, graphHeight do

        local text = {}
        local foreground = {}
        local background = {}

        for x = 1, graphWidth do

            text[#text + 1] = " "

            foreground[#foreground + 1] =
                colors.toBlit(colors.black)

            background[#background + 1] =
                colors.toBlit(canvas[y][x])
        end

        monitor.setCursorPos(left, top + y - 1)

        monitor.blit(
            table.concat(text),
            table.concat(foreground),
            table.concat(background)
        )
    end
end

--------------------------------------------------
-- MAIN DISPLAY
--------------------------------------------------

local function render()

    local now = currentTime()

    pruneHistory(now)

    local width, height = monitor.getSize()

    monitor.setBackgroundColor(COLOR_BACKGROUND)
    monitor.setTextColor(COLOR_TEXT)
    monitor.clear()

    --------------------------------------------------
    -- HEADER
    --------------------------------------------------

    writeAt(
        1,
        1,
        "BLAZE CAKE PRODUCTION MONITOR",
        COLOR_TITLE
    )

    -- Legend on the left.
    writeAt(1, 2, "P", COLOR_PRODUCTION)
    writeAt(2, 2, " Production", COLOR_TEXT)

    writeAt(16, 2, "C", COLOR_CONSUMPTION)
    writeAt(17, 2, " Consumption", COLOR_TEXT)

    -- Technical information on the right.
    -- This is right-aligned and independent of counters.

    local info =
        "160s: " .. config.shortTarget
        .. " | 2h: " .. config.longTarget
        .. " | Graph: 10m / 5s"

    writeRight(info, 1, COLOR_MUTED)

    --------------------------------------------------
    -- INGREDIENT SECTIONS
    --------------------------------------------------

    local sectionHeight =
        math.floor((height - 2) / 3)

    for index, ingredient in ipairs(INGREDIENTS) do

        local top =
            3 + (index - 1) * sectionHeight

        if top <= height then

            --------------------------------------------------
            -- INGREDIENT TITLE
            --------------------------------------------------

            writeAt(
                1,
                top,
                ingredient.name,
                COLOR_TITLE
            )

            --------------------------------------------------
            -- SHORT TERM COUNTERS
            --------------------------------------------------

            local shortProduction = getCount(
                ingredient.id,
                "production",
                SHORT_WINDOW,
                now
            )

            local shortConsumption = getCount(
                ingredient.id,
                "consumption",
                SHORT_WINDOW,
                now
            )

            writeCounterRow(
                top + 1,
                "160s",
                shortProduction,
                config.shortTarget,
                shortConsumption,
                config.shortTarget
            )

            --------------------------------------------------
            -- TWO HOUR COUNTERS
            --------------------------------------------------

            local longProduction = getCount(
                ingredient.id,
                "production",
                LONG_WINDOW,
                now
            )

            local longConsumption = getCount(
                ingredient.id,
                "consumption",
                LONG_WINDOW,
                now
            )

            writeCounterRow(
                top + 2,
                "2h",
                longProduction,
                config.longTarget,
                longConsumption,
                config.longTarget
            )

            --------------------------------------------------
            -- GRAPH
            --
            -- No time label underneath.
            -- The freed row is used by the graph.
            --------------------------------------------------

            local graphTop = top + 3
            local graphHeight = sectionHeight - 3

            if graphHeight >= 2
                and graphTop + graphHeight - 1 <= height then

                drawGraph(
                    ingredient.id,
                    graphTop,
                    graphHeight,
                    now
                )
            end
        end
    end
end

--------------------------------------------------
-- MAIN EVENT LOOP
--------------------------------------------------

local function shutdown()

    saveHistory()
    saveConfig()

    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
    monitor.clear()
end

local running = true

local refreshTimer =
    os.startTimer(REFRESH_INTERVAL)

local saveTimer =
    os.startTimer(SAVE_INTERVAL)

render()

while running do

    local event, param = os.pullEventRaw()

    if event == "redstone" then

        -- Sensor counting is event-driven.
        checkInputs()

    elseif event == "timer" then

        if param == refreshTimer then

            render()

            refreshTimer =
                os.startTimer(REFRESH_INTERVAL)

        elseif param == saveTimer then

            pruneHistory(currentTime())
            saveHistory()

            saveTimer =
                os.startTimer(SAVE_INTERVAL)
        end

    elseif event == "terminate" then

        running = false
    end
end

shutdown()

print("Blaze monitor stopped safely.")

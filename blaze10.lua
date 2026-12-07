
--[[
    BLAZE CAKE PRODUCTION MONITOR
    Compact history + Blaze Cake consumption

    COMPUTER:
    computer_2

    MONITOR:
    monitor_2

    RELAYS:
    Production:   redstone_relay_1
    Consumption: redstone_relay_2
    Blaze Cake:   redstone_relay_4

    INGREDIENT INPUTS:
    Egg Powder: front
    Sugar: bottom
    Cinder Flour: back

    BLAZE CAKE INPUT:
    redstone_relay_4 bottom

    SHORT TERM:
    18 items / 160 seconds

    LONG TERM:
    810 items / 7200 seconds

    GRAPH:
    10 minutes / 5-second bins

    HISTORY:
    Supports old 6-counter history records.
    New records contain 7 counters.
]]

--------------------------------------------------
-- CONFIGURATION
--------------------------------------------------

local MONITOR_NAME = "monitor_2"

local RELAYS = {
    production = "redstone_relay_2",
    consumption = "redstone_relay_1"
}

local BLAZE_CAKE_RELAY = "redstone_relay_4"
local BLAZE_CAKE_SIDE = "bottom"

local INGREDIENTS = {
    { id = "egg", name = "Egg Powder", side = "front" },
    { id = "sugar", name = "Sugar", side = "bottom" },
    { id = "cinder", name = "Cinder Flour", side = "back" }
}

local SHORT_WINDOW = 160
local SHORT_TARGET = 18

local LONG_WINDOW = 7200
local LONG_TARGET = 810

local HISTORY_FILE = "blaze_history.dat"
local CONFIG_FILE = "blaze_config.dat"

local GRAPH_WINDOW = 600
local GRAPH_BIN_SIZE = 5
local GRAPH_BIN_COUNT = GRAPH_WINDOW / GRAPH_BIN_SIZE

local SAVE_INTERVAL = 10
local REFRESH_INTERVAL = 1

--------------------------------------------------
-- COLORS
--------------------------------------------------

local COLOR_BACKGROUND = colors.black
local COLOR_TEXT = colors.white
local COLOR_LOW = colors.red
local COLOR_PRODUCTION = colors.green
local COLOR_CONSUMPTION = colors.cyan
local COLOR_MUTED = colors.lightGray
local COLOR_TITLE = colors.yellow

--------------------------------------------------
-- PERIPHERALS
--------------------------------------------------

local function requirePeripheral(name)

    if not peripheral.isPresent(name) then
        error("Missing peripheral: " .. name)
    end

    return peripheral.wrap(name)
end

local monitor = requirePeripheral(MONITOR_NAME)

local relays = {
    production = requirePeripheral(RELAYS.production),
    consumption = requirePeripheral(RELAYS.consumption)
}

local blazeCakeRelay =
    requirePeripheral(BLAZE_CAKE_RELAY)

monitor.setTextScale(0.5)

--------------------------------------------------
-- TIME
--------------------------------------------------

local function currentTime()
    return os.epoch("utc") / 1000
end

local function currentSecond()
    return math.floor(currentTime())
end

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
    if not file then return end

    local data = textutils.unserialize(file.readAll())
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
    if not file then return end

    file.write(textutils.serialize(config))
    file.close()
end

loadConfig()

--------------------------------------------------
-- HISTORY
--------------------------------------------------

-- Each second contains one bucket:
--
-- { eggP, eggC, sugarP, sugarC, cinderP, cinderC, cakeC }
--
-- Old history has only six counters.
-- The loader automatically adds cakeC = 0.

local history = {}

local FLOW_INDEX = {
    production = 1,
    consumption = 2
}

local INGREDIENT_INDEX = {
    egg = 0,
    sugar = 2,
    cinder = 4
}

local function getBucket(timestamp)

    local bucket = history[timestamp]

    if not bucket then

        bucket = {
            0, 0, 0, 0, 0, 0, 0
        }

        history[timestamp] = bucket
    end

    return bucket
end

--------------------------------------------------
-- PRUNE HISTORY
--------------------------------------------------

local function pruneHistory(now)

    local cutoff = now - LONG_WINDOW

    for timestamp in pairs(history) do

        if timestamp < cutoff then
            history[timestamp] = nil
        end
    end
end

--------------------------------------------------
-- LOAD HISTORY
-- OLD AND NEW FORMATS SUPPORTED
--------------------------------------------------

local function loadHistory()

    if not fs.exists(HISTORY_FILE) then
        return
    end

    local file = fs.open(HISTORY_FILE, "r")
    if not file then return end

    local now = currentTime()
    local cutoff = now - LONG_WINDOW

    while true do

        local line = file.readLine()

        if not line then
            break
        end

        -- First try the new format:
        -- timestamp + 7 counters.

        local t, a, b, c, d, e, f, g =
            line:match(
                "^(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+)$"
            )

        if not t then

            -- Old format:
            -- timestamp + 6 counters.

            t, a, b, c, d, e, f =
                line:match(
                    "^(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+)$"
                )

            g = "0"
        end

        if t then

            local timestamp = tonumber(t)

            if timestamp
                and timestamp >= cutoff
                and timestamp <= now then

                history[timestamp] = {
                    tonumber(a),
                    tonumber(b),
                    tonumber(c),
                    tonumber(d),
                    tonumber(e),
                    tonumber(f),
                    tonumber(g)
                }
            end
        end
    end

    file.close()
end

--------------------------------------------------
-- SAVE HISTORY
-- ALWAYS WRITES THE NEW FORMAT
--------------------------------------------------

local function saveHistory()

    pruneHistory(currentTime())

    local timestamps = {}

    for timestamp in pairs(history) do

        timestamps[#timestamps + 1] = timestamp
    end

    table.sort(timestamps)

    local file = fs.open(HISTORY_FILE, "w")

    if not file then
        error("Cannot save history: disk full or unavailable")
    end

    for _, timestamp in ipairs(timestamps) do

        local bucket = history[timestamp]

        local line = table.concat({
            tostring(timestamp),
            tostring(bucket[1]),
            tostring(bucket[2]),
            tostring(bucket[3]),
            tostring(bucket[4]),
            tostring(bucket[5]),
            tostring(bucket[6]),
            tostring(bucket[7])
        }, ",")

        file.writeLine(line)
    end

    file.close()
end

--------------------------------------------------
-- INITIAL HISTORY LOAD
--------------------------------------------------

loadHistory()
pruneHistory(currentTime())

--------------------------------------------------
-- SENSOR STATES
--------------------------------------------------

local previousStates = {
    production = {},
    consumption = {}
}

-- Read initial states.
-- This prevents phantom counts at startup.

for _, ingredient in ipairs(INGREDIENTS) do

    for flow, relay in pairs(relays) do

        previousStates[flow][ingredient.id] =
            relay.getInput(ingredient.side)
    end
end

local previousBlazeCakeState =
    blazeCakeRelay.getInput(BLAZE_CAKE_SIDE)

--------------------------------------------------
-- INGREDIENT EVENT COUNTING
--------------------------------------------------

local function recordEvent(ingredient, flow)

    local timestamp = currentSecond()

    local bucket = getBucket(timestamp)

    local index =
        INGREDIENT_INDEX[ingredient.id]
        + FLOW_INDEX[flow]

    bucket[index] = bucket[index] + 1
end

local function checkInputs()

    for flow, relay in pairs(relays) do

        for _, ingredient in ipairs(INGREDIENTS) do

            local currentState =
                relay.getInput(ingredient.side)

            local previousState =
                previousStates[flow][ingredient.id]

            -- Count only OFF -> ON.

            if currentState and not previousState then

                recordEvent(ingredient, flow)
            end

            previousStates[flow][ingredient.id] =
                currentState
        end
    end

    --------------------------------------------------
    -- BLAZE CAKE CONSUMPTION
    --------------------------------------------------

    local currentState =
        blazeCakeRelay.getInput(BLAZE_CAKE_SIDE)

    if currentState and not previousBlazeCakeState then

        local bucket = getBucket(currentSecond())

        bucket[7] = bucket[7] + 1
    end

    previousBlazeCakeState = currentState
end

--------------------------------------------------
-- INGREDIENT COUNTS
--------------------------------------------------

local function getCount(
    ingredientId,
    flow,
    window,
    now
)

    local count = 0
    local cutoff = now - window

    local index =
        INGREDIENT_INDEX[ingredientId]
        + FLOW_INDEX[flow]

    for timestamp, bucket in pairs(history) do

        if timestamp >= cutoff and timestamp <= now then

            count = count + bucket[index]
        end
    end

    return count
end

--------------------------------------------------
-- BLAZE CAKE COUNTS
--------------------------------------------------

local function getBlazeCakeCount(window, now)

    local count = 0
    local cutoff = now - window

    for timestamp, bucket in pairs(history) do

        if timestamp >= cutoff and timestamp <= now then

            count = count + bucket[7]
        end
    end

    return count
end

--------------------------------------------------
-- SCREEN HELPERS
--------------------------------------------------

local function writeAt(x, y, value, color)

    local width, height = monitor.getSize()

    if y < 1 or y > height then return end
    if x < 1 or x > width then return end

    monitor.setBackgroundColor(COLOR_BACKGROUND)
    monitor.setTextColor(color or COLOR_TEXT)
    monitor.setCursorPos(x, y)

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
-- INGREDIENT COUNTER LAYOUT
--------------------------------------------------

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

    local productionText =
        tostring(productionCount)
        .. "/"
        .. tostring(productionTarget)

    local consumptionText =
        tostring(consumptionCount)
        .. "/"
        .. tostring(consumptionTarget)

    writeAt(1, y, label, COLOR_MUTED)

    writeAt(7, y, "P ", COLOR_TEXT)

    writeAt(
        9,
        y,
        string.format(
            "%-" .. PRODUCTION_FIELD_WIDTH .. "s",
            productionText
        ):sub(1, PRODUCTION_FIELD_WIDTH),
        productionCount < productionTarget
            and COLOR_LOW or COLOR_PRODUCTION
    )

    local consumptionX =
        9 + PRODUCTION_FIELD_WIDTH + COUNTER_GAP

    writeAt(consumptionX, y, "C ", COLOR_TEXT)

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

    local productionIndex =
        INGREDIENT_INDEX[ingredientId] + 1

    local consumptionIndex =
        INGREDIENT_INDEX[ingredientId] + 2

    for timestamp, bucket in pairs(history) do

        if timestamp >= graphStart
            and timestamp < graphEnd then

            local index =
                math.floor(
                    (timestamp - graphStart)
                    / GRAPH_BIN_SIZE
                ) + 1

            if index >= 1 and index <= GRAPH_BIN_COUNT then

                bins[index].production =
                    bins[index].production
                    + bucket[productionIndex]

                bins[index].consumption =
                    bins[index].consumption
                    + bucket[consumptionIndex]
            end
        end
    end

    return bins
end

--------------------------------------------------
-- GRAPH RENDERER
-- Coloured background pixels using spaces.
-- No special characters or grey grid.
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

    local bins = getGraphBins(ingredientId, now)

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
    -- LINE DRAWING
    --------------------------------------------------

    local function drawLine(
        x1, y1,
        x2, y2,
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
    -- POINTS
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
    -- PRODUCTION LINE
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
    -- CONSUMPTION LINE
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
    -- RENDER GRAPH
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
-- BLAZE CAKE DISPLAY
--------------------------------------------------

local function writeBlazeCakeLine(
    y,
    label,
    count,
    warning,
    blinkPhase,
    width
)

    local background = colors.black
    local textColor = colors.green

    if warning and blinkPhase then

        background = colors.red
        textColor = colors.white
    end

    local text =
        "BLAZE CAKE " .. label .. ": "
        .. tostring(count)
        .. " / "
        .. tostring(
            label == "160s"
            and config.shortTarget
            or config.longTarget
        )

    monitor.setBackgroundColor(background)
    monitor.setTextColor(textColor)
    monitor.setCursorPos(1, y)

    -- Fill the complete line so the red warning
    -- background extends across the monitor.

    monitor.write(
        text .. string.rep(
            " ",
            math.max(0, width - #text)
        )
    )

    monitor.setBackgroundColor(colors.black)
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

    local info =
        "160s: " .. config.shortTarget
        .. " | 2h: " .. config.longTarget
        .. " | Graph: 10m / 5s"

    writeRight(info, 1, COLOR_MUTED)

    --------------------------------------------------
    -- LEGEND
    --------------------------------------------------

    writeAt(1, 2, "P", COLOR_PRODUCTION)
    writeAt(2, 2, " Production", COLOR_TEXT)

    writeAt(16, 2, "C", COLOR_CONSUMPTION)
    writeAt(17, 2, " Consumption", COLOR_TEXT)

    --------------------------------------------------
    -- BLAZE CAKE COUNTERS
    --------------------------------------------------

    local blazeShort =
        getBlazeCakeCount(SHORT_WINDOW, now)

    local blazeLong =
        getBlazeCakeCount(LONG_WINDOW, now)

    local blazeWarning =
        blazeShort > config.shortTarget
        or blazeLong > config.longTarget

    -- Two phases per second.
    local blinkPhase =
        math.floor(now * 2) % 2 == 0

    writeBlazeCakeLine(
        3,
        "160s",
        blazeShort,
        blazeWarning,
        blinkPhase,
        width
    )

    writeBlazeCakeLine(
        4,
        "2h",
        blazeLong,
        blazeWarning,
        blinkPhase,
        width
    )

    --------------------------------------------------
    -- INGREDIENT SECTIONS
    --------------------------------------------------

    local sectionHeight =
        math.floor((height - 4) / 3)

    for index, ingredient in ipairs(INGREDIENTS) do

        local top =
            5 + (index - 1) * sectionHeight

        if top <= height then

            writeAt(
                1,
                top,
                ingredient.name,
                COLOR_TITLE
            )

            --------------------------------------------------
            -- SHORT TERM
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
            -- LONG TERM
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

    monitor.setBackgroundColor(colors.black)
end

--------------------------------------------------
-- SHUTDOWN
--------------------------------------------------

local function shutdown()

    saveHistory()
    saveConfig()

    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
    monitor.clear()
end

--------------------------------------------------
-- MAIN EVENT LOOP
--------------------------------------------------

local running = true

local refreshTimer =
    os.startTimer(REFRESH_INTERVAL)

local saveTimer =
    os.startTimer(SAVE_INTERVAL)

render()

while running do

    local event, param = os.pullEventRaw()

    if event == "redstone" then

        checkInputs()

    elseif event == "timer" then

        if param == refreshTimer then

            render()

            refreshTimer =
                os.startTimer(REFRESH_INTERVAL)

        elseif param == saveTimer then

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

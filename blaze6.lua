
--[[
    BLAZE CAKE PRODUCTION MONITOR
    ComputerCraft: Tweaked

    Hardware:
      Computer: computer_2
      Monitor: monitor_2
      Production relay: redstone_relay_1
      Consumption relay: redstone_relay_2

    Relay inputs:
      Egg Powder: front
      Sugar:      bottom
      Cinder Flour: back

    Thresholds:
      Short term: 18 items / 160 seconds
      Long term:  810 items / 2 hours

    Graph:
      Last 10 minutes
      5-second bins
      Production: green
      Consumption: cyan
]]

--------------------------------------------------
-- CONFIGURATION
--------------------------------------------------

local MONITOR_NAME = "monitor_2"

local RELAYS = {
    production = "redstone_relay_2",
    consumption = "redstone_relay_1"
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
local GRAPH_BIN_COUNT = GRAPH_WINDOW / GRAPH_BIN_SIZE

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
local COLOR_GRID = colors.gray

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
local productionRelay = requirePeripheral(RELAYS.production)
local consumptionRelay = requirePeripheral(RELAYS.consumption)

local relays = {
    production = productionRelay,
    consumption = consumptionRelay
}

local oldTerm = term.current()
term.redirect(monitor)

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

    local data = textutils.unserialize(file.readAll())
    file.close()

    if type(data) == "table" then
        if type(data.shortTarget) == "number" then
            config.shortTarget = data.shortTarget
        end

        if type(data.longTarget) == "number" then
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
-- {
--   t = timestamp,
--   ingredient = "egg",
--   flow = "production" or "consumption"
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

    local data = textutils.unserialize(file.readAll())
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
            and event.t >= cutoff then

            table.insert(cleaned, event)
        end
    end

    history = cleaned
end

loadHistory()
pruneHistory(currentTime())

--------------------------------------------------
-- EVENT COUNTING
--------------------------------------------------

local function readInput(flow, ingredient)
    local relay = relays[flow]
    return relay.getInput(ingredient.side)
end

-- Remember initial states to avoid counting an input
-- that was already ON when the computer started.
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
            local currentState = readInput(flow, ingredient)
            local previousState =
                previousStates[flow][ingredient.id]

            -- Count only OFF -> ON transitions.
            if currentState and not previousState then
                recordEvent(ingredient, flow)
            end

            previousStates[flow][ingredient.id] = currentState
        end
    end
end

--------------------------------------------------
-- COUNTING FUNCTIONS
--------------------------------------------------

local function getCount(ingredientId, flow, window, now)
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

    if y < 1 or y > height or x > width then
        return
    end

    monitor.setCursorPos(x, y)
    monitor.setTextColor(color or COLOR_TEXT)
    monitor.write(tostring(value):sub(1, width - x + 1))
end

local function writeCounterRow(
    y,
    label,
    productionCount,
    productionTarget,
    consumptionCount,
    consumptionTarget
)
    monitor.setCursorPos(1, y)

    monitor.setTextColor(COLOR_TEXT)
    monitor.write(label .. "  P ")

    monitor.setTextColor(
        productionCount < productionTarget
        and COLOR_LOW or COLOR_PRODUCTION
    )

    monitor.write(
        productionCount .. "/" .. productionTarget
    )

    monitor.setTextColor(COLOR_TEXT)
    monitor.write("   C ")

    monitor.setTextColor(
        consumptionCount < consumptionTarget
        and COLOR_LOW or COLOR_CONSUMPTION
    )

    monitor.write(
        consumptionCount .. "/" .. consumptionTarget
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
        math.floor(now / GRAPH_BIN_SIZE) * GRAPH_BIN_SIZE

    local graphStart = graphEnd - GRAPH_WINDOW

    for _, event in ipairs(history) do
        if event.ingredient == ingredientId
            and event.t >= graphStart
            and event.t < graphEnd then

            local index =
                math.floor(
                    (event.t - graphStart) / GRAPH_BIN_SIZE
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
-- HIGH RESOLUTION SUBPIXEL GRAPH
-- 2 vertical pixels per terminal character
-- Green = production
-- Cyan  = consumption
-- Black = background
--------------------------------------------------

local function drawGraph(ingredientId, top, graphHeight, now)

    local width = monitor.getSize()

    local left = 2
    local right = width - 1
    local graphWidth = right - left + 1

    if graphWidth < 2 or graphHeight < 2 then
        return
    end

    local pixelWidth = graphWidth
    local pixelHeight = graphHeight * 2

    local bins = getGraphBins(ingredientId, now)

    --------------------------------------------------
    -- CREATE BLACK PIXEL CANVAS
    --------------------------------------------------

    local canvas = {}

    for y = 1, pixelHeight do
        canvas[y] = {}

        for x = 1, pixelWidth do
            canvas[y][x] = colors.black
        end
    end

    --------------------------------------------------
    -- FIND MAXIMUM VALUE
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
    -- BRESENHAM LINE ALGORITHM
    -- Supports all line directions and slopes.
    --------------------------------------------------

    local function drawLine(x1, y1, x2, y2, color)

        local dx = math.abs(x2 - x1)
        local dy = math.abs(y2 - y1)

        local sx = x1 < x2 and 1 or -1
        local sy = y1 < y2 and 1 or -1

        local err = dx - dy

        while true do

            if x1 >= 1 and x1 <= pixelWidth
                and y1 >= 1 and y1 <= pixelHeight then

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
    -- GENERATE PRODUCTION AND CONSUMPTION POINTS
    --------------------------------------------------

    local productionPoints = {}
    local consumptionPoints = {}

    for x = 1, pixelWidth do

        local index = math.floor(
            ((x - 1) / (pixelWidth - 1))
            * (GRAPH_BIN_COUNT - 1)
        ) + 1

        local bin = bins[index]

        productionPoints[x] = pixelHeight
            - math.floor(
                (bin.production / maximum)
                * (pixelHeight - 1)
            )

        consumptionPoints[x] = pixelHeight
            - math.floor(
                (bin.consumption / maximum)
                * (pixelHeight - 1)
            )
    end

    --------------------------------------------------
    -- DRAW PRODUCTION LINE
    --------------------------------------------------

    for x = 1, pixelWidth - 1 do

        drawLine(
            x,
            productionPoints[x],
            x + 1,
            productionPoints[x + 1],
            colors.green
        )
    end

    --------------------------------------------------
    -- DRAW CONSUMPTION LINE
    --------------------------------------------------

    for x = 1, pixelWidth - 1 do

        drawLine(
            x,
            consumptionPoints[x],
            x + 1,
            consumptionPoints[x + 1],
            colors.cyan
        )
    end

    --------------------------------------------------
    -- CP437 BLOCK CHARACTERS
    --------------------------------------------------

    local UPPER = string.char(223)
    local LOWER = string.char(220)
    local FULL = string.char(219)
    local EMPTY = " "

    --------------------------------------------------
    -- CONVERT TWO PIXELS INTO ONE CHARACTER
    --------------------------------------------------

    for row = 1, graphHeight do

        local text = {}
        local foreground = {}
        local background = {}

        for x = 1, pixelWidth do

            local upper = canvas[row * 2 - 1][x]
            local lower = canvas[row * 2][x]

            local character
            local fg
            local bg

            if upper == colors.black
                and lower == colors.black then

                character = EMPTY
                fg = colors.black
                bg = colors.black

            elseif upper ~= colors.black
                and lower == colors.black then

                character = UPPER
                fg = upper
                bg = colors.black

            elseif upper == colors.black
                and lower ~= colors.black then

                character = LOWER
                fg = lower
                bg = colors.black

            elseif upper == lower then

                character = FULL
                fg = upper
                bg = upper

            else

                -- Different colour in each half.
                character = UPPER
                fg = upper
                bg = lower
            end

            text[#text + 1] = character
            foreground[#foreground + 1] = colors.toBlit(fg)
            background[#background + 1] = colors.toBlit(bg)
        end

        --------------------------------------------------
        -- RENDER TO MONITOR
        --------------------------------------------------

        local textString = table.concat(text)
        local fgString = table.concat(foreground)
        local bgString = table.concat(background)

        monitor.setCursorPos(left, top + row - 1)

        monitor.blit(
            textString,
            fgString,
            bgString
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

    -- Main heading.
    writeAt(
        1,
        1,
        "BLAZE CAKE PRODUCTION MONITOR",
        colors.white
    )

    -- Legend.
    writeAt(1, 2, "P", COLOR_PRODUCTION)
    writeAt(2, 2, " Production", COLOR_TEXT)
    writeAt(16, 2, "C", COLOR_CONSUMPTION)
    writeAt(17, 2, " Consumption", COLOR_TEXT)

    local sectionHeight = math.floor((height - 2) / 3)

    for index, ingredient in ipairs(INGREDIENTS) do
        local top = 3 + (index - 1) * sectionHeight

        if top <= height then
            -- Ingredient title.
            writeAt(
                1,
                top,
                ingredient.name,
                colors.yellow
            )

            -- Short-term rolling counts.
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

            -- Two-hour rolling counts.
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
                "2h  ",
                longProduction,
                config.longTarget,
                longConsumption,
                config.longTarget
            )

            -- Graph.
            local graphTop = top + 3
            local graphHeight = sectionHeight - 5

            if graphHeight >= 2
                and graphTop + graphHeight <= height then

                drawGraph(
                    ingredient.id,
                    graphTop,
                    graphHeight,
                    now
                )
            end

            -- Graph time range.
            local timeLabelY = top + sectionHeight - 1

            if timeLabelY <= height then
                writeAt(
                    1,
                    timeLabelY,
                    "Graph: last 10 minutes",
                    colors.lightGray
                )
            end
        end
    end

    monitor.setCursorPos(1, height)
    monitor.setTextColor(colors.gray)
end

--------------------------------------------------
-- MAIN EVENT LOOP
--------------------------------------------------

local refreshTimer = os.startTimer(REFRESH_INTERVAL)
local saveTimer = os.startTimer(SAVE_INTERVAL)

local function shutdown()
    saveHistory()
    saveConfig()

    term.redirect(oldTerm)
    oldTerm.setCursorBlink(true)
end

local running = true

while running do
    local event, param = os.pullEventRaw()

    if event == "redstone" then
        -- Sensor counting happens only on redstone events.
        checkInputs()

    elseif event == "timer" then
        if param == refreshTimer then
            render()
            refreshTimer = os.startTimer(REFRESH_INTERVAL)

        elseif param == saveTimer then
            pruneHistory(currentTime())
            saveHistory()
            saveTimer = os.startTimer(SAVE_INTERVAL)
        end

    elseif event == "terminate" then
        running = false
    end
end

shutdown()
print("Blaze monitor stopped safely.")

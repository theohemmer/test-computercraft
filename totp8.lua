
--[[
    CC:Tweaked standalone TOTP authenticator

    Features:
      - Base32 secret generation and decoding
      - HMAC-SHA1 / SHA-1
      - RFC 6238 TOTP
      - UTC time using os.time("utc")
      - 30-second period
      - +/- 3 period validation
      - Replay prevention
      - Self-contained QR encoder
      - Terminal QR rendering

    QR encoder:
      - QR Model 2
      - Version 5
      - Error correction L
      - Byte mode
      - 106-byte payload maximum
]]

local bit = bit32

local PERIOD = 30
local DIGITS = 6
local SKEW = 3
local SECRET_BYTES = 20

local ISSUER = "CC-Tweaked"

--------------------------------------------------
-- General utilities
--------------------------------------------------

local function add(...)
    local sum = 0

    for i = 1, select("#", ...) do
        sum = sum + select(i, ...)
    end

    return sum % 4294967296
end

local function rol(x, n)
    return bit.lrotate(x, n)
end

local function xor(a, b)
    return bit.bxor(a, b)
end

--------------------------------------------------
-- SHA-1
--------------------------------------------------

local function sha1(message)
    local bytes = {string.byte(message, 1, #message)}
    local length = #message * 8

    bytes[#bytes + 1] = 128

    while #bytes % 64 ~= 56 do
        bytes[#bytes + 1] = 0
    end

    local hi = math.floor(length / 4294967296)
    local lo = length % 4294967296

    for i = 3, 0, -1 do
        bytes[#bytes + 1] =
            bit.band(bit.rshift(hi, i * 8), 255)
    end

    for i = 3, 0, -1 do
        bytes[#bytes + 1] =
            bit.band(bit.rshift(lo, i * 8), 255)
    end

    local h0 = 0x67452301
    local h1 = 0xEFCDAB89
    local h2 = 0x98BADCFE
    local h3 = 0x10325476
    local h4 = 0xC3D2E1F0

    for offset = 1, #bytes, 64 do
        local w = {}

        for i = 0, 15 do
            local p = offset + i * 4

            w[i] =
                bytes[p] * 16777216 +
                bytes[p + 1] * 65536 +
                bytes[p + 2] * 256 +
                bytes[p + 3]
        end

        for i = 16, 79 do
            w[i] = rol(
                xor(
                    xor(w[i - 3], w[i - 8]),
                    xor(w[i - 14], w[i - 16])
                ),
                1
            )
        end

        local a, b, c, d, e = h0, h1, h2, h3, h4

        for i = 0, 79 do
            local f, k

            if i < 20 then
                f = bit.bor(
                    bit.band(b, c),
                    bit.band(bit.bnot(b), d)
                )
                k = 0x5A827999

            elseif i < 40 then
                f = xor(xor(b, c), d)
                k = 0x6ED9EBA1

            elseif i < 60 then
                f = bit.bor(
                    bit.band(b, c),
                    bit.band(b, d),
                    bit.band(c, d)
                )
                k = 0x8F1BBCDC

            else
                f = xor(xor(b, c), d)
                k = 0xCA62C1D6
            end

            local temp = add(rol(a, 5), f, e, k, w[i])

            e = d
            d = c
            c = rol(b, 30)
            b = a
            a = temp
        end

        h0 = add(h0, a)
        h1 = add(h1, b)
        h2 = add(h2, c)
        h3 = add(h3, d)
        h4 = add(h4, e)
    end

    local output = {}

    for _, h in ipairs({h0, h1, h2, h3, h4}) do
        output[#output + 1] = string.char(
            bit.band(bit.rshift(h, 24), 255),
            bit.band(bit.rshift(h, 16), 255),
            bit.band(bit.rshift(h, 8), 255),
            bit.band(h, 255)
        )
    end

    return table.concat(output)
end

--------------------------------------------------
-- HMAC-SHA1
--------------------------------------------------

local function hmacSha1(key, message)
    if #key > 64 then
        key = sha1(key)
    end

    key = key .. string.rep("\0", 64 - #key)

    local inner = {}
    local outer = {}

    for i = 1, 64 do
        local b = string.byte(key, i)

        inner[i] = string.char(xor(b, 0x36))
        outer[i] = string.char(xor(b, 0x5C))
    end

    return sha1(
        table.concat(outer) ..
        sha1(table.concat(inner) .. message)
    )
end

--------------------------------------------------
-- Base32
--------------------------------------------------

local BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

local function base32Encode(input)
    local output = {}
    local buffer = 0
    local bits = 0

    for i = 1, #input do
        buffer = buffer * 256 + input:byte(i)
        bits = bits + 8

        while bits >= 5 do
            bits = bits - 5

            local index = math.floor(buffer / (2 ^ bits)) % 32

            output[#output + 1] =
                BASE32:sub(index + 1, index + 1)

            buffer = buffer % (2 ^ bits)
        end
    end

    if bits > 0 then
        local index = (buffer * (2 ^ (5 - bits))) % 32

        output[#output + 1] =
            BASE32:sub(index + 1, index + 1)
    end

    return table.concat(output)
end

local function base32Decode(input)
    input = input:upper():gsub("[=%s%-]", "")

    local output = {}
    local buffer = 0
    local bits = 0

    for i = 1, #input do
        local value = BASE32:find(input:sub(i, i), 1, true)

        assert(value, "Invalid Base32 character")

        buffer = buffer * 32 + value - 1
        bits = bits + 5

        if bits >= 8 then
            bits = bits - 8

            local byte = math.floor(buffer / (2 ^ bits))

            output[#output + 1] = string.char(byte % 256)
            buffer = buffer % (2 ^ bits)
        end
    end

    return table.concat(output)
end

--------------------------------------------------
-- Secret generation
--------------------------------------------------

local function generateSecret()
    -- WARNING:
    -- math.random is NOT a cryptographically secure RNG.
    -- Replace this function with a secure provisioned secret
    -- before using this program for real authentication.

    local seed =
        os.epoch("utc") +
        os.getComputerID() * 7919 +
        math.floor(os.clock() * 100000)

    math.randomseed(seed)

    -- Warm up the PRNG.
    for i = 1, 20 do
        math.random()
    end

    local bytes = {}

    for i = 1, SECRET_BYTES do
        bytes[i] = string.char(math.random(0, 255))
    end

    return table.concat(bytes)
end

--------------------------------------------------
-- UTC time
--------------------------------------------------

local function getUnixTime()
    -- os.time("utc") returns fractional UTC hours.
    -- os.day("utc") returns days since 1970-01-01.

    return
        os.day("utc") * 86400 +
        os.time("utc") * 3600
end

--------------------------------------------------
-- TOTP
--------------------------------------------------

local function counterToBytes(counter)
    local high = math.floor(counter / 4294967296)
    local low = counter % 4294967296

    return string.char(
        bit.band(bit.rshift(high, 24), 255),
        bit.band(bit.rshift(high, 16), 255),
        bit.band(bit.rshift(high, 8), 255),
        bit.band(high, 255),

        bit.band(bit.rshift(low, 24), 255),
        bit.band(bit.rshift(low, 16), 255),
        bit.band(bit.rshift(low, 8), 255),
        bit.band(low, 255)
    )
end

local function generateTOTP(secret, timestamp)
    local counter = math.floor(timestamp / PERIOD)

    local hash = hmacSha1(
        secret,
        counterToBytes(counter)
    )

    local offset = bit.band(hash:byte(20), 15)

    local binary =
        hash:byte(offset + 1) * 16777216 +
        hash:byte(offset + 2) * 65536 +
        hash:byte(offset + 3) * 256 +
        hash:byte(offset + 4)

    binary = bit.band(binary, 0x7FFFFFFF)

    local code = binary % (10 ^ DIGITS)

    return string.format("%06d", code)
end

--------------------------------------------------
-- TOTP validation
--------------------------------------------------

local lastAcceptedCounter = -1

local function validateTOTP(secret, input)
    input = input:gsub("[%s%-]", "")

    if not input:match("^%d%d%d%d%d%d$") then
        return false, nil
    end

    local currentCounter =
        math.floor(getUnixTime() / PERIOD)

    for offset = -SKEW, SKEW do
        local candidateCounter = currentCounter + offset

        if candidateCounter >= 0 then
            local expected = generateTOTP(
                secret,
                candidateCounter * PERIOD
            )

            if input == expected then
                -- Prevent accepting the same time counter twice.
                if candidateCounter <= lastAcceptedCounter then
                    return false, "Code already used"
                end

                lastAcceptedCounter = candidateCounter

                return true, candidateCounter
            end
        end
    end

    return false, "Invalid code"
end

--------------------------------------------------
-- QR CODE ENCODER
--
-- QR Model 2, version 5, error correction L.
--
-- Version 5-L:
-- 37 x 37 modules
-- 108 data codewords
-- 26 error correction codewords
-- Maximum byte payload: 106 bytes
--------------------------------------------------

local QR_VERSION = 5
local QR_SIZE = 37
local QR_DATA_WORDS = 108
local QR_EC_WORDS = 26

local function gfMultiply(x, y)
    local z = 0

    for i = 1, 8 do
        if bit.band(y, 1) ~= 0 then
            z = xor(z, x)
        end

        local carry = bit.band(x, 128) ~= 0

        x = bit.band(bit.lshift(x, 1), 255)

        if carry then
            x = xor(x, 0x1D)
        end

        y = bit.rshift(y, 1)
    end

    return z
end

local function rsGenerator(degree)
    local polynomial = {1}
    local root = 1

    for i = 0, degree - 1 do
        local nextPolynomial = {}

        for j = 1, #polynomial + 1 do
            nextPolynomial[j] = 0
        end

        for j = 1, #polynomial do
            nextPolynomial[j] = xor(
                nextPolynomial[j],
                polynomial[j]
            )

            nextPolynomial[j + 1] = xor(
                nextPolynomial[j + 1],
                gfMultiply(polynomial[j], root)
            )
        end

        polynomial = nextPolynomial
        root = gfMultiply(root, 2)
    end

    return polynomial
end

local function rsEncode(data, degree)
    local generator = rsGenerator(degree)
    local result = {}

    for i = 1, #data do
        result[i] = data[i]
    end

    for i = 1, degree do
        result[#data + i] = 0
    end

    for i = 1, #data do
        local factor = result[i]

        if factor ~= 0 then
            for j = 1, #generator do
                result[i + j - 1] = xor(
                    result[i + j - 1],
                    gfMultiply(generator[j], factor)
                )
            end
        end
    end

    local ecc = {}

    for i = 1, degree do
        ecc[i] = result[#data + i]
    end

    return ecc
end

--------------------------------------------------
-- QR bit stream
--------------------------------------------------

local function appendBits(bits, value, count)
    for i = count - 1, 0, -1 do
        bits[#bits + 1] =
            bit.band(bit.rshift(value, i), 1)
    end
end

local function createQRData(text)
    assert(
        #text <= 106,
        "QR payload exceeds version 5-L capacity"
    )

    local bits = {}

    -- Byte mode.
    appendBits(bits, 4, 4)

    -- Version 1-9 byte count uses 8 bits.
    appendBits(bits, #text, 8)

    for i = 1, #text do
        appendBits(bits, text:byte(i), 8)
    end

    -- Terminator.
    for i = 1, math.min(4, QR_DATA_WORDS * 8 - #bits) do
        bits[#bits + 1] = 0
    end

    -- Align to a byte boundary.
    while #bits % 8 ~= 0 do
        bits[#bits + 1] = 0
    end

    local data = {}

    for i = 1, #bits, 8 do
        local value = 0

        for j = 0, 7 do
            value = value * 2 + bits[i + j]
        end

        data[#data + 1] = value
    end

    -- Pad bytes.
    local pad = 0

    while #data < QR_DATA_WORDS do
        data[#data + 1] = pad == 0 and 236 or 17
        pad = 1 - pad
    end

    return data
end

--------------------------------------------------
-- QR matrix helpers
--------------------------------------------------

local function newMatrix()
    local matrix = {}
    local reserved = {}

    for y = 1, QR_SIZE do
        matrix[y] = {}
        reserved[y] = {}

        for x = 1, QR_SIZE do
            matrix[y][x] = false
            reserved[y][x] = false
        end
    end

    return matrix, reserved
end

local function setModule(matrix, reserved, x, y, value)
    if x < 0 or y < 0 or x >= QR_SIZE or y >= QR_SIZE then
        return
    end

    matrix[y + 1][x + 1] = value
    reserved[y + 1][x + 1] = true
end

--------------------------------------------------
-- Finder patterns
--------------------------------------------------

local function drawFinder(matrix, reserved, cx, cy)
    for dy = -1, 7 do
        for dx = -1, 7 do
            local x = cx + dx
            local y = cy + dy

            if x >= 0 and y >= 0 and
                x < QR_SIZE and y < QR_SIZE then

                local dark = false

                if dx >= 0 and dx <= 6 and
                    dy >= 0 and dy <= 6 then

                    local distance = math.max(
                        math.abs(dx - 3),
                        math.abs(dy - 3)
                    )

                    dark = distance == 3 or distance <= 1
                end

                setModule(matrix, reserved, x, y, dark)
            end
        end
    end
end

--------------------------------------------------
-- Alignment pattern
--------------------------------------------------

local function drawAlignment(matrix, reserved, cx, cy)
    for dy = -2, 2 do
        for dx = -2, 2 do
            local distance = math.max(
                math.abs(dx),
                math.abs(dy)
            )

            setModule(
                matrix,
                reserved,
                cx + dx,
                cy + dy,
                distance ~= 1
            )
        end
    end
end

--------------------------------------------------
-- Format information
--------------------------------------------------

local function drawFormat(matrix, reserved, mask)
    -- Error correction L = binary 01.
    local data = bit.bor(bit.lshift(1, 3), mask)

    local remainder = data

    for i = 1, 10 do
        remainder = bit.lshift(remainder, 1)

        if bit.band(remainder, 0x400) ~= 0 then
            remainder = xor(remainder, 0x537)
        end
    end

    local format = xor(
        bit.bor(bit.lshift(data, 10), remainder),
        0x5412
    )

    for i = 0, 14 do
        local value = bit.band(bit.rshift(format, i), 1) ~= 0

        -- First copy.
        local x1, y1

        if i <= 5 then
            x1, y1 = 8, i
        elseif i == 6 then
            x1, y1 = 8, 7
        elseif i == 7 then
            x1, y1 = 8, 8
        elseif i == 8 then
            x1, y1 = 7, 8
        else
            x1, y1 = 14 - i, 8
        end

        setModule(matrix, reserved, x1, y1, value)

        -- Second copy.
        local x2, y2

        if i <= 7 then
            x2, y2 = QR_SIZE - 1 - i, 8
        else
            x2, y2 = 8, QR_SIZE - 15 + i
        end

        setModule(matrix, reserved, x2, y2, value)
    end

    -- Fixed dark module.
    setModule(
        matrix,
        reserved,
        8,
        QR_SIZE - 8,
        true
    )
end

--------------------------------------------------
-- Create function patterns
--------------------------------------------------

local function createFunctionPatterns(matrix, reserved, mask)
    drawFinder(matrix, reserved, 0, 0)
    drawFinder(matrix, reserved, QR_SIZE - 7, 0)
    drawFinder(matrix, reserved, 0, QR_SIZE - 7)

    for i = 8, QR_SIZE - 9 do
        setModule(matrix, reserved, i, 6, i % 2 == 0)
        setModule(matrix, reserved, 6, i, i % 2 == 0)
    end

    -- Version 5 has only one non-overlapping alignment pattern.
    drawAlignment(matrix, reserved, 30, 30)

    drawFormat(matrix, reserved, mask)
end

--------------------------------------------------
-- Data placement
--------------------------------------------------

local function placeData(matrix, reserved, codewords)
    local bits = {}

    for i = 1, #codewords do
        appendBits(bits, codewords[i], 8)
    end

    local bitIndex = 1
    local upward = true
    local x = QR_SIZE - 1

    while x >= 1 do
        if x == 6 then
            x = x - 1
        end

        for step = 0, QR_SIZE - 1 do
            local y

            if upward then
                y = QR_SIZE - 1 - step
            else
                y = step
            end

            for dx = 0, 1 do
                local xx = x - dx

                if not reserved[y + 1][xx + 1] then
                    local value = bits[bitIndex] == 1

                    -- Mask pattern 0.
                    if (xx + y) % 2 == 0 then
                        value = not value
                    end

                    matrix[y + 1][xx + 1] = value
                    bitIndex = bitIndex + 1
                end
            end
        end

        upward = not upward
        x = x - 2
    end
end

--------------------------------------------------
-- Complete QR encoder
--------------------------------------------------

local function generateQR(text)
    local data = createQRData(text)
    local ecc = rsEncode(data, QR_EC_WORDS)

    assert(#data == 108, "Incorrect QR data block size")
    assert(#ecc == 26, "Incorrect QR error correction size")

    local codewords = {}

    for i = 1, #data do
        codewords[#codewords + 1] = data[i]
    end

    for i = 1, #ecc do
        codewords[#codewords + 1] = ecc[i]
    end

    assert(#codewords == 134, "Incorrect QR codeword count")

    local matrix, reserved = newMatrix()

    -- Mask 0.
    createFunctionPatterns(matrix, reserved, 0)

    placeData(matrix, reserved, codewords)

    assert(#matrix == 37, "Invalid QR height")

    for y = 1, #matrix do
        assert(#matrix[y] == 37, "Invalid QR width")
    end
    
    return matrix
end

--------------------------------------------------
-- QR terminal renderer
--
-- Uses two terminal rows per QR row to keep
-- the modules approximately square.
--
-- Requires a terminal width of 45 characters.
--------------------------------------------------


local function renderQR(matrix)
    local oldFG = term.getTextColor()
    local oldBG = term.getBackgroundColor()

    local size = #matrix
    local quiet = 4
    local total = size + quiet * 2

    local width, height = term.getSize()

    -- Terminal cells are approximately 6x9 pixels.
    -- 3 columns x 2 rows gives square QR modules.
    -- Fall back to 2 columns x 1 row if necessary.
    local cellW, cellH

    if width >= total * 3 and height >= total * 2 then
        cellW, cellH = 3, 2
    elseif width >= total * 2 and height >= total then
        cellW, cellH = 2, 1
    else
        error(
            "Monitor too small. Need at least "
            .. (total * 2) .. "x" .. total
            .. " terminal cells."
        )
    end

    local drawWidth = total * cellW
    local drawHeight = total * cellH

    local left = math.floor((width - drawWidth) / 2) + 1
    local top = math.floor((height - drawHeight) / 2) + 1

    -- White background and white foreground.
    term.setBackgroundColor(colors.white)
    term.setTextColor(colors.white)
    term.clear()

    for y = -quiet, size + quiet - 1 do
        local fg = {}
        local bg = {}

        for x = -quiet, size + quiet - 1 do
            local dark = false

            if x >= 0 and x < size
                and y >= 0 and y < size then
                dark = matrix[y + 1][x + 1]
            end

            local color = dark and "0" or "f"

            -- Expand each module horizontally.
            for i = 1, cellW do
                fg[#fg + 1] = color
                bg[#bg + 1] = color
            end
        end

        local text = string.rep(" ", drawWidth)
        local foreground = table.concat(fg)
        local background = table.concat(bg)

        assert(
            #text == #foreground
            and #foreground == #background,
            "QR render dimensions mismatch"
        )

        -- Expand each module vertically.
        for dy = 0, cellH - 1 do
            term.setCursorPos(
                left,
                top + (y + quiet) * cellH + dy
            )

            term.blit(text, foreground, background)
        end
    end

    term.setTextColor(oldFG)
    term.setBackgroundColor(oldBG)

    return top + drawHeight
end


--------------------------------------------------
-- Provisioning URI
--------------------------------------------------

local function createProvisioningURI(secret)
    local encodedSecret = base32Encode(secret)

    -- SHA1, 6 digits and 30 seconds are
    -- the defaults used by authenticator apps.
    return "otpauth://totp/CC?secret="
        .. encodedSecret
        .. "&issuer=CC"
end

--------------------------------------------------
-- Main interface
--------------------------------------------------

local function clearScreen()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
end

local function waitForKey()
    os.pullEvent("key")
end

local function main()
    clearScreen()

      -- Find monitor on the right
    local monitor = peripheral.find("monitor")
    
    monitor.setTextScale(0.5)
    
    -- Redirect terminal output to monitor
    local oldTerm = term.current()
  
  -- Display on monitor
    term.redirect(monitor)

    print("================================")
    print("       TOTP AUTHENTICATOR")
    print("================================")
    print()
    print("Generating new secret...")

    local secret = generateSecret()
    local encodedSecret = base32Encode(secret)

    local uri = createProvisioningURI(secret)

    print()
    print("Secret generated.")
    print("Base32: " .. encodedSecret)
    print()

    print("Generating QR code...")

    local matrix = generateQR(uri)

    clearScreen()

    print("Scan with Google Authenticator,")
    print("Aegis, or another TOTP app.")
    print()

    local nextRow = renderQR(matrix)
    
    term.setCursorPos(1, nextRow + 1)
    
    print("Press any key when provisioned.")
    waitForKey()
  
    -- Restore computer terminal for input
    term.redirect(oldTerm)
    
    local input = read()
    waitForKey()

    while true do
        clearScreen()

        local timestamp = getUnixTime()
        local remaining =
            PERIOD - (timestamp % PERIOD)

        print("================================")
        print("       TOTP AUTHENTICATOR")
        print("================================")
        print()

        print("UTC: " .. os.date("!%Y-%m-%d %H:%M:%S"))
        print("Remaining: " .. math.floor(remaining) .. "s")
        print()

        print("Enter your 6-digit code:")
        write("> ")

        local input = read()

        local valid, result = validateTOTP(secret, input)

        print()

        if valid then
            print("================================")
            print("          ACCESS GRANTED")
            print("================================")

            print()
            print("Matched counter: " .. result)

            return true
        else
            print("================================")
            print("          ACCESS DENIED")
            print("================================")

            print()
            print(result or "Invalid code")

            sleep(1)
        end
    end
end

local ok, err = pcall(main)

if not ok then
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.red)
    term.clear()
    term.setCursorPos(1, 1)

    print("TOTP ERROR:")
    print(tostring(err))
end

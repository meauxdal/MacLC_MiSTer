-- A scripted IIe card in MAME's LC II, for check_lcii_startup.py.
-- DECLROM names the last 256 bytes of slot $E, or is empty for a card with no
-- declaration ROM. The registers answer as far as Startup's diagnostic, which
-- needs a running 65C02.
local run = os.getenv('RUN')
local rom
if (os.getenv('DECLROM') or '') ~= '' then
    local f = assert(io.open(os.getenv('DECLROM'), 'rb'))
    rom = f:read('a')
    f:close()
end
local frames, index, control, count = 0, 0, 0, 0
local memory, taps = {}, {}
local stopped, finished = false, false

local function address(lane)
    return (((control >> 3) & 1) << 17) | (lane << 16) | index
end

local function access(write, offset, width, value)
    if offset == 0x10 and width == 16 then
        if write then
            memory[address(0)], memory[address(1)] = value >> 8, value & 0xff
        else
            value = ((memory[address(0)] or 0) << 8) | (memory[address(1)] or 0)
        end
        index = (index + 1) & 0xffff
    elseif (offset == 0x10 or offset == 0x11) and width == 8 then
        local at = address(offset - 0x10)
        if write then memory[at] = value else value = memory[at] or 0 end
        index = (index + 1) & 0xffff
    elseif offset == 0x1c and width == 16 then
        if write then index = value else value = index end
    elseif offset == 0x0d and width == 8 then
        if write then control = value else value = control end
    elseif not write and ((offset == 8 and width == 8) or (offset == 4 and width == 16)) then
        value = 0
    elseif not write and offset == 1 and width == 8 then
        print(string.format('DIAGNOSTIC transactions=%d index=%04x', count, index))
        stopped = true
        return 0
    elseif not (write and ((width == 8 and (offset == 0x0c or offset == 0x20 or offset == 0x21))
        or (width == 16 and offset == 0x20))) then
        print(string.format('UNMODELED write=%s offset=%02x width=%d', tostring(write), offset, width))
        stopped = true
        return 0
    end
    count = count + 1
    return value
end

local function transfer(base, write, offset, data, mask)
    if stopped then return data end
    local first, length = nil, 0
    for lane = 0, 3 do
        if ((mask >> ((3 - lane) * 8)) & 0xff) ~= 0 then
            first = first or lane
            length = length + 1
        end
    end
    local shift = (4 - first - length) * 8
    local value = (data >> shift) & ((1 << (length * 8)) - 1)
    local result = access(write, offset - base + first, length * 8, value)
    return (data & ~mask) | ((result << shift) & mask)
end

local function both(address_, condition, action)
    -- ROM code runs at $00Axxxxx or $40Axxxxx, depending on the MMU mode.
    for _, high in ipairs({0, 0x40000000}) do
        manager.machine.devices[':maincpu'].debug:bpset(high | address_, condition, action)
    end
end

local function at(where, action)
    return 'bpset ' .. where .. ',1,{' .. action .. '; g}'
end

emu.register_frame_done(function()
    frames = frames + 1
    local machine = manager.machine
    local cpu = machine.devices[':maincpu']
    local space = cpu.spaces['program']
    if frames == 1 then
        -- The V8 decodes only A31 and A23-A0, so $FE000000 is $80000000 here.
        for _, base in ipairs({0x80000000, 0x80e00000, 0x00e00000}) do
            taps[#taps + 1] = space:install_read_tap(base, base + 0x23, 'read', function(o, d, m)
                return transfer(base, false, o, d, m)
            end)
            taps[#taps + 1] = space:install_write_tap(base, base + 0x23, 'write', function(o, d, m)
                return transfer(base, true, o, d, m)
            end)
        end
        if rom then
            taps[#taps + 1] = space:install_read_tap(0x80ffff00, 0x80ffffff, 'rom', function(o, d, m)
                return (d & ~m) | (string.unpack('>I4', rom, o - 0x80ffff00 + 1) & m)
            end)
        end
        machine.debugger:command('focus :maincpu')
        machine.debugger.visible_cpu = cpu
        both(0xa4bd2e, '1', 'printf "BOOT slot=00"; g')
        both(0xa4bd4a, '1', 'printf "BOOT slot=%02X",b@(a0+31); g')
    end
    if frames == 1500 then
        -- Startup 2.2.2d1's search for the card, from its Slot Manager call.
        both(space:read_u32(0x5b8) & 0xffffff, '(d0 & ffff)==15 && a0==a6-42 && w@(d@(a6+4)+218)==a06e',
            'temp1=d@(a6+4)-780; temp2=a5; printf "STARTUP machine=%02X",w@(a5-13be); '
            .. at('temp1+99a', 'printf "STARTUP slot=%02X",b@(a0+31)') .. '; '
            .. at('temp1+790', 'printf "STARTUP message=%d",d1') .. '; '
            .. at('temp1+7dc', 'printf "STARTUP base=%08X",d@(temp2-11e2)') .. '; g')
    end
    if (stopped or frames == 3200) and not finished then
        finished = true
        for _, line in ipairs(machine.debugger.consolelog) do print(line) end
        for _, screen in pairs(machine.screens) do screen:snapshot('end.png') end
        machine:exit()
    end
end)

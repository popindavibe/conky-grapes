-- Theme for a dark or almost black background (Linux Mint sele_ring).
-- Apply it with ./configure.py --theme dark, or copy the lines into settings.lua.
return {
    rings = 0x92b662,      -- mint green
    title = 0x92b662,
    text = 0xefefef,
    ring_bg = 0xffffff,    -- white, 30 % opaque: empty ring parts stay visible on black
    ring_bg_alpha = 0.3,
}

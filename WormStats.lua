-- Worm Stats :: core
-- A single configurable line of character stats, chosen and ordered per
-- character.
--
--   /ws                    open or close the options window
--   /ws config             same
--   /ws lock | unlock      lock the line in place, or unlock it to drag
--   /ws scale <n>          scale the line (0.5 to 3)
--   /ws font <n>           font size (8 to 40)
--   /ws reset              restore this character's defaults

local ADDON_NAME = ...

WormStats = WormStats or {}
local WS = WormStats

---------------------------------------------------------------------------
-- Tunables
---------------------------------------------------------------------------

local RENDER_DELAY = 0.1   -- seconds to coalesce a burst of events into one redraw
local LOCKED_RETRY = 2     -- seconds between redraws while any stat is restricted

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

function WS.Print(msg)
    print("|cffc77b4aWorm Stats|r: " .. msg)
end
local Print = WS.Print

-- In restricted content (combat, on Forever) the client hands addons "secret"
-- numbers: holding one is fine, but Lua arithmetic, comparison and
-- string.format on it throw. A FontString's own formatter runs in the client
-- and accepts them, so secret stats can still be displayed (FormatSecret).
-- Stats that need math show their last clean value instead, or LOCKED if
-- there is none.
local LOCKED = "|cff808080--|r"

-- Set by the helpers below while a getter runs, and read by Render: nil when
-- the value was clean, "restricted" when it's secret or remembered from before
-- the restriction, "locked" when nothing could be shown.
local status

local function Locked()
    status = "locked"
    return LOCKED
end

local function Secret(...)
    if not issecretvalue then return false end
    for i = 1, select("#", ...) do
        if issecretvalue((select(i, ...))) then return true end
    end
    return false
end

-- Hidden scratch region for FormatSecret. Never shown or measured.
local scratchFrame = CreateFrame("Frame")
scratchFrame:Hide()
local scratch = scratchFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")

local function ClearScratch()
    if scratch.ClearText then return pcall(scratch.ClearText, scratch) end
    return pcall(scratch.SetText, scratch, "")
end

-- Formats a secret number for display. The result is secret too: it may only
-- be concatenated and handed to SetText, never compared or inspected.
local function FormatSecret(fmt, v, suffix)
    if scratch then
        local ok, text = false, nil
        if ClearScratch() and pcall(scratch.SetFormattedText, scratch, fmt, v) then
            ok, text = pcall(scratch.GetText, scratch)
        end
        if ClearScratch() and ok and type(text) == "string" then
            status = "restricted"
            return text
        end
        scratch = nil   -- don't reuse a region left in an unknown state
    end
    -- Fallback: Blizzard's whole-number formatter also accepts secrets.
    if C_StringUtil and C_StringUtil.RoundToNearestString then
        local ok, text = pcall(C_StringUtil.RoundToNearestString, v)
        if ok and type(text) == "string" then
            status = "restricted"
            return text .. suffix
        end
    end
    return Locked()
end

local function Pct(v)
    if not v then return nil end
    if Secret(v) then return FormatSecret("%.1f%%", v, "%") end
    return string.format("%.1f%%", v)   -- one decimal, like the character sheet
end

local function Int(v)
    if not v then return nil end
    if Secret(v) then return FormatSecret("%.0f", v, "") end
    return string.format("%d", math.floor(v + 0.5))
end

-- Last clean text for stats built with math the client won't do on secret
-- values (sums, products). They show it until the restriction lifts.
local lastClean = {}

local function Remember(key, text)
    lastClean[key] = text
    return text
end

local function Recall(key)
    if lastClean[key] then
        status = "restricted"
        return lastClean[key]
    end
    return Locked()
end

-- Spell schools: 2 holy, 3 fire, 4 nature, 5 frost, 6 shadow, 7 arcane
local SCHOOLS = { 2, 3, 4, 5, 6, 7 }

-- Best value across schools. Secret values can't be compared, so the winning
-- school is remembered from the last clean read and its live value used while
-- restricted. The second return is true when no winner is known yet.
local bestSchool = {}

local function BestOverSchools(fn, key)
    if not fn then return nil end
    local values, restricted = {}, false
    for _, s in ipairs(SCHOOLS) do
        values[s] = fn(s)
        if Secret(values[s]) then restricted = true end
    end
    if restricted then
        local s = bestSchool[key]
        if not s then return nil, true end
        return values[s]
    end
    local best, bestS
    for _, s in ipairs(SCHOOLS) do
        local v = values[s]
        if v and (not best or v > best) then best, bestS = v, s end
    end
    bestSchool[key] = bestS
    return best
end

-- Hit as the character sheet shows it: talents and buffs (the modifier) plus
-- hit rating from gear. Either part can be missing on a given client.
local function HitTotal(modFn, rating, key)
    local mod = modFn and modFn()
    local bonus = GetCombatRatingBonus and rating and GetCombatRatingBonus(rating)
    if Secret(mod, bonus) then return Recall(key) end
    if not mod and not bonus then return nil end
    return Remember(key, Pct((mod or 0) + (bonus or 0)))
end

-- Returns the count, or LOCKED while the client is hiding auras. Unlike stats,
-- the aura API doesn't hand back a secret value; it refuses outright.
local function CountBuffs()
    if C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() then
        return Locked()
    end
    local n = 0
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for i = 1, 255 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
            if not ok then
                if tostring(aura):find("secret") then return Locked() end
                error(aura, 0)
            end
            if not aura then break end
            n = i
        end
    elseif UnitBuff then
        for i = 1, 255 do
            if not UnitBuff("player", i) then break end
            n = i
        end
    end
    return n
end

---------------------------------------------------------------------------
-- Stat registry. Each getter returns display text; errors show as "?".
---------------------------------------------------------------------------

WS.STATS = {
    buffs = { label = "BUFFS", name = "Buff count", get = function() return tostring(CountBuffs()) end },   -- LOCKED passes through tostring

    spellhit = { label = "HIT", name = "Spell hit", get = function()
        return HitTotal(GetSpellHitModifier, CR_HIT_SPELL, "spellhit")
    end },

    meleehit = { label = "HIT", name = "Melee hit", get = function()
        return HitTotal(GetHitModifier, CR_HIT_MELEE, "meleehit")
    end },

    spellcrit = { label = "CRIT", name = "Spell crit (best school)", get = function()
        local v, unknown = BestOverSchools(GetSpellCritChance, "spellcrit")
        if unknown then return Locked() end
        return Pct(v)
    end },

    meleecrit = { label = "CRIT", name = "Melee crit", get = function()
        return GetCritChance and Pct(GetCritChance())
    end },

    sp = { label = "SP", name = "Spell power (best school)", get = function()
        local v, unknown = BestOverSchools(GetSpellBonusDamage, "sp")
        if unknown then return Locked() end
        return Int(v)
    end },

    shadow = { label = "SHADOW", name = "Shadow spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(6))
    end },

    fire = { label = "FIRE", name = "Fire spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(3))
    end },

    frost = { label = "FROST", name = "Frost spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(5))
    end },

    holy = { label = "HOLY", name = "Holy spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(2))
    end },

    nature = { label = "NATURE", name = "Nature spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(4))
    end },

    arcane = { label = "ARCANE", name = "Arcane spell power", get = function()
        return GetSpellBonusDamage and Int(GetSpellBonusDamage(7))
    end },

    haste = { label = "HASTE", name = "Haste", get = function()
        -- GetHaste() reads 0 on Forever; the character sheet uses spell haste.
        if UnitSpellHaste then return Pct(UnitSpellHaste("player")) end
        return GetHaste and Pct(GetHaste())
    end },

    mp5 = { label = "MP5", name = "Mana regen while casting (per 5s)", get = function()
        if not GetManaRegen then return nil end
        local _, casting = GetManaRegen()
        if Secret(casting) then return Recall("mp5") end
        return casting and Remember("mp5", Int(casting * 5))
    end },

    ap = { label = "AP", name = "Melee attack power", get = function()
        local base, pos, neg = UnitAttackPower("player")
        if Secret(base, pos, neg) then return Recall("ap") end
        return Remember("ap", Int(base + pos + neg))
    end },

    dmg = { label = "DMG", name = "Physical damage modifier", get = function()
        local mult = select(7, UnitDamage("player"))
        if Secret(mult) then return Recall("dmg") end
        return mult and Remember("dmg", Pct(mult * 100))
    end },

    int = { label = "INT", name = "Intellect", get = function() return Int(select(2, UnitStat("player", 4))) end },
    spi = { label = "SPI", name = "Spirit", get = function() return Int(select(2, UnitStat("player", 5))) end },
    sta = { label = "STA", name = "Stamina", get = function() return Int(select(2, UnitStat("player", 3))) end },

    heal = { label = "HEAL", name = "Healing power", get = function()
        return GetSpellBonusHealing and Int(GetSpellBonusHealing())
    end },

    rap = { label = "RAP", name = "Ranged attack power", get = function()
        local base, pos, neg = UnitRangedAttackPower("player")
        if Secret(base, pos, neg) then return Recall("rap") end
        return Remember("rap", Int(base + pos + neg))
    end },

    rangedcrit = { label = "RCRIT", name = "Ranged crit", get = function()
        return GetRangedCritChance and Pct(GetRangedCritChance())
    end },

    armor = { label = "ARMOR", name = "Armor", get = function() return Int(select(2, UnitArmor("player"))) end },

    dodge = { label = "DODGE", name = "Dodge", get = function() return GetDodgeChance and Pct(GetDodgeChance()) end },
    parry = { label = "PARRY", name = "Parry", get = function() return GetParryChance and Pct(GetParryChance()) end },
    block = { label = "BLOCK", name = "Block", get = function() return GetBlockChance and Pct(GetBlockChance()) end },

    str = { label = "STR", name = "Strength", get = function() return Int(select(2, UnitStat("player", 1))) end },
    agi = { label = "AGI", name = "Agility", get = function() return Int(select(2, UnitStat("player", 2))) end },
}
local STATS = WS.STATS

-- Registry order = order new stats get appended in for existing characters.
WS.ALL_KEYS = { "buffs", "spellhit", "spellcrit", "sp", "shadow", "fire", "haste", "mp5",
                "meleehit", "meleecrit", "ap", "dmg", "int", "spi", "sta",
                "heal", "rap", "rangedcrit", "armor", "dodge", "parry", "block", "str", "agi",
                "frost", "holy", "nature", "arcane" }

WS.DEFAULT_ENABLED = { buffs = true, spellhit = true, spellcrit = true, sp = true, haste = true }

---------------------------------------------------------------------------
-- Saved variables
---------------------------------------------------------------------------

function WS.InitDB(reset)
    if reset or type(WormStatsCharDB) ~= "table" then WormStatsCharDB = {} end
    local db = WormStatsCharDB

    db.order    = db.order or {}
    db.enabled  = db.enabled or CopyTable(WS.DEFAULT_ENABLED)
    db.point    = db.point or { "BOTTOM", "BOTTOM", 0, 8 }
    db.scale    = db.scale or 1
    db.fontSize = db.fontSize or 16
    db.spacing  = db.spacing or "   "
    if db.locked == nil then db.locked = true end

    -- Drop unknown keys, append any stats added since this character's last save.
    local seen, clean = {}, {}
    for _, k in ipairs(db.order) do
        if STATS[k] and not seen[k] then clean[#clean + 1] = k; seen[k] = true end
    end
    for _, k in ipairs(WS.ALL_KEYS) do
        if not seen[k] then clean[#clean + 1] = k end
    end
    db.order = clean
end

---------------------------------------------------------------------------
-- Display
---------------------------------------------------------------------------

local line = CreateFrame("Frame", "WormStatsFrame", UIParent)
line:SetSize(200, 24)
line:SetMovable(true)
line:SetClampedToScreen(true)

line.bg = line:CreateTexture(nil, "BACKGROUND")
line.bg:SetAllPoints()
line.bg:SetColorTexture(0, 0.6, 1, 0.25)

line.text = line:CreateFontString(nil, "OVERLAY")
line.text:SetPoint("CENTER")
line.text:SetJustifyH("CENTER")
line.text:SetTextColor(1, 1, 1)

line:RegisterForDrag("LeftButton")
line:SetScript("OnDragStart", function(self)
    if not WormStatsCharDB.locked then self:StartMoving() end
end)
line:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    WormStatsCharDB.point = { point, relPoint, x, y }
end)

function WS.ApplyLayout()
    local db = WormStatsCharDB
    line:ClearAllPoints()
    local p = db.point
    line:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    line:SetScale(db.scale)
    line.text:SetFont(STANDARD_TEXT_FONT, db.fontSize, "OUTLINE")
    line:EnableMouse(not db.locked)
    line.bg:SetShown(not db.locked)
end

-- Report each failing stat once per session so a "?" comes with a reason.
local reported = {}

-- Stat events can't be counted on to fire when a restriction lifts, so while
-- anything is restricted, keep redrawing on a timer. That also keeps live
-- secret values current and swaps remembered ones back once math is allowed.
local retryPending = false
local function RetryRestricted()
    if retryPending then return end
    retryPending = true
    C_Timer.After(LOCKED_RETRY, function() retryPending = false; WS.Render() end)
end

function WS.Render()
    local db = WormStatsCharDB
    if not db then return end
    -- Built with plain concatenation: parts may be secret strings, which can
    -- be joined and displayed but not inspected.
    local text, restricted = nil, false
    for _, k in ipairs(db.order) do
        if db.enabled[k] then
            status = nil
            local ok, v = pcall(STATS[k].get)
            if not ok and not reported[k] then
                reported[k] = true
                Print(STATS[k].name .. " failed: " .. tostring(v))
            end
            if status then restricted = true end
            local part = STATS[k].label .. " " .. ((ok and v) or "?")
            text = text and (text .. db.spacing .. part) or part
        end
    end
    line.text:SetText(text or "")
    -- Text containing secret values measures as a secret size, so keep the
    -- last clean size until it can be measured again.
    local okW, w = pcall(line.text.GetStringWidth, line.text)
    local okH, h = pcall(line.text.GetStringHeight, line.text)
    if okW and okH and not Secret(w, h) then
        line:SetWidth(math.max(w + 16, 60))
        line:SetHeight(h + 8)
    end
    if restricted then RetryRestricted() end
end

-- Coalesce bursts of events into one redraw.
local pending = false
local function RequestRender()
    if pending then return end
    pending = true
    C_Timer.After(RENDER_DELAY, function() pending = false; WS.Render() end)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local f = CreateFrame("Frame")

-- Not every event exists on every client build; register defensively, but
-- say so when one is missing, since its stats would silently stop updating.
local function TryEvent(name, unit)
    local ok, err
    if unit then
        ok, err = pcall(f.RegisterUnitEvent, f, name, unit)
    else
        ok, err = pcall(f.RegisterEvent, f, name)
    end
    if not ok then
        Print("could not register " .. name .. ": " .. tostring(err))
    end
end

f:RegisterEvent("ADDON_LOADED")

f:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then return end
        f:UnregisterEvent("ADDON_LOADED")

        WS.InitDB()
        WS.ApplyLayout()

        TryEvent("PLAYER_ENTERING_WORLD")
        TryEvent("PLAYER_EQUIPMENT_CHANGED")
        TryEvent("PLAYER_LEVEL_UP")
        TryEvent("COMBAT_RATING_UPDATE")
        TryEvent("SPELL_POWER_CHANGED")
        TryEvent("PLAYER_DAMAGE_DONE_MODS")
        TryEvent("UNIT_AURA", "player")
        TryEvent("UNIT_STATS", "player")
        TryEvent("UNIT_ATTACK_POWER", "player")
        TryEvent("UNIT_RANGED_ATTACK_POWER", "player")
        TryEvent("UNIT_RANGEDDAMAGE", "player")
        TryEvent("UNIT_RESISTANCES", "player")
        TryEvent("UNIT_DAMAGE", "player")
        TryEvent("UNIT_ATTACK_SPEED", "player")
        TryEvent("UNIT_SPELL_HASTE", "player")
        TryEvent("UNIT_MAXPOWER", "player")
        TryEvent("PLAYER_REGEN_ENABLED")   -- redraw clean as soon as combat ends
        return
    end

    RequestRender()
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

SLASH_WORMSTATS1 = "/wormstats"
SLASH_WORMSTATS2 = "/ws"

SlashCmdList.WORMSTATS = function(input)
    local db = WormStatsCharDB
    local cmd, arg = (input or ""):match("^(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()

    if cmd == "" or cmd == "config" or cmd == "options" then
        WS.ToggleOptions()

    elseif cmd == "lock" or cmd == "unlock" then
        db.locked = (cmd == "lock")
        WS.ApplyLayout()
        WS.RefreshOptions()

    elseif cmd == "scale" and tonumber(arg) then
        db.scale = math.min(math.max(tonumber(arg), 0.5), 3)
        WS.ApplyLayout(); WS.Render()

    elseif cmd == "font" and tonumber(arg) then
        db.fontSize = math.min(math.max(math.floor(tonumber(arg)), 8), 40)
        WS.ApplyLayout(); WS.Render()

    elseif cmd == "reset" then
        WS.InitDB(true)
        WS.ApplyLayout(); WS.Render()
        WS.RefreshOptions()

    else
        Print("/ws [config | lock | unlock | scale <n> | font <n> | reset]")
    end
end

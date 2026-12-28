----------------------------------------------------------------------
-- WGAlarm (WotLK 3.3.5a / Lua 5.1)
-- Works both WITH ElvUI (/moveui + /ec options + ElvUI skinning)
-- and WITHOUT ElvUI (standalone Standard Blizzard UI + drag-to-move).
-- Syncs the Wintergrasp timer once via GetWintergraspWaitTime(),
-- remembers it across zones/relogs per realm, and fires a visual +
-- audio alarm 15 minutes before Wintergrasp starts.
----------------------------------------------------------------------

local ADDON_NAME = ...

local E = (_G.ElvUI and type(_G.ElvUI) == "table") and select(1, unpack(_G.ElvUI)) or nil
local WGA
if E then
	WGA = E:NewModule("WGAlarm", "AceEvent-3.0")
	E.WGAlarm = WGA
else
	WGA = {}
end

local DEFAULT_ALARM_MIN = 15
local BATTLE_DURATION = 1800 -- 30 minutes
local BANNER_AUTO_HIDE = 30  -- seconds

local realmKey = nil
local lastSyncCheck = 0
local tickElapsed = 0
local secondSoundDelay = nil
local bannerHideTimer = nil
local bannerPulseTime = 0
local wgActiveNow = false

-- Helpers -----------------------------------------------------------

local function GetUIParent()
	return (E and E.UIParent) or UIParent
end

local function GetFont()
	if E and E.media and E.media.normFont then return E.media.normFont end
	local probe = UIParent:CreateFontString(nil, "OVERLAY")
	if probe:SetFont("Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf", 11, "") then
		probe:Hide()
		return "Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf"
	end
	probe:Hide()
	return "Fonts\\ARIALN.TTF"
end

local function GetBorderColor()
	if E and E.media and E.media.bordercolor then
		return unpack(E.media.bordercolor)
	end
	return 0.28, 0.30, 0.36
end

local function FormatTime(sec)
	if sec < 0 then sec = 0 end
	local h = math.floor(sec / 3600)
	local m = math.floor((sec % 3600) / 60)
	local s = math.floor(sec % 60)
	if h > 0 then
		return string.format("%dh %02dm", h, m)
	else
		return string.format("%02d:%02d", m, s)
	end
end

local function Print(msg)
	if E and E.Print then
		E:Print("|cff33ccff[WGAlarm]|r " .. tostring(msg))
	else
		DEFAULT_CHAT_FRAME:AddMessage("|cff33ccff[WGAlarm]|r " .. tostring(msg))
	end
end

local function GetRealmDB()
	if not WGAlarmDB then WGAlarmDB = {} end
	if not WGAlarmDB.realms then WGAlarmDB.realms = {} end
	if WGAlarmDB.alarmMinutes == nil then WGAlarmDB.alarmMinutes = DEFAULT_ALARM_MIN end
	if WGAlarmDB.showPill == nil then WGAlarmDB.showPill = true end
	if WGAlarmDB.locked == nil then WGAlarmDB.locked = false end
	if WGAlarmDB.autoQueue == nil then WGAlarmDB.autoQueue = true end

	realmKey = realmKey or GetRealmName() or "Default"
	if not WGAlarmDB.realms[realmKey] then
		WGAlarmDB.realms[realmKey] = {
			nextWG = 0,
			alarmedFor = 0,
		}
	end
	return WGAlarmDB.realms[realmKey]
end

-- Silently check Northrend map landmark (without opening WorldMapFrame)
local function CheckWintergraspLandmark()
	if WorldMapFrame and WorldMapFrame:IsShown() then
		return nil
	end
	local prevCont = GetCurrentMapContinent()
	local prevZone = GetCurrentMapZone()
	local prevLevel = GetCurrentMapDungeonLevel and GetCurrentMapDungeonLevel() or 0

	SetMapZoom(4) -- Northrend
	local texIdx = nil
	local num = GetNumMapLandmarks and GetNumMapLandmarks() or 0
	for i = 1, num do
		local _, desc, textureIndex = GetMapLandmarkInfo(i)
		if desc == "Control of Wintergrasp" then
			texIdx = textureIndex
			break
		end
	end

	if prevCont and prevCont >= 0 then
		if prevZone and prevZone > 0 then
			SetMapZoom(prevCont, prevZone)
		else
			SetMapZoom(prevCont)
		end
		if SetDungeonMapLevel and prevLevel and prevLevel > 0 then
			SetDungeonMapLevel(prevLevel)
		end
	end

	return texIdx
end

-- Sync with Blizzard's 3.3.5a GetWintergraspWaitTime() --------------

function WGA:SyncWintergraspTime(force)
	local now = GetTime()
	if not force and (now - lastSyncCheck) < 2 then
		return false
	end
	lastSyncCheck = now

	if not GetWintergraspWaitTime then return false end
	local waitSec = GetWintergraspWaitTime()
	if waitSec and waitSec > 0 then
		wgActiveNow = false
		local rdb = GetRealmDB()
		local newNext = time() + math.floor(waitSec)
		if not rdb.nextWG or rdb.nextWG == 0 or math.abs(newNext - rdb.nextWG) > 20 then
			local wasUnset = (not rdb.nextWG or rdb.nextWG == 0)
			rdb.nextWG = newNext
			if math.abs(newNext - (rdb.alarmedFor or 0)) > 600 then
				rdb.alarmedFor = 0
			end
			if wasUnset then
				Print("Synced! Next Wintergrasp in |cffffff00" .. FormatTime(waitSec) .. "|r (alarm at " .. WGAlarmDB.alarmMinutes .. "m).")
			end
		end
		return true
	end

	-- Fallback when GetWintergraspWaitTime() is nil/0:
	-- 1) Northrend landmark textureIndex == 101 (contested / in dispute)
	-- 2) Outdoors in Northrend (continent 4), where waitTime is nil only during active WG
	local texIdx = CheckWintergraspLandmark()
	if texIdx == 101 then
		wgActiveNow = true
		return true
	end

	local inInst = IsInInstance()
	if not inInst and GetCurrentMapContinent and GetCurrentMapContinent() == 4 then
		wgActiveNow = true
		return true
	end

	wgActiveNow = false
	return false
end

-- UI Creation (ElvUI /moveui OR Standalone drag-to-move) ------------

local function SavePillPosition(frame)
	if not frame or not WGAlarmDB then return end
	local point, _, relPoint, x, y = frame:GetPoint()
	WGAlarmDB.pillPos = { point = point, relPoint = relPoint, x = x, y = y }
end

function WGA:CreatePill()
	if self.pillFrame then return self.pillFrame end

	local parent = GetUIParent()
	local font = GetFont()
	local f = CreateFrame("Frame", "WGAlarmPill", parent)
	f:SetSize(100, 24)
	if not E and WGAlarmDB and WGAlarmDB.pillPos then
		local p = WGAlarmDB.pillPos
		f:SetPoint(p.point or "TOP", parent, p.relPoint or "TOP", p.x or 0, p.y or -24)
	else
		f:SetPoint("TOP", parent, "TOP", 0, -24)
	end
	f:SetFrameStrata("MEDIUM")
	f:EnableMouse(true)

	if E and f.SetTemplate then
		f:SetTemplate("Transparent")
	else
		f:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Buttons\\WHITE8X8",
			tile = false,
			edgeSize = 1,
			insets = { left = 1, right = 1, top = 1, bottom = 1 },
		})
		f:SetBackdropColor(0.06, 0.06, 0.08, 0.85)
		f:SetBackdropBorderColor(0.28, 0.30, 0.36, 0.9)
	end

	local text = f:CreateFontString(nil, "OVERLAY")
	text:SetFont(font, 11, "")
	text:SetShadowOffset(1, -1)
	text:SetShadowColor(0, 0, 0, 0.85)
	text:SetPoint("CENTER", f, "CENTER", 0, 0)
	text:SetText("--:--")
	text:SetTextColor(0.88, 0.89, 0.92)
	f.text = text

	f:SetScript("OnEnter", function(owner)
		GameTooltip:SetOwner(owner, "ANCHOR_BOTTOM")
		GameTooltip:SetText("WGAlarm", 0.2, 0.8, 1.0)
		local rdb = GetRealmDB()
		if wgActiveNow then
			GameTooltip:AddLine("Wintergrasp is IN PROGRESS!", 0.2, 1, 0.35)
			GameTooltip:AddLine("If WG has started, wait for it to end for timer detection.", 0.85, 0.85, 0.85)
		elseif rdb.nextWG and rdb.nextWG > 0 then
			local rem = rdb.nextWG - time()
			if rem > 0 then
				GameTooltip:AddDoubleLine("Next Wintergrasp:", FormatTime(rem), 0.9, 0.9, 0.9, 1, 1, 0.2)
			elseif rem > -BATTLE_DURATION then
				GameTooltip:AddLine("Wintergrasp is IN PROGRESS!", 0.2, 1, 0.35)
				GameTooltip:AddLine("If WG has started, wait for it to end for timer detection.", 0.85, 0.85, 0.85)
			else
				GameTooltip:AddLine("Waiting for next battle sync...", 0.7, 0.7, 0.7)
				GameTooltip:AddLine("If WG has started, wait for it to end for timer detection.", 0.8, 0.8, 0.8)
			end
		else
			GameTooltip:AddLine("Timer not synced yet.", 1, 0.8, 0.2)
			GameTooltip:AddLine("If WG has started, wait for it to end for timer detection.", 0.85, 0.85, 0.85)
			GameTooltip:AddLine("Otherwise enter Northrend once or use /wg set <minutes>.", 0.7, 0.7, 0.7)
		end
		GameTooltip:AddDoubleLine("Alarm at:", (WGAlarmDB.alarmMinutes or DEFAULT_ALARM_MIN) .. "m before", 0.75, 0.75, 0.75, 1, 0.8, 0.2)
		if E then
			GameTooltip:AddLine("Move via /moveui | /wg help for commands", 0.5, 0.5, 0.5)
		else
			GameTooltip:AddLine("Drag to move | /wg help for commands", 0.5, 0.5, 0.5)
		end
		GameTooltip:Show()
	end)
	f:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)

	if E and E.CreateMover then
		E:CreateMover(f, "WGAlarmPillMover", "WGAlarm Timer", nil, nil, nil, "ALL,GENERAL")
	else
		f:SetMovable(true)
		f:SetClampedToScreen(true)
		f:RegisterForDrag("LeftButton")
		f:SetScript("OnDragStart", function(self)
			if not (WGAlarmDB and WGAlarmDB.locked) then
				self:StartMoving()
			end
		end)
		f:SetScript("OnDragStop", function(self)
			self:StopMovingOrSizing()
			SavePillPosition(self)
		end)
	end

	if WGAlarmDB and WGAlarmDB.showPill == false then
		f:Hide()
	else
		f:Show()
	end

	self.pillFrame = f
	return f
end

function WGA:CreateBanner()
	if self.bannerFrame then return self.bannerFrame end

	local parent = GetUIParent()
	local font = GetFont()
	local f = CreateFrame("Frame", "WGAlarmBanner", parent)
	f:SetSize(340, 76)
	f:SetPoint("TOP", parent, "TOP", 0, -140)
	f:SetFrameStrata("FULLSCREEN_DIALOG")
	f:SetFrameLevel(50)
	f:EnableMouse(true)

	if E and f.SetTemplate then
		f:SetTemplate("Transparent")
	else
		f:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Buttons\\WHITE8X8",
			tile = false,
			edgeSize = 2,
			insets = { left = 2, right = 2, top = 2, bottom = 2 },
		})
		f:SetBackdropColor(0.06, 0.06, 0.09, 0.94)
	end
	f:SetBackdropBorderColor(1.0, 0.65, 0.0, 1.0)

	local title = f:CreateFontString(nil, "OVERLAY")
	title:SetFont(font, 15, "OUTLINE")
	title:SetPoint("TOP", f, "TOP", 0, -11)
	title:SetTextColor(1.0, 0.82, 0.1)
	f.title = title

	local sub = f:CreateFontString(nil, "OVERLAY")
	sub:SetFont(font, 12, "OUTLINE")
	sub:SetPoint("TOP", title, "BOTTOM", 0, -4)
	sub:SetTextColor(0.9, 0.95, 1.0)
	f.sub = sub

	local btn = CreateFrame("Button", nil, f)
	btn:SetSize(74, 18)
	btn:SetPoint("BOTTOM", f, "BOTTOM", 0, 7)
	if E and btn.SetTemplate then
		btn:SetTemplate("Default")
	else
		btn:SetBackdrop({
			bgFile = "Interface\\Buttons\\WHITE8X8",
			edgeFile = "Interface\\Buttons\\WHITE8X8",
			edgeSize = 1,
		})
		btn:SetBackdropColor(0.18, 0.18, 0.22, 0.95)
		btn:SetBackdropBorderColor(0.45, 0.45, 0.52, 1)
	end

	local btnText = btn:CreateFontString(nil, "OVERLAY")
	btnText:SetFont(font, 10, "OUTLINE")
	btnText:SetPoint("CENTER")
	btnText:SetText("Dismiss")
	btnText:SetTextColor(1, 1, 1)

	btn:SetScript("OnClick", function()
		f:Hide()
		bannerHideTimer = nil
	end)

	if E and E.CreateMover then
		E:CreateMover(f, "WGAlarmBannerMover", "WGAlarm Banner", nil, nil, nil, "ALL,GENERAL")
	end

	f:Hide()
	self.bannerFrame = f
	return f
end

function WGA:TriggerAlarm(remainingSec, isTest)
	local mins = math.max(1, math.ceil(remainingSec / 60))
	local msg = "WINTERGRASP STARTS IN " .. mins .. " MINUTE" .. (mins == 1 and "" or "S") .. "!"
	if isTest then
		msg = "[TEST] " .. msg
	end

	PlaySound("RaidWarning")
	secondSoundDelay = 1.2

	if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] then
		RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo["RAID_WARNING"])
	end

	Print("|cffffaa00" .. msg .. "|r (" .. FormatTime(remainingSec) .. " left)")

	local f = self:CreateBanner()
	f.title:SetText(msg)
	f.sub:SetText("Time remaining: " .. FormatTime(remainingSec))
	bannerHideTimer = BANNER_AUTO_HIDE
	bannerPulseTime = 0
	f:Show()
end

-- Update Loop -------------------------------------------------------

function WGA:UpdateTimerDisplay()
	local rdb = GetRealmDB()
	local pill = self.pillFrame
	if not pill then return end

	if not rdb.nextWG or rdb.nextWG == 0 then
		self:SyncWintergraspTime(false)
	end

	local r, g, b = GetBorderColor()

	local pfx = pill._ndDocked and "" or "WG: "

	if wgActiveNow then
		pill.text:SetText(pfx .. "ACTIVE")
		pill.text:SetTextColor(0.28, 0.92, 0.50)
		pill:SetBackdropBorderColor(0.2, 0.9, 0.35, 1)
		return
	end

	if not rdb.nextWG or rdb.nextWG == 0 then
		pill.text:SetText(pfx .. "--:--")
		pill.text:SetTextColor(0.65, 0.68, 0.74)
		pill:SetBackdropBorderColor(r, g, b, 1)
		return
	end

	local nowUnix = time()
	local rem = rdb.nextWG - nowUnix
	local alarmSec = (WGAlarmDB.alarmMinutes or DEFAULT_ALARM_MIN) * 60

	if rem > 0 then
		pill.text:SetText(pfx .. FormatTime(rem))
		if rem <= 300 then
			pill.text:SetTextColor(0.98, 0.36, 0.30)
			pill:SetBackdropBorderColor(1.0, 0.35, 0.25, 1)
		elseif rem <= alarmSec then
			pill.text:SetTextColor(0.98, 0.80, 0.22)
			pill:SetBackdropBorderColor(1.0, 0.72, 0.1, 1)
		else
			pill.text:SetTextColor(0.86, 0.90, 0.96)
			pill:SetBackdropBorderColor(r, g, b, 1)
		end

		if rem <= alarmSec and rdb.alarmedFor ~= rdb.nextWG then
			rdb.alarmedFor = rdb.nextWG
			self:TriggerAlarm(rem, false)
		end

		if self.bannerFrame and self.bannerFrame:IsShown() then
			self.bannerFrame.sub:SetText("Time remaining: " .. FormatTime(rem))
		end
	elseif rem > -BATTLE_DURATION then
		pill.text:SetText(pfx .. "ACTIVE")
		pill.text:SetTextColor(0.28, 0.92, 0.50)
		pill:SetBackdropBorderColor(0.2, 0.9, 0.35, 1)
	else
		rdb.nextWG = 0
		self:SyncWintergraspTime(false)
		if wgActiveNow then
			pill.text:SetText("WG: ACTIVE")
			pill.text:SetTextColor(0.2, 1.0, 0.35)
			pill:SetBackdropBorderColor(0.2, 0.9, 0.35, 1)
		else
			pill.text:SetText("WG: --:--")
			pill.text:SetTextColor(0.65, 0.65, 0.7)
			pill:SetBackdropBorderColor(r, g, b, 1)
		end
	end
end

function WGA:OnUpdate(elapsed)
	if secondSoundDelay then
		secondSoundDelay = secondSoundDelay - elapsed
		if secondSoundDelay <= 0 then
			secondSoundDelay = nil
			PlaySound("RaidWarning")
		end
	end

	if self.bannerFrame and self.bannerFrame:IsShown() then
		bannerPulseTime = bannerPulseTime + elapsed * 5
		local glow = 0.55 + 0.45 * math.sin(bannerPulseTime)
		self.bannerFrame:SetBackdropBorderColor(1.0, 0.45 + 0.4 * glow, 0.0, 1.0)

		if bannerHideTimer then
			bannerHideTimer = bannerHideTimer - elapsed
			if bannerHideTimer <= 0 then
				bannerHideTimer = nil
				self.bannerFrame:Hide()
			end
		end
	end

	tickElapsed = tickElapsed + elapsed
	if tickElapsed >= 1.0 then
		tickElapsed = 0
		self:UpdateTimerDisplay()
	end
end

-- Events ------------------------------------------------------------

function WGA:OnZoneSync()
	GetRealmDB()
	self:SyncWintergraspTime(true)
	self:UpdateTimerDisplay()
end

function WGA:OnMapUpdate()
	local rdb = GetRealmDB()
	if not rdb.nextWG or rdb.nextWG == 0 then
		self:SyncWintergraspTime(false)
	end
end

function WGA:OnGossipShow()
	GetRealmDB()
	if not WGAlarmDB.autoQueue or IsShiftKeyDown() then return end
	if not GetGossipOptions or not SelectGossipOption then return end

	local opts = { GetGossipOptions() }
	local npcName = string.lower(UnitName("npc") or "")
	local isWGNpc = string.find(npcName, "wintergrasp", 1, true)
		or string.find(npcName, "braedin", 1, true)
		or string.find(npcName, "surdiel", 1, true)

	for i = 1, #opts, 2 do
		local text = string.lower(tostring(opts[i] or ""))
		local icon = string.lower(tostring(opts[i + 1] or ""))
		local optIndex = (i + 1) / 2

		local isWGQueueText = string.find(text, "wintergrasp", 1, true) and (
			string.find(text, "queue", 1, true)
			or string.find(text, "join", 1, true)
			or string.find(text, "battle", 1, true)
			or string.find(text, "sign", 1, true)
			or string.find(text, "enter", 1, true)
		)
		local isWGBattleIcon = isWGNpc and (icon == "battlemaster" or icon == "gossip")

		if isWGQueueText or isWGBattleIcon then
			SelectGossipOption(optIndex)
			Print("|cff33ff55Instant-queued for Wintergrasp!|r (hold Shift to skip)")
			return
		end
	end
end

-- ElvUI Options (/ec -> WGAlarm) ------------------------------------

function WGA:BuildOptions()
	if not E or not E.Options or not E.Options.args then return end
	E.Options.args.WGAlarm = {
		order = 100,
		type = "group",
		name = "|cff33ccffWGAlarm|r",
		args = {
			header = {
				order = 1,
				type = "header",
				name = "Wintergrasp Alarm (WotLK 3.3.5a)",
			},
			showPill = {
				order = 2,
				type = "toggle",
				name = "Show Countdown Box",
				desc = "Show or hide the small Wintergrasp countdown box (movable via /moveui). The alarm still fires when hidden.",
				get = function() return WGAlarmDB and WGAlarmDB.showPill ~= false end,
				set = function(_, val)
					GetRealmDB()
					WGAlarmDB.showPill = val
					if WGA.pillFrame then
						if val then WGA.pillFrame:Show() else WGA.pillFrame:Hide() end
					end
				end,
			},
			alarmMinutes = {
				order = 3,
				type = "range",
				name = "Alarm Before WG (Minutes)",
				desc = "How many minutes before Wintergrasp starts to trigger the visual & audio alarm.",
				min = 1, max = 60, step = 1,
				get = function() return (WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN end,
				set = function(_, val)
					local rdb = GetRealmDB()
					WGAlarmDB.alarmMinutes = math.floor(val)
					rdb.alarmedFor = 0
				end,
			},
			autoQueue = {
				order = 3.5,
				type = "toggle",
				name = "Instant Queue on NPC Talk",
				desc = "Automatically clicks the Wintergrasp queue dialog option the instant you open the Battlemaster NPC (hold Shift to skip).",
				get = function() return WGAlarmDB and WGAlarmDB.autoQueue ~= false end,
				set = function(_, val)
					GetRealmDB()
					WGAlarmDB.autoQueue = val
				end,
			},
			testBtn = {
				order = 4,
				type = "execute",
				name = "Test Alarm",
				desc = "Preview the Wintergrasp alarm banner and sound.",
				func = function()
					WGA:TriggerAlarm(((WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN) * 60, true)
				end,
			},
			syncBtn = {
				order = 5,
				type = "execute",
				name = "Sync Now",
				desc = "Force sync with GetWintergraspWaitTime().",
				func = function()
					if WGA:SyncWintergraspTime(true) then
						local rdb = GetRealmDB()
						if wgActiveNow then
							Print("|cff33ff55Wintergrasp is currently IN PROGRESS!|r")
						else
							Print("Synced! Next Wintergrasp in |cffffff00" .. FormatTime(rdb.nextWG - time()) .. "|r.")
						end
					else
						Print("Could not read WG timer right now (visit Northrend or WG may be active).")
					end
				end,
			},
		},
	}
end

-- Module Init -------------------------------------------------------

function WGA:Initialize()
	if self.initialized then return end
	self.initialized = true

	GetRealmDB()
	self:CreatePill()
	self:CreateBanner()

	local driver = CreateFrame("Frame", nil, GetUIParent())
	driver:SetSize(1, 1)
	driver:SetScript("OnUpdate", function(_, elapsed)
		WGA:OnUpdate(elapsed)
	end)
	self.driver = driver

	if E then
		self:RegisterEvent("PLAYER_ENTERING_WORLD", "OnZoneSync")
		self:RegisterEvent("ZONE_CHANGED_NEW_AREA", "OnZoneSync")
		self:RegisterEvent("UPDATE_WORLD_STATES", "OnMapUpdate")
		self:RegisterEvent("WORLD_MAP_UPDATE", "OnMapUpdate")
		self:RegisterEvent("GOSSIP_SHOW", "OnGossipShow")
	else
		driver:RegisterEvent("PLAYER_ENTERING_WORLD")
		driver:RegisterEvent("ZONE_CHANGED_NEW_AREA")
		driver:RegisterEvent("UPDATE_WORLD_STATES")
		driver:RegisterEvent("WORLD_MAP_UPDATE")
		driver:RegisterEvent("GOSSIP_SHOW")
		driver:SetScript("OnEvent", function(_, event)
			if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
				WGA:OnZoneSync()
			elseif event == "GOSSIP_SHOW" then
				WGA:OnGossipShow()
			else
				WGA:OnMapUpdate()
			end
		end)
	end

	self:SyncWintergraspTime(true)
	self:UpdateTimerDisplay()
end

-- Slash Commands (/wg, /wgalarm) ------------------------------------

SLASH_WGALARM1 = "/wg"
SLASH_WGALARM2 = "/wgalarm"

SlashCmdList["WGALARM"] = function(msg)
	local rdb = GetRealmDB()
	local input = string.trim(msg or "")
	local cmd, rest = string.match(input, "^(%S+)%s*(.*)$")
	cmd = cmd and string.lower(cmd) or ""

	if cmd == "" then
		WGA:SyncWintergraspTime(true)
		if wgActiveNow then
			Print("|cff33ff55Wintergrasp is currently IN PROGRESS!|r Next countdown starts automatically when the battle ends.")
		elseif rdb.nextWG and rdb.nextWG > 0 then
			local rem = rdb.nextWG - time()
			if rem > 0 then
				Print("Next Wintergrasp in |cffffff00" .. FormatTime(rem) .. "|r (alarm set for " .. WGAlarmDB.alarmMinutes .. "m before).")
			elseif rem > -BATTLE_DURATION then
				Print("|cff33ff55Wintergrasp is currently IN PROGRESS!|r")
			else
				Print("Timer expired; waiting for sync from Northrend/map.")
			end
		else
			Print("No timer synced yet. Enter Northrend, open the map, or use |cffffff00/wg set <minutes>|r.")
		end
	elseif cmd == "test" then
		WGA:TriggerAlarm((WGAlarmDB.alarmMinutes or DEFAULT_ALARM_MIN) * 60, true)
	elseif cmd == "sync" then
		if WGA:SyncWintergraspTime(true) then
			if wgActiveNow then
				Print("|cff33ff55Wintergrasp is currently IN PROGRESS!|r")
			else
				local rem = rdb.nextWG - time()
				Print("Synced! Next Wintergrasp in |cffffff00" .. FormatTime(rem) .. "|r.")
			end
		else
			Print("Could not read WG timer right now (you may need to be in Northrend, or WG is active).")
		end
	elseif cmd == "set" then
		local mins = tonumber(rest)
		if mins and mins > 0 and mins <= 300 then
			wgActiveNow = false
			rdb.nextWG = time() + math.floor(mins * 60)
			rdb.alarmedFor = 0
			WGA:UpdateTimerDisplay()
			Print("Manually set next Wintergrasp to |cffffff00" .. FormatTime(mins * 60) .. "|r from now.")
		else
			Print("Usage: |cffffff00/wg set <minutes>|r (example: /wg set 45)")
		end
	elseif cmd == "alarm" then
		local mins = tonumber(rest)
		if mins and mins >= 1 and mins <= 60 then
			WGAlarmDB.alarmMinutes = math.floor(mins)
			rdb.alarmedFor = 0
			Print("Alarm will trigger |cffffff00" .. WGAlarmDB.alarmMinutes .. " minutes|r before Wintergrasp.")
		else
			Print("Usage: |cffffff00/wg alarm <minutes>|r (1-60, default 15)")
		end
	elseif cmd == "show" then
		WGAlarmDB.showPill = true
		if WGA.pillFrame then WGA.pillFrame:Show() end
		Print("Countdown box shown.")
	elseif cmd == "hide" then
		WGAlarmDB.showPill = false
		if WGA.pillFrame then WGA.pillFrame:Hide() end
		Print("Countdown box hidden (15m alarm still active!).")
	elseif cmd == "lock" then
		WGAlarmDB.locked = true
		Print("Countdown box locked.")
	elseif cmd == "unlock" then
		WGAlarmDB.locked = false
		Print("Countdown box unlocked (drag to move).")
	elseif cmd == "autoqueue" or cmd == "queue" then
		WGAlarmDB.autoQueue = not WGAlarmDB.autoQueue
		Print("Instant WG Queue on NPC talk: " .. (WGAlarmDB.autoQueue and "|cff33ff55ON|r" or "|cffff4444OFF|r"))
	elseif cmd == "debug" then
		local wt = GetWintergraspWaitTime and GetWintergraspWaitTime() or "nil"
		local inInst, instType = IsInInstance()
		local lm = CheckWintergraspLandmark()
		Print("Debug: waitTime=" .. tostring(wt) .. ", landmark=" .. tostring(lm) .. ", inInstance=" .. tostring(inInst) .. "(" .. tostring(instType) .. "), savedNextWG=" .. tostring(rdb.nextWG))
	elseif cmd == "config" or cmd == "options" then
		if E and E.ToggleOptionsUI then
			WGA:BuildOptions()
			E:ToggleOptionsUI("WGAlarm")
		else
			Print("ElvUI not loaded — use |cffffff00/wg help|r for slash commands.")
		end
	else
		Print("Commands:")
		Print("  |cffffff00/wg|r - Show time until next Wintergrasp")
		Print("  |cffffff00/wg test|r - Test the 15-minute alarm banner + sound")
		Print("  |cffffff00/wg sync|r - Force sync timer")
		Print("  |cffffff00/wg set <min>|r - Manually set minutes until WG")
		Print("  |cffffff00/wg alarm <min>|r - Change alarm lead time (default 15)")
		Print("  |cffffff00/wg show / hide|r - Toggle the countdown box")
		if E then
			Print("  |cffffff00/wg config|r - Open ElvUI WGAlarm options")
			Print("  Use |cffffff00/moveui|r to move the Timer and Banner!")
		else
			Print("  |cffffff00/wg lock / unlock|r - Lock/unlock dragging the box")
		end
	end
end

-- Bootstrap (ElvUI plugin OR Standalone ADDON_LOADED) ---------------

if E then
	local EP = E.Libs and E.Libs.EP
	if EP then
		EP:RegisterPlugin("WGAlarm", function()
			WGA:BuildOptions()
		end)
	end

	if E.initialized then
		WGA:Initialize()
	else
		E:RegisterModule(WGA:GetName())
	end
else
	local loader = CreateFrame("Frame")
	loader:RegisterEvent("ADDON_LOADED")
	loader:SetScript("OnEvent", function(self, event, addonName)
		if addonName == ADDON_NAME then
			self:UnregisterEvent("ADDON_LOADED")
			WGA:Initialize()
		end
	end)
end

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
_G.WGAlarm = WGA

local DEFAULT_ALARM_MIN = 15
local BATTLE_DURATION = 1800 -- 30 minutes
local BANNER_AUTO_HIDE = 30  -- seconds
local WHITE_TEX = "Interface\\Buttons\\WHITE8X8"

local BACKDROP_SHELL = {
	bgFile = WHITE_TEX,
	edgeFile = WHITE_TEX,
	tile = false,
	edgeSize = 1,
	insets = { left = 0, right = 0, top = 0, bottom = 0 },
}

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

local cachedFont = nil
local function GetFont()
	if cachedFont then return cachedFont end
	if E and E.media and E.media.normFont then
		cachedFont = E.media.normFont
		return cachedFont
	end
	local probe = UIParent:CreateFontString(nil, "OVERLAY")
	if probe:SetFont("Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf", 11, "") then
		probe:Hide()
		cachedFont = "Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf"
		return cachedFont
	end
	probe:Hide()
	cachedFont = "Fonts\\ARIALN.TTF"
	return cachedFont
end

local function SetHUDFont(fs, size)
	fs:SetFont(GetFont(), size or 11, "")
	fs:SetShadowOffset(1, -1)
	fs:SetShadowColor(0, 0, 0, 0.85)
end

local function GetClassRGB()
	local _, cf = UnitClass("player")
	if cf == "PRIEST" then
		if GetTalentTabInfo then
			local _, _, p1 = GetTalentTabInfo(1)
			local _, _, p2 = GetTalentTabInfo(2)
			local _, _, p3 = GetTalentTabInfo(3)
			if (p3 or 0) > (p1 or 0) and (p3 or 0) > (p2 or 0) then
				return 0.68, 0.42, 0.98
			end
		end
		return 0.96, 0.76, 0.26
	end
	local cc = cf and RAID_CLASS_COLORS and RAID_CLASS_COLORS[cf]
	if cc then return cc.r, cc.g, cc.b end
	return 0.28, 0.74, 0.98
end

local function ApplyHUDShell(f)
	f:SetBackdrop(BACKDROP_SHELL)
	f:SetBackdropColor(0.04, 0.045, 0.06, 0.97)
	f:SetBackdropBorderColor(0.14, 0.15, 0.19, 1)

	local grad = f:CreateTexture(nil, "BACKGROUND")
	grad:SetAllPoints(f)
	grad:SetTexture(WHITE_TEX)
	grad:SetGradientAlpha("VERTICAL", 0.032, 0.036, 0.048, 0.96, 0.056, 0.064, 0.086, 0.98)

	local cr, cg, cb = GetClassRGB()
	local topLine = f:CreateTexture(nil, "OVERLAY")
	topLine:SetHeight(2)
	topLine:SetPoint("TOPLEFT", 0, 0)
	topLine:SetPoint("TOPRIGHT", 0, 0)
	topLine:SetTexture(WHITE_TEX)
	topLine:SetVertexColor(cr, cg, cb, 0.95)
	f._accentLine = topLine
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
	if WGAlarmDB.soundEnabled == nil then WGAlarmDB.soundEnabled = true end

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

local function ShowPillTooltip(owner)
	GameTooltip:SetOwner(owner, "ANCHOR_BOTTOM")
	local cr, cg, cb = GetClassRGB()
	GameTooltip:SetText("WGAlarm", cr, cg, cb)
	local rdb = GetRealmDB()
	if wgActiveNow then
		GameTooltip:AddLine("Wintergrasp is IN PROGRESS!", 0.28, 0.92, 0.50)
	elseif rdb.nextWG and rdb.nextWG > 0 then
		local rem = rdb.nextWG - time()
		if rem > 0 then
			GameTooltip:AddDoubleLine("Next Wintergrasp:", FormatTime(rem), 0.72, 0.76, 0.82, 1, 0.92, 0.35)
		elseif rem > -BATTLE_DURATION then
			GameTooltip:AddLine("Wintergrasp is IN PROGRESS!", 0.28, 0.92, 0.50)
		else
			GameTooltip:AddLine("Waiting for next battle sync...", 0.70, 0.74, 0.80)
		end
	else
		GameTooltip:AddLine("Timer not synced yet.", 0.98, 0.80, 0.22)
		GameTooltip:AddLine("Enter Northrend once or set manually in Settings.", 0.68, 0.72, 0.78)
	end
	GameTooltip:AddDoubleLine("Alarm at:", (WGAlarmDB.alarmMinutes or DEFAULT_ALARM_MIN) .. "m before", 0.68, 0.72, 0.78, 1, 0.84, 0.32)
	GameTooltip:AddDoubleLine("Instant Queue:", WGAlarmDB.autoQueue ~= false and "|cff4ade80ON|r" or "|cff9ca3afOFF|r", 0.68, 0.72, 0.78, 1, 1, 1)
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("|cff9ca3afLeft-Click:|r Settings & Timer", 1, 1, 1)
	GameTooltip:AddLine("|cff9ca3afRight-Click:|r Sync Now", 1, 1, 1)
	if owner._ndFloatPod then
		GameTooltip:AddLine("|cff9ca3afDrag:|r Move anywhere", 1, 1, 1)
	elseif not owner._ndDocked then
		if E then
			GameTooltip:AddLine("|cff9ca3afMove:|r /moveui", 1, 1, 1)
		else
			GameTooltip:AddLine("|cff9ca3afDrag:|r Move", 1, 1, 1)
		end
	end
	GameTooltip:Show()
end

function WGA:CreatePill()
	if self.pillFrame then return self.pillFrame end

	local parent = GetUIParent()
	local font = GetFont()
	local f = CreateFrame("Button", "WGAlarmPill", parent)
	f:SetSize(100, 24)
	if not E and WGAlarmDB and WGAlarmDB.pillPos then
		local p = WGAlarmDB.pillPos
		f:SetPoint(p.point or "TOP", parent, p.relPoint or "TOP", p.x or 0, p.y or -24)
	else
		f:SetPoint("TOP", parent, "TOP", 0, -24)
	end
	f:SetFrameStrata("MEDIUM")
	f:EnableMouse(true)
	f:RegisterForClicks("LeftButtonUp", "RightButtonUp")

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

	f:SetScript("OnClick", function(self, btn)
		if self._drag then return end
		if btn == "RightButton" then
			WGA:SyncWintergraspTime(true)
			WGA:UpdateTimerDisplay()
			if GameTooltip:IsOwned(self) then ShowPillTooltip(self) end
		else
			WGA:ToggleSettings()
		end
	end)
	f:SetScript("OnEnter", function(owner)
		ShowPillTooltip(owner)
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
			if not self._ndDocked and not (WGAlarmDB and WGAlarmDB.locked) then
				self._drag = true
				self:StartMoving()
			end
		end)
		f:SetScript("OnDragStop", function(self)
			if self._drag then
				self:StopMovingOrSizing()
				self._drag = false
				SavePillPosition(self)
			end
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

	if WGAlarmDB == nil or WGAlarmDB.soundEnabled ~= false then
		PlaySound("RaidWarning")
		secondSoundDelay = 1.2
	end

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

-- Settings & Status Window (Obsidian HUD) ---------------------------

local function MakeGhostBtn(parent, w, h, label, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, h)
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints(b)
	bg:SetTexture(WHITE_TEX)
	bg:SetVertexColor(1, 1, 1, 0.05)
	b._bg = bg

	local ul = b:CreateTexture(nil, "OVERLAY")
	ul:SetHeight(2)
	ul:SetPoint("BOTTOMLEFT", 2, 0)
	ul:SetPoint("BOTTOMRIGHT", -2, 0)
	ul:SetTexture(WHITE_TEX)
	ul:Hide()
	b._ul = ul

	local fs = b:CreateFontString(nil, "OVERLAY")
	SetHUDFont(fs, 10)
	fs:SetPoint("CENTER", 0, 0)
	fs:SetText(label)
	fs:SetTextColor(0.84, 0.87, 0.92)
	b.fs = fs

	b:SetScript("OnEnter", function(self)
		if not self._active then
			self._bg:SetVertexColor(1, 1, 1, 0.11)
			self.fs:SetTextColor(1, 1, 1)
		end
	end)
	b:SetScript("OnLeave", function(self)
		if not self._active then
			self._bg:SetVertexColor(1, 1, 1, 0.05)
			self.fs:SetTextColor(0.84, 0.87, 0.92)
		end
	end)
	b:SetScript("OnClick", onClick)
	return b
end

local function SetSegActive(btn, active)
	btn._active = active
	local cr, cg, cb = GetClassRGB()
	if active then
		btn._bg:SetVertexColor(cr, cg, cb, 0.22)
		btn.fs:SetTextColor(1, 1, 1)
		btn._ul:SetVertexColor(cr, cg, cb, 0.95)
		btn._ul:Show()
	else
		btn._bg:SetVertexColor(1, 1, 1, 0.05)
		btn.fs:SetTextColor(0.74, 0.78, 0.85)
		btn._ul:Hide()
	end
end

local function MakeToggleBtn(parent, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(56, 20)
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints(b)
	bg:SetTexture(WHITE_TEX)
	b._bg = bg

	local dot = b:CreateTexture(nil, "ARTWORK")
	dot:SetSize(5, 5)
	dot:SetPoint("LEFT", 9, 0)
	dot:SetTexture(WHITE_TEX)
	b._dot = dot

	local fs = b:CreateFontString(nil, "OVERLAY")
	SetHUDFont(fs, 10)
	fs:SetPoint("LEFT", dot, "RIGHT", 6, 0)
	b.fs = fs

	function b:SetState(isOn)
		self._on = isOn
		if isOn then
			self._bg:SetVertexColor(0.10, 0.32, 0.18, 0.42)
			self._dot:SetVertexColor(0.28, 0.92, 0.50, 1)
			self.fs:SetText("ON")
			self.fs:SetTextColor(0.55, 0.96, 0.68)
		else
			self._bg:SetVertexColor(1, 1, 1, 0.045)
			self._dot:SetVertexColor(0.48, 0.52, 0.60, 1)
			self.fs:SetText("OFF")
			self.fs:SetTextColor(0.60, 0.64, 0.72)
		end
	end

	b:SetScript("OnEnter", function(self)
		if self._on then
			self._bg:SetVertexColor(0.14, 0.42, 0.24, 0.55)
		else
			self._bg:SetVertexColor(1, 1, 1, 0.10)
		end
	end)
	b:SetScript("OnLeave", function(self)
		self:SetState(self._on)
	end)
	b:SetScript("OnClick", onClick)
	return b
end

function WGA:CreateSettingsFrame()
	if self.settingsFrame then return self.settingsFrame end

	local W, H = 336, 268
	local f = CreateFrame("Frame", "WGAlarmSettingsFrame", UIParent)
	f:SetSize(W, H)
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnShow", function(self)
		self:Raise()
		if self._accentLine then
			local cr, cg, cb = GetClassRGB()
			self._accentLine:SetVertexColor(cr, cg, cb, 0.95)
		end
		WGA:RefreshSettings()
	end)
	f:SetScript("OnDragStart", function(self) self:StartMoving() end)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		GetRealmDB()
		local p, _, rp, x, y = self:GetPoint()
		WGAlarmDB.winPos = { p = p, rp = rp, x = math.floor(x + 0.5), y = math.floor(y + 0.5) }
	end)
	ApplyHUDShell(f)
	table.insert(UISpecialFrames, "WGAlarmSettingsFrame")

	if WGAlarmDB and WGAlarmDB.winPos then
		local wp = WGAlarmDB.winPos
		f:ClearAllPoints()
		f:SetPoint(wp.p or "CENTER", UIParent, wp.rp or "CENTER", wp.x or 0, wp.y or 40)
	end

	-- Header
	local title = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(title, 13.5)
	title:SetPoint("TOPLEFT", 12, -8)
	title:SetText("|cfffafafaWGAlarm|r")

	local statusDot = f:CreateTexture(nil, "ARTWORK")
	statusDot:SetSize(6, 6)
	statusDot:SetPoint("LEFT", title, "RIGHT", 9, 0)
	statusDot:SetTexture(WHITE_TEX)
	f.statusDot = statusDot

	local statusLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(statusLbl, 10)
	statusLbl:SetPoint("LEFT", statusDot, "RIGHT", 5, 0)
	f.statusLbl = statusLbl

	local closeBtn = CreateFrame("Button", nil, f)
	closeBtn:SetSize(20, 20)
	closeBtn:SetPoint("TOPRIGHT", -6, -5)
	local cBg = closeBtn:CreateTexture(nil, "BACKGROUND")
	cBg:SetAllPoints(closeBtn)
	cBg:SetTexture(WHITE_TEX)
	cBg:SetVertexColor(0.85, 0.22, 0.24, 0)
	local cFS = closeBtn:CreateFontString(nil, "OVERLAY")
	SetHUDFont(cFS, 13)
	cFS:SetPoint("CENTER", 0, 0)
	cFS:SetText("×")
	cFS:SetTextColor(0.62, 0.66, 0.74)
	closeBtn:SetScript("OnEnter", function() cBg:SetVertexColor(0.85, 0.22, 0.24, 0.24); cFS:SetTextColor(1, 0.55, 0.55) end)
	closeBtn:SetScript("OnLeave", function() cBg:SetVertexColor(0.85, 0.22, 0.24, 0); cFS:SetTextColor(0.62, 0.66, 0.74) end)
	closeBtn:SetScript("OnClick", function() f:Hide() end)

	local syncBtn = MakeGhostBtn(f, 54, 19, "Sync Now", function()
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
		WGA:UpdateTimerDisplay()
	end)
	syncBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)

	local hSep = f:CreateTexture(nil, "ARTWORK")
	hSep:SetHeight(1)
	hSep:SetPoint("TOPLEFT", 0, -29)
	hSep:SetPoint("TOPRIGHT", 0, -29)
	hSep:SetTexture(WHITE_TEX)
	hSep:SetVertexColor(1, 1, 1, 0.06)

	-- Live Hero Countdown Strip
	local bigTime = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(bigTime, 25)
	bigTime:SetPoint("TOPLEFT", 14, -38)
	bigTime:SetText("--:--")
	f.bigTime = bigTime

	local subInfo = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(subInfo, 10)
	subInfo:SetPoint("TOPLEFT", 14, -68)
	subInfo:SetTextColor(0.64, 0.68, 0.76)
	f.subInfo = subInfo

	local testBtn = MakeGhostBtn(f, 76, 22, "Test Alarm", function()
		WGA:TriggerAlarm(((WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN) * 60, true)
	end)
	testBtn:SetPoint("TOPRIGHT", -12, -48)

	local sSep = f:CreateTexture(nil, "ARTWORK")
	sSep:SetHeight(1)
	sSep:SetPoint("TOPLEFT", 12, -88)
	sSep:SetPoint("TOPRIGHT", -12, -88)
	sSep:SetTexture(WHITE_TEX)
	sSep:SetVertexColor(1, 1, 1, 0.06)

	-- Row 1: Alarm Lead Time (Presets + Fine -/+)
	local leadLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(leadLbl, 10.5)
	leadLbl:SetPoint("TOPLEFT", 14, -101)
	leadLbl:SetTextColor(0.84, 0.87, 0.92)
	leadLbl:SetText("Alarm Lead")

	local leadVal = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(leadVal, 10.5)
	leadVal:SetPoint("LEFT", leadLbl, "RIGHT", 6, 0)
	f.leadVal = leadVal

	local function SetAlarmMins(m)
		local rdb = GetRealmDB()
		m = math.max(1, math.min(60, math.floor(m)))
		WGAlarmDB.alarmMinutes = m
		rdb.alarmedFor = 0
		WGA:UpdateTimerDisplay()
		WGA:RefreshSettings()
	end

	local plusBtn = MakeGhostBtn(f, 20, 20, "+", function()
		SetAlarmMins(((WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN) + 1)
	end)
	plusBtn:SetPoint("TOPRIGHT", -12, -97)

	local minusBtn = MakeGhostBtn(f, 20, 20, "-", function()
		SetAlarmMins(((WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN) - 1)
	end)
	minusBtn:SetPoint("RIGHT", plusBtn, "LEFT", -3, 0)

	local presets = { 5, 10, 15, 20, 30 }
	f.presetBtns = {}
	local prevBtn = minusBtn
	for i = #presets, 1, -1 do
		local mins = presets[i]
		local pb = MakeGhostBtn(f, 30, 20, mins .. "m", function()
			SetAlarmMins(mins)
		end)
		pb:SetPoint("RIGHT", prevBtn, "LEFT", i == #presets and -6 or -2, 0)
		pb.mins = mins
		f.presetBtns[i] = pb
		prevBtn = pb
	end

	-- Row 2: Instant Queue on Battlemaster Talk
	local qLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(qLbl, 10.5)
	qLbl:SetPoint("TOPLEFT", 14, -133)
	qLbl:SetTextColor(0.84, 0.87, 0.92)
	qLbl:SetText("Instant Queue on NPC Talk")

	local qSub = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(qSub, 9.5)
	qSub:SetPoint("LEFT", qLbl, "RIGHT", 6, 0)
	qSub:SetTextColor(0.52, 0.56, 0.64)
	qSub:SetText("(Shift to skip)")

	local qToggle = MakeToggleBtn(f, function()
		GetRealmDB()
		WGAlarmDB.autoQueue = not (WGAlarmDB.autoQueue ~= false)
		WGA:RefreshSettings()
	end)
	qToggle:SetPoint("TOPRIGHT", -12, -129)
	f.qToggle = qToggle

	-- Row 3: Alarm Sound
	local sndLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(sndLbl, 10.5)
	sndLbl:SetPoint("TOPLEFT", 14, -163)
	sndLbl:SetTextColor(0.84, 0.87, 0.92)
	sndLbl:SetText("Raid Warning Sound")

	local sndToggle = MakeToggleBtn(f, function()
		GetRealmDB()
		WGAlarmDB.soundEnabled = not (WGAlarmDB.soundEnabled ~= false)
		WGA:RefreshSettings()
	end)
	sndToggle:SetPoint("TOPRIGHT", -12, -159)
	f.sndToggle = sndToggle

	-- Row 4: Show Countdown Box (or NerdsDock Position: Docked / Float)
	local pillLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(pillLbl, 10.5)
	pillLbl:SetPoint("TOPLEFT", 14, -193)
	pillLbl:SetTextColor(0.84, 0.87, 0.92)
	pillLbl:SetText("Show Countdown Pill")
	f.pillLbl = pillLbl

	local pillToggle = MakeToggleBtn(f, function()
		GetRealmDB()
		WGAlarmDB.showPill = not (WGAlarmDB.showPill ~= false)
		if WGA.pillFrame and not WGA.pillFrame._ndDocked then
			if WGAlarmDB.showPill then WGA.pillFrame:Show() else WGA.pillFrame:Hide() end
		end
		WGA:RefreshSettings()
	end)
	pillToggle:SetPoint("TOPRIGHT", -12, -189)
	f.pillToggle = pillToggle

	-- NerdsDock-linked controls (shown when docked/managed by NerdsDock)
	local floatBtn = MakeGhostBtn(f, 88, 20, "Float (Drag)", function()
		if _G.NerdsDock and _G.NerdsDock.SetAddonFloating then
			_G.NerdsDock:SetAddonFloating("WGAlarm", true)
			WGA:RefreshSettings()
		end
	end)
	floatBtn:SetPoint("TOPRIGHT", -12, -189)
	f.floatBtn = floatBtn

	local dockBtn = MakeGhostBtn(f, 62, 20, "Docked", function()
		if _G.NerdsDock and _G.NerdsDock.SetAddonFloating then
			_G.NerdsDock:SetAddonFloating("WGAlarm", false)
			WGA:RefreshSettings()
		end
	end)
	dockBtn:SetPoint("RIGHT", floatBtn, "LEFT", -4, 0)
	f.dockBtn = dockBtn

	-- Row 5 (NerdsDock only): Per-Addon Style (just WGAlarm!)
	local styLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(styLbl, 10.5)
	styLbl:SetPoint("TOPLEFT", 14, -223)
	styLbl:SetTextColor(0.84, 0.87, 0.92)
	styLbl:SetText("WGAlarm Style")
	f.styLbl = styLbl

	local styleOpts = {
		{ val = nil,         lbl = "Auto",     w = 42 },
		{ val = "DEFAULT",   lbl = "Text",     w = 42 },
		{ val = "ICON_TEXT", lbl = "Icon+Txt", w = 56 },
		{ val = "ICON_ONLY", lbl = "Icon",     w = 42 },
	}
	f.styBtns = {}
	local prevSty = nil
	for i = #styleOpts, 1, -1 do
		local opt = styleOpts[i]
		local sb = MakeGhostBtn(f, opt.w, 20, opt.lbl, function()
			if _G.NerdsDock and _G.NerdsDock.SetAddonStyle then
				_G.NerdsDock:SetAddonStyle("WGAlarm", opt.val or "AUTO")
				WGA:RefreshSettings()
			end
		end)
		if prevSty then
			sb:SetPoint("RIGHT", prevSty, "LEFT", -3, 0)
		else
			sb:SetPoint("TOPRIGHT", -12, -219)
		end
		sb.modeVal = opt.val
		f.styBtns[i] = sb
		prevSty = sb
	end

	-- Bottom Strip: Manual Timer Set (minutes)
	local bSep = f:CreateTexture(nil, "ARTWORK")
	bSep:SetHeight(1)
	bSep:SetPoint("BOTTOMLEFT", 12, 42)
	bSep:SetPoint("BOTTOMRIGHT", -12, 42)
	bSep:SetTexture(WHITE_TEX)
	bSep:SetVertexColor(1, 1, 1, 0.06)

	local manLbl = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(manLbl, 10.5)
	manLbl:SetPoint("BOTTOMLEFT", 14, 16)
	manLbl:SetTextColor(0.76, 0.80, 0.86)
	manLbl:SetText("Manual Timer (min)")

	local eb = CreateFrame("EditBox", nil, f)
	eb:SetSize(48, 20)
	eb:SetPoint("LEFT", manLbl, "RIGHT", 10, 0)
	eb:SetAutoFocus(false)
	eb:SetNumeric(true)
	eb:SetMaxLetters(3)
	eb:SetFont(GetFont(), 11, "")
	eb:SetTextColor(1, 1, 1)
	eb:SetJustifyH("CENTER")
	eb:SetBackdrop(BACKDROP_SHELL)
	eb:SetBackdropColor(0.02, 0.025, 0.035, 0.92)
	eb:SetBackdropBorderColor(0.20, 0.22, 0.28, 1)
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	f.manualBox = eb

	local function ApplyManualMins()
		local mins = tonumber(eb:GetText())
		eb:ClearFocus()
		if mins and mins > 0 and mins <= 300 then
			local rdb = GetRealmDB()
			wgActiveNow = false
			rdb.nextWG = time() + math.floor(mins * 60)
			rdb.alarmedFor = 0
			eb:SetText("")
			WGA:UpdateTimerDisplay()
			Print("Manually set next Wintergrasp to |cffffff00" .. FormatTime(mins * 60) .. "|r from now.")
		else
			Print("Enter a number between 1 and 300 minutes.")
		end
	end
	eb:SetScript("OnEnterPressed", ApplyManualMins)

	local clearBtn = MakeGhostBtn(f, 44, 20, "Clear", function()
		local rdb = GetRealmDB()
		wgActiveNow = false
		rdb.nextWG = 0
		rdb.alarmedFor = 0
		eb:SetText("")
		eb:ClearFocus()
		WGA:UpdateTimerDisplay()
		Print("Timer cleared.")
	end)
	clearBtn:SetPoint("BOTTOMRIGHT", -12, 12)

	local setBtn = MakeGhostBtn(f, 42, 20, "Set", ApplyManualMins)
	setBtn:SetPoint("RIGHT", clearBtn, "LEFT", -4, 0)

	f:Hide()
	self.settingsFrame = f
	return f
end

function WGA:RefreshSettings()
	local f = self.settingsFrame
	if not f or not f:IsShown() then return end

	local rdb = GetRealmDB()
	local alarmMin = (WGAlarmDB and WGAlarmDB.alarmMinutes) or DEFAULT_ALARM_MIN
	local alarmSec = alarmMin * 60
	local nowUnix = time()
	local rem = (rdb.nextWG and rdb.nextWG > 0) and (rdb.nextWG - nowUnix) or nil

	if wgActiveNow or (rem and rem <= 0 and rem > -BATTLE_DURATION) then
		f.statusDot:SetVertexColor(0.28, 0.92, 0.50, 1)
		f.statusLbl:SetText("In Progress")
		f.statusLbl:SetTextColor(0.45, 0.95, 0.62)
		f.bigTime:SetText("ACTIVE")
		f.bigTime:SetTextColor(0.28, 0.92, 0.50)
	elseif rem and rem > 0 then
		f.bigTime:SetText(FormatTime(rem))
		if rem <= 300 then
			f.statusDot:SetVertexColor(0.98, 0.36, 0.30, 1)
			f.statusLbl:SetText("Starting Soon")
			f.statusLbl:SetTextColor(0.98, 0.48, 0.42)
			f.bigTime:SetTextColor(0.98, 0.36, 0.30)
		elseif rem <= alarmSec then
			f.statusDot:SetVertexColor(0.98, 0.80, 0.22, 1)
			f.statusLbl:SetText("Alarm Window")
			f.statusLbl:SetTextColor(0.98, 0.84, 0.36)
			f.bigTime:SetTextColor(0.98, 0.80, 0.22)
		else
			f.statusDot:SetVertexColor(0.28, 0.92, 0.50, 1)
			f.statusLbl:SetText("Synced")
			f.statusLbl:SetTextColor(0.68, 0.72, 0.80)
			f.bigTime:SetTextColor(0.94, 0.96, 1.00)
		end
	else
		f.statusDot:SetVertexColor(0.98, 0.76, 0.24, 1)
		f.statusLbl:SetText("Not Synced")
		f.statusLbl:SetTextColor(0.98, 0.80, 0.36)
		f.bigTime:SetText("--:--")
		f.bigTime:SetTextColor(0.60, 0.64, 0.72)
	end

	f.subInfo:SetText(string.format("%s  •  Alarm at %dm before", realmKey or GetRealmName() or "Realm", alarmMin))
	f.leadVal:SetText(string.format("|cffffd146%dm|r", alarmMin))

	for i = 1, #f.presetBtns do
		local pb = f.presetBtns[i]
		SetSegActive(pb, pb.mins == alarmMin)
	end

	f.qToggle:SetState(WGAlarmDB.autoQueue ~= false)
	f.sndToggle:SetState(WGAlarmDB.soundEnabled ~= false)

	local hasND = (_G.NerdsDock and _G.NerdsDock.IsAddonFloating and self.pillFrame and self.pillFrame._ndDocked) and true or false
	if hasND then
		f:SetHeight(296)
		f.pillLbl:SetText("Pill Position")
		f.pillToggle:Hide()
		f.dockBtn:Show()
		f.floatBtn:Show()
		local isFloat = _G.NerdsDock:IsAddonFloating("WGAlarm")
		SetSegActive(f.dockBtn, not isFloat)
		SetSegActive(f.floatBtn, isFloat)

		f.styLbl:Show()
		local curSty = _G.NerdsDock:GetAddonStyle("WGAlarm")
		for i = 1, #f.styBtns do
			local sb = f.styBtns[i]
			sb:Show()
			SetSegActive(sb, sb.modeVal == curSty)
		end
	else
		f:SetHeight(268)
		f.pillLbl:SetText("Show Countdown Pill")
		f.pillToggle:Show()
		f.pillToggle:SetState(WGAlarmDB.showPill ~= false)
		f.dockBtn:Hide()
		f.floatBtn:Hide()
		f.styLbl:Hide()
		for i = 1, #f.styBtns do
			f.styBtns[i]:Hide()
		end
	end
end

function WGA:ToggleSettings()
	local f = self:CreateSettingsFrame()
	if f:IsShown() then
		f:Hide()
	else
		f:Show()
	end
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
		self:RefreshSettings()
		return
	end

	if not rdb.nextWG or rdb.nextWG == 0 then
		pill.text:SetText(pfx .. "--:--")
		pill.text:SetTextColor(0.65, 0.68, 0.74)
		pill:SetBackdropBorderColor(r, g, b, 1)
		self:RefreshSettings()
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
			pill.text:SetText(pfx .. "ACTIVE")
			pill.text:SetTextColor(0.28, 0.92, 0.50)
			pill:SetBackdropBorderColor(0.2, 0.9, 0.35, 1)
		else
			pill.text:SetText(pfx .. "--:--")
			pill.text:SetTextColor(0.65, 0.68, 0.74)
			pill:SetBackdropBorderColor(r, g, b, 1)
		end
	end

	self:RefreshSettings()
end

function WGA:OnUpdate(elapsed)
	if secondSoundDelay then
		secondSoundDelay = secondSoundDelay - elapsed
		if secondSoundDelay <= 0 then
			secondSoundDelay = nil
			if WGAlarmDB == nil or WGAlarmDB.soundEnabled ~= false then
				PlaySound("RaidWarning")
			end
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

	if cmd == "" or cmd == "config" or cmd == "options" or cmd == "settings" then
		WGA:ToggleSettings()
	elseif cmd == "status" then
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
	elseif cmd == "elvui" then
		if E and E.ToggleOptionsUI then
			WGA:BuildOptions()
			E:ToggleOptionsUI("WGAlarm")
		else
			WGA:ToggleSettings()
		end
	else
		Print("Commands:")
		Print("  |cffffff00/wg|r - Open WGAlarm Settings & Timer window")
		Print("  |cffffff00/wg status|r - Print time until next Wintergrasp in chat")
		Print("  |cffffff00/wg test|r - Test the alarm banner + sound")
		Print("  |cffffff00/wg sync|r - Force sync timer")
		Print("  |cffffff00/wg set <min>|r - Manually set minutes until WG")
		Print("  |cffffff00/wg alarm <min>|r - Change alarm lead time (default 15)")
		Print("  |cffffff00/wg show / hide|r - Toggle the countdown box")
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

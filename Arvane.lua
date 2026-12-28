-- ARVANE.client.luau
-- Arvane fishing and teleport controls.
local Players = game:GetService("Players")
local Input = game:GetService("UserInputService")
local Tweens = game:GetService("TweenService")
local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local oldGui = playerGui:FindFirstChild("ArvaneUI")
if oldGui then oldGui:Destroy() end

-- ===== CONFIG & PERSISTENCE =====
local CONFIG_FILE = "Arvane_FishingConfig.json"
local LULLABY_MODES = {"Rage (100 Hits)", "Custom Hits", "Legit"}
local LULLABY_RODS = {
	"Resistant Composition", "Quickening Symphony", "Strengthening Melody",
	"Fortuitous Harmony", "Prismatic Sinfonia", "Serene Hymn",
}
local DEFAULTS = {
	isEquipRpd = false,
	AutoCast = false,
	AutoReel = false,
	InstantReel = false,
	ReelSpeedBoost = false,
	AutoShake = false,
	AutoLullaby = false,
	LullabyMode = LULLABY_MODES[1],
	LullabyRodMode = LULLABY_RODS[1],
	LullabyHitCount = 100,
	LullabySkipCount = 0,
	AutoPerfectCatch = false,
	InstantCast = false,
	AutoMinigame = false,
	AutoSell = false,
	AutoSellInterval = 15,
	AutoBuyRod = false,
	Automation = {},
	perfectCastEnabled = 0,
	PerfectCatchChance = 100,
	barSize = false,
	BreakStreakEnabled = false,
	BreakStreakCount = 10,
	ReelMode = "Instant",
}

if not _G.Config then _G.Config = {} end
for k, v in pairs(DEFAULTS) do
	if _G.Config[k] == nil then _G.Config[k] = type(v) == "table" and table.clone(v) or v end
end
if not _G.__var then
	_G.__var = { AutoSnapEnabled = false }
end

local function configNumber(key, minimum, maximum)
	local value = tonumber(_G.Config[key])
	if not value or value ~= value then return DEFAULTS[key] end
	return math.clamp(math.round(value), minimum, maximum)
end

local function saveConfig()
	pcall(function()
		if writefile then
			writefile(CONFIG_FILE, HttpService:JSONEncode(_G.Config))
		end
	end)
end

local function setReelMode(mode)
	local legit = mode == "Legit V1" or mode == "Legit V2"
	_G.Config.ReelMode = mode == "Legit V2" and "LegitV2" or (legit and "Legit" or "Instant")
	_G.Config.InstantReel = mode == "Instant Reel V1"
	_G.Config.AutoReel = legit or _G.Config.InstantReel
	_G.Config.ReelSpeedBoost = mode == "Instant Reel V2"
end

local function selectedReelMode()
	-- Older saves allowed both. Instant completion took precedence over speed.
	if _G.Config.InstantReel then return "Instant Reel V1" end
	if _G.Config.AutoReel then
		if _G.Config.ReelMode == "LegitV2" then return "Legit V2" end
		return _G.Config.ReelMode == "Legit" and "Legit V1" or "Instant Reel V1"
	end
	return _G.Config.ReelSpeedBoost and "Instant Reel V2" or "Off"
end

local function loadConfig()
	local ok = pcall(function()
		if isfile and readfile and isfile(CONFIG_FILE) then
			local decoded = HttpService:JSONDecode(readfile(CONFIG_FILE))
			if type(decoded) == "table" then
				for k, v in pairs(decoded) do
					if DEFAULTS[k] ~= nil then _G.Config[k] = v end
				end
			end
		end
	end)
	setReelMode(selectedReelMode())
	local config = _G.Config
	config.AutoSellInterval = configNumber("AutoSellInterval", 1, 120)
	config.AutoLullaby = config.AutoLullaby == true
	if not table.find(LULLABY_MODES, config.LullabyMode) then config.LullabyMode = DEFAULTS.LullabyMode end
	if not table.find(LULLABY_RODS, config.LullabyRodMode) then config.LullabyRodMode = DEFAULTS.LullabyRodMode end
	config.LullabyHitCount = configNumber("LullabyHitCount", 1, 100)
	config.LullabySkipCount = configNumber("LullabySkipCount", 0, 10)
	-- Older saves used a 1x to 3x multiplier.
	local size = _G.Config.barSize
	_G.Config.barSize = size == true or (tonumber(size) or 1) > 1
	return ok
end

local function resetConfig()
	for k, v in pairs(DEFAULTS) do _G.Config[k] = type(v) == "table" and table.clone(v) or v end
	saveConfig()
end

loadConfig()

local function selectedRodName()
	local playerStats = workspace:FindFirstChild("PlayerStats")
	local profile = playerStats and playerStats:FindFirstChild(player.Name)
	local data = profile and profile:FindFirstChild("T")
	local current = data and data:FindFirstChild(player.Name)
	local stats = current and current:FindFirstChild("Stats")
	local rod = stats and stats:FindFirstChild("rod")
	if rod and rod:IsA("StringValue") and rod.Value ~= "" then
		return rod.Value
	end
	return nil
end

local function characterRoot(character: Model?): BasePart?
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then return root end
	return nil
end

-- Let Angler use the existing fishing loop without overwriting the player's saved settings.
local function fishingEnabled(key)
	local mode = _G.__ArvaneFishingMode
	if mode == "tools" then return false end
	if mode == "angler" then return true end
	return _G.Config and _G.Config[key]
end
_G.__ArvaneFishingMode = nil

-- ===== LOAD FISHING MODULES (once) =====
if not _G.__ArvaneFishingLoaded then
	_G.__ArvaneFishingLoaded = true

	-- AutoCast + InstantTeleportBobber
	do
		local LocalPlayer = player
		local castRemote = nil
		local S_CAST, S_WAIT, S_LOCK = 1, 2, 3
		local state = S_CAST
		local lastTick = 0
		local lastCastTick = 0
		local lockStartTick = 0
		local lockedCF = nil
		local bobberRef = nil
		local THROTTLE = 0.01

		local function GetTargetPosition(hrp)
			if not hrp then hrp = characterRoot(LocalPlayer.Character) end
			if not hrp then return nil end
			local hrpPos = hrp.Position
			local world = workspace:FindFirstChild("world")
			local map = world and world:FindFirstChild("map")
			local carrotSecretFolder = map and map:FindFirstChild("Carrot Secret")
			if carrotSecretFolder then
				local closestDist, closestMesh = math.huge, nil
				for _, model in ipairs(carrotSecretFolder:GetChildren()) do
					local mesh = model:FindFirstChild("Meshes/CarrotPool_Cube.001 (1)")
					if mesh and mesh:IsA("MeshPart") then
						local dist = (hrpPos - mesh.Position).Magnitude
						if dist < closestDist then closestDist, closestMesh = dist, mesh end
					end
				end
				if closestMesh and closestDist < 50 then
					return CFrame.new(closestMesh.Position - Vector3.new(0, 3, 0))
				end
			end
			local Params = RaycastParams.new()
			Params.FilterType = Enum.RaycastFilterType.Include
			Params.FilterDescendantsInstances = {workspace.Terrain}
			Params.IgnoreWater = false
			local scanY = hrpPos.Y + 50
			local lookVec = hrp.CFrame.LookVector
			for _, dist in ipairs({10, 15, 20, 25, 30, 35, 45}) do
				local testPos = hrpPos + (lookVec * dist)
				local res = workspace:Raycast(Vector3.new(testPos.X, scanY, testPos.Z), Vector3.new(0, -300, 0), Params)
				if res and res.Instance:IsA("Terrain") and res.Material == Enum.Material.Water then
					return CFrame.new(res.Position - Vector3.new(0, 3, 0))
				end
			end
			local bestPos, bestDist = nil, math.huge
			for i = 0, 23 do
				local angle = (i / 24) * (math.pi * 2)
				local cosA, sinA = math.cos(angle), math.sin(angle)
				for _, radius in ipairs({8, 12, 16, 22, 30, 40}) do
					local sx, sz = hrpPos.X + cosA * radius, hrpPos.Z + sinA * radius
					local res = workspace:Raycast(Vector3.new(sx, scanY, sz), Vector3.new(0, -300, 0), Params)
					if res and res.Instance:IsA("Terrain") and res.Material == Enum.Material.Water then
						if radius < bestDist then bestDist, bestPos = radius, res.Position end
						break
					end
				end
			end
			if bestPos then return CFrame.new(bestPos - Vector3.new(0, 3, 0)) end
			local head = hrp.Parent and hrp.Parent:FindFirstChild("Head")
			local basePos = head and head.Position or hrpPos
			return CFrame.new(basePos + (lookVec * 10) - Vector3.new(0, 11, 0))
		end

		local function InstantTeleportBobber(bobber, targetCF, hrp)
			if not bobber or not bobber.Parent then return targetCF end
			local humanoidRootPart = hrp or characterRoot(LocalPlayer.Character)
			local finalCF = targetCF or GetTargetPosition(humanoidRootPart)
			if not finalCF then return targetCF end
			pcall(function() bobber:PivotTo(finalCF) end)
			return finalCF
		end
		_G.InstantTeleportBobber = InstantTeleportBobber
		_G.GetTargetPosition = GetTargetPosition

		local function getCastRemote()
			if castRemote and castRemote.Parent then return castRemote end
			local pkg = ReplicatedStorage:WaitForChild("packages", 5)
			if not pkg then return nil end
			local net = pkg:WaitForChild("Net", 5)
			if not net then return nil end
			castRemote = net:WaitForChild("RF/FishingRod/Cast", 5)
			return castRemote
		end

		local function getRod(char)
			if not char then return nil end
			local rodName = selectedRodName()
			if rodName then
				local rod = char:FindFirstChild(rodName)
				if rod then return rod end
			end
			if fishingEnabled("isEquipRpd") then return nil end
			for _, v in ipairs(char:GetChildren()) do
				if v:IsA("Tool") then return v end
			end
			return nil
		end

		local function resetState(bypassCooldown)
			state = S_CAST
			lockedCF = nil
			lockStartTick = 0
			if bypassCooldown then lastCastTick = 0 end
			bobberRef = nil
		end
		_G.ResetAutoCastState = resetState

		task.spawn(function()
			while true do
				task.wait(1)
				if not fishingEnabled("AutoCast") or _G.IsReeling then continue end
				local now = tick()
				if state == S_LOCK and lockStartTick > 0 and (now - lockStartTick > 4) then
					pcall(function()
						local events = ReplicatedStorage:FindFirstChild("events")
						local dropRod = events and (events:FindFirstChild("drop_bobber") or events:FindFirstChild("DropBobber"))
						if dropRod then dropRod:FireServer() end
					end)
					resetState(true)
				end
			end
		end)

		local MIN_CAST_INTERVAL = 0.25
		local function doCast()
			local now = tick()
			if now - lastCastTick < MIN_CAST_INTERVAL then return end
			local remote = getCastRemote()
			if not remote then return end
			lastCastTick = now
			state = S_WAIT
			lockedCF = nil
			bobberRef = nil
			task.spawn(function()
				pcall(function()
					local power = (math.random(10) > 7) and math.random(95, 99) or 100
					local perfect = math.random(100) <= (type(_G.Config.perfectCastEnabled) == "number" and _G.Config.perfectCastEnabled or 0)
					remote:InvokeServer(power, perfect)
				end)
			end)
		end

		RunService.Heartbeat:Connect(function()
			local now = tick()
			if now - lastTick < THROTTLE then return end
			lastTick = now
			if not fishingEnabled("AutoCast") then return end
			local char = LocalPlayer.Character
			if not char or _G.IsReeling then return end
			if char:GetAttribute("Reeling") then
				local pg = LocalPlayer:FindFirstChild("PlayerGui")
				local reelGui = pg and pg:FindFirstChild("reel")
				local shakeui = pg and pg:FindFirstChild("shakeui")
				if (reelGui and reelGui.Enabled) or (shakeui and shakeui.Enabled) then return end
				pcall(function() char:SetAttribute("Reeling", nil) end)
			end
			local hrp = characterRoot(char)
			if not hrp then return end
			local rod = getRod(char)
			if not rod then resetState(); return end

			if state == S_CAST then
				doCast()
			elseif state == S_WAIT then
				local b = rod:FindFirstChild("bobber") or rod:FindFirstChild("Bobber")
				if b and b.Parent then
					if fishingEnabled("InstantCast") then lockedCF = InstantTeleportBobber(b, nil, hrp) end
					bobberRef = b
					state = S_LOCK
					lockStartTick = tick()
				elseif now - lastCastTick > 0.85 then
					state = S_CAST
				end
			elseif state == S_LOCK then
				if fishingEnabled("InstantCast") and lockedCF and bobberRef and bobberRef.Parent then
					pcall(function() bobberRef:PivotTo(lockedCF) end)
				end
				if lockStartTick > 0 and (now - lockStartTick > 4) then
					pcall(function()
						local events = ReplicatedStorage:FindFirstChild("events")
						local dropRod = events and (events:FindFirstChild("drop_bobber") or events:FindFirstChild("DropBobber"))
						if dropRod then dropRod:FireServer() end
					end)
					resetState()
					return
				end
				if not (bobberRef and bobberRef.Parent) then
					if _G.IsReeling or char:GetAttribute("Reeling") then return end
					if not _G._bobberGoneTick then _G._bobberGoneTick = now end
					if now - _G._bobberGoneTick < 0.15 then return end
					_G._bobberGoneTick = nil
					resetState()
				else
					_G._bobberGoneTick = nil
				end
			end
		end)
	end

	-- AutoReel + ReelController Hook
	do
		local LocalPlayer = player
		local hooked = false
		task.spawn(function()
			if hooked then return end
			local elapsed = 0
			while not ReplicatedStorage:FindFirstChild("client") and elapsed < 10 do
				task.wait(0.5); elapsed += 0.5
			end
			if not ReplicatedStorage:FindFirstChild("client") then return end
			local legacy = ReplicatedStorage.client:WaitForChild("legacyControllers", 10)
			local module = legacy and legacy:WaitForChild("ReelController", 10)
			if not module then return end
			local ok, controller = pcall(require, module)
			if not ok or not controller then return end
			local origStart = controller.StartReel
			hooked = true

			if controller.Update then
				local oldUpdate = controller.Update
				controller.Update = function(self, dt)
					oldUpdate(self, dt)
					if not fishingEnabled("AutoReel") then return end
					if _G.Config.ReelMode == "Legit" then
						self.fishPosition = self.barPosition
					elseif _G.Config.ReelMode == "LegitV2" and self.reel then
						local size, fish = self.barSize, self.fishPosition
						if type(size) == "number" and type(fish) == "number" then
							local half = math.clamp(size, 0, 1) / 2
							self.barPosition = math.clamp(fish, half, 1 - half)
						end
					end
				end
			end

			controller.StartReel = function(first, ...)
				-- Preserve both controller:StartReel(data) and StartReel(data).
				local data = first
				if first == controller then data = ... end
				if not data or not _G.Config then return origStart(first, ...) end
				local myTick = tick()
				_G.IsReeling = true
				_G.ReelStartTick = myTick

				if data.fish then
					local fish = data.fish
					local mutStr = tostring(fish.Mutation or ""):lower()
					local fishName = tostring(fish.Name or fish):lower()
					if mutStr:find("shady", 1, true) or mutStr:find("sludge", 1, true)
						or fishName:find("shady", 1, true) or fishName:find("sludge", 1, true) then
						_G.ShadyInInventory = true
						_G.LastShadyStartReelTime = tick()
					end
				end

				local okInst, inst = pcall(origStart, first, ...)
				if not okInst or not inst then
					if _G.ReelStartTick == myTick then _G.IsReeling = false end
					return inst
				end

				if _G.Config.ReelSpeedBoost == true then
					local boost = 1 + 999 / 100
					for _, key in ipairs({"progressefficiency", "trueprogressefficiency"}) do
						local applied, err = pcall(function()
							inst:AddModifier(key, "force_final", boost)
						end)
						if not applied then warn("[Arvane] Instant Reel V2 failed:", key, err) end
					end
				end
				if _G.Config.barSize == true then
					local applied, err = pcall(function()
						inst:AddModifier("barSize", "force_final", 1.0)
					end)
					if not applied then warn("[Arvane] Bar Size Full failed:", err) end
				end
				_G.LastCatchTick = tick()

				if fishingEnabled("InstantReel") or _G.Config.AutoPerfectCatch then
					local chance = type(_G.Config.PerfectCatchChance) == "number" and _G.Config.PerfectCatchChance
						or (type(_G.Config.perfectCastEnabled) == "number" and _G.Config.perfectCastEnabled or 100)
					inst.perfect = (math.random(100) <= chance)
					task.spawn(function()
						local char = LocalPlayer.Character
						if not char then return end
						if not char:GetAttribute("Reeling") then
							local t, reeling = 0, false
							local conn = char:GetAttributeChangedSignal("Reeling"):Connect(function() reeling = char:GetAttribute("Reeling") end)
							while not reeling and t < 3 do task.wait(0.05); t += 0.05 end
							conn:Disconnect()
						end
						if not inst.ready then
							local t, ready = 0, false
							if inst.OnReady then
								local conn = inst.OnReady:Connect(function() ready = true end)
								while not ready and t < 3 do task.wait(0.05); t += 0.05 end
								conn:Disconnect()
							else
								while not inst.ready and t < 3 do task.wait(0.05); t += 0.05 end
							end
						end
						if fishingEnabled("InstantReel") then
							task.wait(0.28)
							inst.active = true; inst.ready = true; inst.progress = 100
							pcall(function()
								_G.LocalFishCaught = (_G.LocalFishCaught or 0) + 1
								_G.LocalCurrentStreak = (_G.LocalCurrentStreak or 0) + 1
								if inst.perfect then _G.LocalPerfectCatches = (_G.LocalPerfectCatches or 0) + 1 end
								if typeof(inst.Finish) == "function" then inst:Finish(true)
								elseif typeof(inst.EndMinigame) == "function" then inst:EndMinigame(true)
								elseif inst.OnReelFinished then inst.OnReelFinished:Fire(true) end
							end)
							task.wait(0.05)
							if _G.ReelStartTick == myTick then
								_G.IsReeling = false; _G.LastCatchTick = 0
								if _G.ResetAutoCastState then pcall(_G.ResetAutoCastState, true) end
							end
							return
						end
						if _G.ReelStartTick == myTick then _G.IsReeling = false end
					end)
					return inst
				end

				if _G.ReelStartTick == myTick then _G.IsReeling = false end
				return inst
			end

			task.spawn(function()
				while true do
					task.wait(5)
					if _G.IsReeling and _G.ReelStartTick and (tick() - _G.ReelStartTick > 10) then
						_G.IsReeling = false; _G.LastCatchTick = 0
						if _G.ResetAutoCastState then pcall(_G.ResetAutoCastState, true) end
					end
				end
			end)
		end)
	end

	-- Only custom signal wrappers can expose Fire. A Roblox connection cannot.
	type SignalWrapper = {Fire: (SignalWrapper, ...any) -> ()}
	local function fireConnection(connection: RBXScriptConnection | SignalWrapper, ...)
		if typeof(connection) == "RBXScriptConnection" then return end
		if type(connection.Fire) == "function" then connection:Fire(...) end
	end

	-- AutoShake
	do
		task.spawn(function()
			while task.wait(0.01) do
				if fishingEnabled("AutoShake") then
					local pg = player:FindFirstChild("PlayerGui")
					local shakeui = pg and pg:FindFirstChild("shakeui")
					local safezone = shakeui and shakeui:FindFirstChild("safezone")
					if safezone then
						for _, btn in ipairs(safezone:GetChildren()) do
							if (btn:IsA("ImageButton") or btn:IsA("TextButton")) and btn.Visible then
								pcall(function()
									if getconnections then
										for _, conn in ipairs(getconnections(btn.MouseButton1Click)) do pcall(fireConnection, conn) end
										for _, conn in ipairs(getconnections(btn.Activated)) do pcall(fireConnection, conn) end
									elseif firesignal then
										firesignal(btn.MouseButton1Click); firesignal(btn.Activated)
									end
								end)
							end
						end
					end
				end
			end
		end)
	end

	-- AutoMinigame (Nuke)
	do
		type UpvalueSetter = (target: (...any) -> ...any, index: number, value: number) -> ()
		local AutoNukeEnabled = false
		local function pressButton(btn)
			if not btn then return end
			pcall(function()
				local mockInput = { UserInputType = Enum.UserInputType.MouseButton1 }
				if firesignal then
					pcall(function() firesignal(btn.Activated, mockInput) end)
					pcall(function() firesignal(btn.Activated) end)
					pcall(function() firesignal(btn.MouseButton1Click) end)
				end
				if getconnections then
					for _, c in pairs(getconnections(btn.Activated)) do pcall(fireConnection, c, mockInput) end
					for _, c in pairs(getconnections(btn.MouseButton1Click)) do pcall(fireConnection, c) end
				end
			end)
		end
		task.spawn(function()
			while true do
				task.wait(1)
				local candidate = AutoNukeEnabled and debug and rawget(debug, "setupvalue")
				if type(candidate) == "function" and getgc and debug.info then
					local setUpvalue = candidate :: UpvalueSetter
					pcall(function()
						for _, v in pairs(getgc(true)) do
							if type(v) == "function" and debug.info(v, "n") == "LoopMinigame" then
								while AutoNukeEnabled do
									if not pcall(function() setUpvalue(v, 13, workspace:GetServerTimeNow() - 10) end) then break end
									task.wait(0.05)
								end
							end
						end
					end)
				end
			end
		end)
		task.spawn(function()
			while true do
				task.wait()
				if AutoNukeEnabled then
					pcall(function()
						local pg = player:FindFirstChild("PlayerGui")
						local nukeGui = pg and pg:FindFirstChild("NukeMinigame")
						if nukeGui and nukeGui.Enabled then
							local center = nukeGui:FindFirstChild("Center")
							local marker = center and center:FindFirstChild("Marker")
							local pointer = marker and marker:FindFirstChild("Pointer")
							local frame = pointer and (pointer:FindFirstChild("Frame") or pointer)
							local leftBtn = center and center:FindFirstChild("Left")
							local rightBtn = center and center:FindFirstChild("Right")
							if pointer then
								local rot = pointer.Rotation
								if rot == 0 and frame then rot = frame.AbsoluteRotation end
								if rot < -5 then pressButton(rightBtn) elseif rot > 5 then pressButton(leftBtn) end
							end
						end
					end)
				end
			end
		end)
		_G.SetNukeEnabled = function(state) AutoNukeEnabled = state end
	end

	-- AutoBuyRod
	do
		local function triggerPrompt(prompt)
			pcall(function()
				if fireproximityprompt then
					fireproximityprompt(prompt)
				elseif prompt.InputHoldBegin and prompt.InputHoldEnd then
					prompt:InputHoldBegin()
					task.wait(prompt.HoldDuration or 0.1)
					prompt:InputHoldEnd()
				end
			end)
		end

		task.spawn(function()
			while true do
				task.wait(10)
				if _G.Config and _G.Config.AutoBuyRod then
					pcall(function()
						local hrp = characterRoot(player.Character)
						if hrp then
							for _, p in ipairs(workspace:GetDescendants()) do
								if p:IsA("ProximityPrompt") and (p.ActionText:lower():find("rod") or p.ActionText:lower():find("buy")) then
									local parent = p.Parent
									if not parent then continue end
									local part = parent:IsA("BasePart") and parent or parent:FindFirstChildWhichIsA("BasePart")
									if part and (hrp.Position - part.Position).Magnitude <= (p.MaxActivationDistance + 5) then
										triggerPrompt(p)
									end
								end
							end
						end
						local ev = ReplicatedStorage:FindFirstChild("events")
						local rem = ev and (ev:FindFirstChild("buyrod") or ev:FindFirstChild("Purchase"))
						if rem and rem:IsA("RemoteFunction") then rem:InvokeServer()
						elseif rem and rem:IsA("RemoteEvent") then rem:FireServer() end
					end)
				end
			end
		end)
	end
end

-- ===== ARVANE UI =====
local rgb, px, dim = Color3.fromRGB, UDim2.fromOffset, UDim2.new
local center = Vector2.new(0.5, 0.5)
local full = UDim2.fromScale(1, 1)
local bold, medium, regular = Enum.Font.GothamBold, Enum.Font.GothamMedium, Enum.Font.Gotham
local C = {
	base = rgb(12, 15, 23), bar = rgb(17, 21, 31), card = rgb(24, 29, 42),
	hover = rgb(34, 41, 58), line = rgb(44, 51, 68), muted = rgb(166, 176, 198),
	picked = rgb(137, 195, 255),
	text = rgb(241, 245, 255), dark = rgb(9, 15, 28), red = rgb(255, 128, 139),
	green = rgb(86, 224, 175),
}
local accent = rgb(107, 170, 255)
local settings = {Notifikasi = true, Suara = false, Animasi = true, AntiAFK = true}
local connections, syncRefreshers = {}, {}
local currentPage, minimized, confirming, disposed = nil, false, false, false

local function applyProperties(obj, props)
	for key, value in pairs(props) do obj[key] = value end
end

-- Keep the concrete class inferred by Instance.new at each call site.
local function configure<T>(obj: T & Instance, parent: Instance, props: {[string]: unknown}): T
	applyProperties(obj, props)
	obj.Parent = parent
	return obj
end

local gui = configure(Instance.new("ScreenGui"), playerGui, {
	Name = "ArvaneUI", ResetOnSpawn = false, ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
})

local uiAction = configure(Instance.new("BindableEvent"), gui, {Name = "Action"})

local function listen(signal, handler)
	table.insert(connections, signal:Connect(handler))
end
gui.Destroying:Connect(function()
	disposed = true
	for _, conn in ipairs(connections) do conn:Disconnect() end
end)

local function animate(obj, props, duration)
	if not settings.Animasi then
		applyProperties(obj, props)
		return
	end
	Tweens:Create(obj, TweenInfo.new(duration or 0.15, Enum.EasingStyle.Quart), props):Play()
end

local function round(obj, radius) configure(Instance.new("UICorner"), obj, {CornerRadius = UDim.new(0, radius)}) end
local function outline(obj, color, transparency, thickness): UIStroke
	return configure(Instance.new("UIStroke"), obj, {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = thickness or 1,
		Color = color or C.line, Transparency = transparency or 0,
	})
end
local function rect(parent, name, pos, size, color, radius): Frame
	local f = configure(Instance.new("Frame"), parent, {
		Name = name, Position = pos, Size = size, BorderSizePixel = 0,
		BackgroundTransparency = color and 0 or 1, BackgroundColor3 = color or C.text,
	})
	if radius then round(f, radius) end
	return f
end
local function label(parent, text, pos, size, fontSize, color, font): TextLabel
	return configure(Instance.new("TextLabel"), parent, {
		Name = "Label", Position = pos, Size = size, BackgroundTransparency = 1,
		Text = text, TextSize = fontSize, TextColor3 = color or C.text, Font = font or medium,
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
	})
end
local function button(parent, name, pos, size, color, radius): TextButton
	local b = configure(Instance.new("TextButton"), parent, {
		Name = name, Position = pos, Size = size, Text = "", AutoButtonColor = false,
		BorderSizePixel = 0, BackgroundTransparency = color and 0 or 1,
		BackgroundColor3 = color or C.card,
	})
	if radius then round(b, radius) end
	return b
end
local function hover(b, normal, over)
	local function enter() animate(b, {BackgroundColor3 = over}) end
	local function leave() animate(b, {BackgroundColor3 = normal}) end
	b.MouseEnter:Connect(enter); b.MouseLeave:Connect(leave)
	b.SelectionGained:Connect(enter); b.SelectionLost:Connect(leave)
end
local function action(parent, text, pos, size, callback)
	local b = button(parent, text, pos, size, accent, 9)
	local title = label(b, text, px(0, 0), full, 13, C.dark, bold)
	title.TextXAlignment = Enum.TextXAlignment.Center
	b.AutoButtonColor = true
	b.Activated:Connect(callback)
	return b
end

local function icon(parent, kind, pos, color)
	local root = rect(parent, kind, pos, px(20, 20))
	root.AnchorPoint = center
	local function part(x, y, w, h, angle, hollow)
		local p = rect(root, "Ink", px(x, y), px(w, h), color or accent, 20)
		p.AnchorPoint, p.Rotation = center, angle or 0
		if hollow then
			p.BackgroundTransparency = 1
			outline(p, color or accent, 0, 1.7)
		end
	end
	if kind == "Arvane" then part(6, 10, 4, 20, 24); part(14, 10, 4, 20, -24); part(11, 14, 7, 3, -20)
	elseif kind == "Home" then part(6, 6, 12, 2, -38); part(14, 6, 12, 2, 38); part(4, 13, 2, 10); part(16, 13, 2, 10); part(10, 17, 14, 2); part(10, 15, 2, 5)
	elseif kind == "Main" then for _, x in ipairs({5.5, 14.5}) do for _, y in ipairs({5.5, 14.5}) do part(x, y, 6, 6) end end
	elseif kind == "Misc" then part(10, 6, 17, 2); part(10, 14, 17, 2); part(7, 6, 4, 7); part(13, 14, 4, 7)
	elseif kind == "About" then part(10, 10, 16, 16, 0, true); part(10, 12, 2, 6); part(10, 6, 2.5, 2.5)
	elseif kind == "Player" then part(10, 5.5, 7, 7, 0, true); part(10, 15, 14, 6, 0, true)
	elseif kind == "Search" then part(8, 8, 12, 12, 0, true); part(15, 15, 9, 2, 45)
	elseif kind == "Coordinates" or kind == "Teleport" then part(10, 10, 13, 13, 0, true); part(10, 10, 3, 3); for _, v in ipairs({2, 18}) do part(v, 10, 4, 2); part(10, v, 2, 4) end
	elseif kind == "Chevron" then part(10, 8, 9, 2, 45); part(10, 13, 9, 2, -45)
	elseif kind == "Close" then part(10, 10, 15, 2, 45); part(10, 10, 15, 2, -45)
	elseif kind == "Minimize" then part(10, 10, 13, 2)
	end
	return root
end

local function brandTitle(parent, pos, height, fontSize)
	local orange = rgb(255, 145, 45)
	local row = rect(parent, "ARVANE X MAJESTY", pos, px(0, height))
	row.AutomaticSize = Enum.AutomaticSize.X
	configure(Instance.new("UIListLayout"), row, {
		FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center, Padding = UDim.new(0, 5),
	})
	local function word(text, order, color)
		local item = label(row, text, px(0, 0), px(0, height), fontSize, color, bold)
		item.Name, item.LayoutOrder = text, order
		item.AutomaticSize, item.TextTruncate = Enum.AutomaticSize.X, Enum.TextTruncate.None
		return item
	end
	word("ARVANE", 1, accent)
	local cross = word("X", 2, Color3.new(1, 1, 1))
	configure(Instance.new("UIGradient"), cross, {
		Rotation = 0,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, accent), ColorSequenceKeypoint.new(0.2, accent),
			ColorSequenceKeypoint.new(0.8, orange), ColorSequenceKeypoint.new(1, orange),
		}),
	})
	word("MAJESTY", 3, orange)
end

local area = rect(gui, "SafeArea", px(0, 0), full)

-- A sibling of the window stays visible while the panel is minimized.
local function setupErrorBadges()
	local textService = game:GetService("TextService")
	local width, maxHeight = 352, 128
	local layer = rect(area, "ErrorBadges", px(0, 0), px(0, 0))
	layer.ZIndex = 20
	local scale = configure(Instance.new("UIScale"), layer, {Scale = 1})
	local badges = {}
	local available = math.huge
	local function arrange()
		local offset = 0
		for i, badge in ipairs(badges) do
			local height = badge.card.Size.Y.Offset
			if i > 2 or (i > 1 and offset + height > available) then
				while #badges >= i do
					local oldest = table.remove(badges)
					oldest.card:Destroy()
				end
				break
			end
			animate(badge.card, {Position = px(0, -offset)}, 0.18)
			offset += height + 8
		end
	end
	local function resize()
		local size = area.AbsoluteSize
		if size.X < 1 or size.Y < 1 then return end
		-- Keep the level and currency HUD below the notifications.
		local bottom = math.min(144, math.floor(size.Y * 0.24))
		local space = size.Y - bottom - 12
		layer.Position = dim(1, -12, 1, -bottom)
		scale.Scale = math.max(0.1, math.min(1, (size.X - 24) / width, space / maxHeight))
		available = space / scale.Scale
		arrange()
	end
	local function dismiss(index)
		local badge = table.remove(badges, index)
		if badge then badge.card:Destroy() end
	end
	local function clear()
		while #badges > 0 do dismiss(#badges) end
	end
	listen(area:GetPropertyChangedSignal("AbsoluteSize"), resize)
	resize()
	listen(RunService.Heartbeat, function(dt)
		if #badges == 0 then return end
		local count = #badges
		for i = count, 1, -1 do
			local badge = badges[i]
			badge.remaining -= dt
			if badge.remaining <= 0 then dismiss(i) end
		end
		if count ~= #badges then arrange() end
	end)
	local function show(title: string, message: string, detail: string?)
		if disposed or not settings.Notifikasi then return end
		local text = message:gsub("<.->", ""):gsub("%s+", " ")
		for i, badge in ipairs(badges) do
			if badge.title == title and badge.text == text then
				badge.count += 1
				badge.remaining = 5
				badge.heading.Text = title .. "  ×" .. badge.count
				badge.note.Text = detail or ""
				table.remove(badges, i)
				table.insert(badges, 1, badge)
				arrange()
				return
			end
		end
		local bounds = textService:GetTextSize(text, 13, regular, Vector2.new(width - 72, 200))
		local textHeight = math.clamp(bounds.Y + 3, 19, 64)
		local height = textHeight + (detail and 64 or 46)
		local card = rect(layer, "ErrorBadge", px(width + 16, 0), px(width, height), C.card, 12)
		card.AnchorPoint = Vector2.new(1, 1)
		outline(card, C.red, 0.48, 1.5)
		local mark = rect(card, "Warning", px(13, 13), px(30, 30), rgb(73, 36, 50), 15)
		label(mark, "!", px(0, 0), full, 20, C.red, bold).TextXAlignment = Enum.TextXAlignment.Center
		local heading = label(card, title, px(54, 9), dim(1, -94, 0, 21), 14, C.text, bold)
		local body = label(card, text, px(54, 33), dim(1, -66, 0, textHeight), 13, C.text, regular)
		body.TextWrapped, body.TextYAlignment = true, Enum.TextYAlignment.Top
		local note = label(card, detail or "", px(54, height - 26), dim(1, -66, 0, 17), 11, C.muted)
		local close = button(card, "Dismiss", dim(1, -36, 0, 0), px(36, 36))
		icon(close, "Close", px(18, 18), C.muted)
		local badge = {card = card, title = title, text = text, heading = heading, note = note, count = 1, remaining = 5}
		close.Activated:Connect(function()
			local index = table.find(badges, badge)
			if index then dismiss(index); arrange() end
		end)
		table.insert(badges, 1, badge)
		arrange()
	end
	return show, clear
end
local notifyError, clearErrors = setupErrorBadges()

local anchor = rect(area, "Anchor", UDim2.fromScale(0.5, 0.5), px(720, 405))
anchor.AnchorPoint = center
local fit = configure(Instance.new("UIScale"), anchor, {Scale = 1})
local window = rect(anchor, "Window", UDim2.fromScale(0.5, 0.5), full, C.base, 16)
window.AnchorPoint, window.Active = center, true
local zoom = configure(Instance.new("UIScale"), window, {Scale = 1})
outline(window, rgb(62, 71, 92))
local panel = rect(window, "Panel", px(0, 0), full)
local top = rect(panel, "Titlebar", px(0, 0), dim(1, 0, 0, 48), C.bar, 16)
rect(top, "Fill", px(0, 22), dim(1, 0, 0, 26), C.bar)
rect(top, "Line", px(0, 47), dim(1, 0, 0, 1), C.line)
local handle = rect(top, "Drag", px(0, 0), dim(1, -94, 1, -1))
handle.Active = true
brandTitle(handle, px(46, 0), 48, 16)
local titleDivider = rect(handle, "Divider", px(230, 15), px(1, 18), C.line)
local pageTitle = label(handle, "", px(242, 0), px(92, 48), 13, C.muted)
local identity = rect(handle, "Profile", dim(1, -169, 0, 0), px(169, 48))
local userName = label(identity, "@" .. player.Name, px(131, 0), px(131, 48), 12, C.muted)
userName.AnchorPoint = Vector2.new(1, 0)
userName.TextXAlignment = Enum.TextXAlignment.Right
local avatar = configure(Instance.new("ImageLabel"), identity, {
	Name = "Avatar", Size = px(29, 29), Position = px(140, 9),
	BackgroundColor3 = C.hover, BorderSizePixel = 0,
	Image = "rbxthumb://type=AvatarHeadShot&id=" .. player.UserId .. "&w=150&h=150",
})
round(avatar, 16); outline(avatar)
local function windowButton(name, offset, tint, over)
	local b = button(top, name, dim(1, offset, 0, 4), px(40, 40), C.bar, 10)
	icon(b, name, px(20, 20), tint); hover(b, C.bar, over); return b
end
local hideBtn = windowButton("Minimize", -85, C.muted, C.hover)
local closeBtn = windowButton("Close", -44, C.red, rgb(64, 32, 45))

local nav = rect(panel, "Menu", px(0, 48), dim(0, 158, 1, -48))
local rule = rect(nav, "Line", dim(1, -1, 0, 10), dim(0, 1, 1, -20), C.line)
local content = rect(panel, "Content", px(172, 60), dim(1, -186, 1, -74))
local names = {"Home", "Main", "Teleport", "Misc", "About"}
local tabs = {}
local pages: {[string]: Frame | ScrollingFrame} = {}
type SubTab = {
	button: TextButton,
	title: TextLabel,
	dot: Frame,
	page: ScrollingFrame,
	update: () -> (),
}
local function submenu(items: {string})
	local entries: {[string]: SubTab} = {}
	return {names = items, selected = items[1], tabs = entries, searching = false}
end
local submenus = {
	Main = submenu({"Fishing", "Fishing Settings", "Automation"}),
	Teleport = submenu({"Player", "Area", "Island", "NPC"}),
}
local subnav = rect(nav, "Submenu", px(0, 0), px(0, 0))
subnav.Visible = false
local layoutNavigation, orbitTween, sliderInput, teleportSearch, drag

local function scrollPage(parent, name): ScrollingFrame
	local page = configure(Instance.new("ScrollingFrame"), parent, {
		Name = name, Size = full, BackgroundTransparency = 1, BorderSizePixel = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y, ScrollBarThickness = 3, ScrollBarImageColor3 = accent,
		CanvasSize = px(0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false,
	})
	return page
end
local coordinates = scrollPage(content, "Coordinates")

local function syncOrbit()
	if settings.Animasi and pages.Home.Visible and not minimized and not confirming then
		orbitTween:Play()
	else
		orbitTween:Pause()
	end
end

local function showPage(name, target)
	if confirming or disposed or minimized then return end
	sliderInput = nil
	if teleportSearch.Text ~= "" then teleportSearch.Text = "" end
	currentPage = name
	local menu = submenus[name]
	local showCoordinates = name == "Teleport" and target == "Coordinates"
	if menu and target then
		menu.selected = showCoordinates and "Player" or target
	end
	coordinates.Visible = showCoordinates
	pageTitle.Text = showCoordinates and "Coordinates" or name
	for key, page in pairs(pages) do
		page.Visible = key == name and not showCoordinates
		tabs[key].update()
	end
	for parent, group in pairs(submenus) do
		for key, item in pairs(group.tabs) do
			item.button.Visible = parent == name
			item.page.Visible = pages[parent].Visible and key == group.selected
			item.update()
		end
	end
	local active = menu and menu.tabs[menu.selected].page or pages[name]
	if showCoordinates then active = coordinates end
	if active:IsA("ScrollingFrame") then active.CanvasPosition = Vector2.zero end
	layoutNavigation()
	syncOrbit()
end

for i, name in ipairs(names) do
	if submenus[name] or name == "About" then
		local container = rect(content, name, px(0, 0), full)
		container.Visible = false
		pages[name] = container
	else
		pages[name] = scrollPage(content, name)
	end
	local tab = button(nav, name, px(10, 12 + (i - 1) * 46), dim(1, -20, 0, 42), C.base, 9)
	local marker = rect(tab, "Selected", dim(0, 0, 0.5, -9), px(3, 18), accent, 3)
	local glyph = icon(tab, name, dim(0, 22, 0.5, 0), C.text)
	local title = label(tab, name, px(43, 0), dim(1, -44, 1, 0), 13, C.muted)
	local hovering = false
	local function update()
		local active = currentPage == name
		marker.Visible = active
		title.TextColor3 = active and accent or (hovering and C.text or C.muted)
		tab.BackgroundColor3 = active and C.base:Lerp(accent, 0.16) or (hovering and C.card or C.base)
	end
	tabs[name] = {button = tab, title = title, icon = glyph, marker = marker, update = update}
	update()
	tab.MouseEnter:Connect(function() hovering = true; update() end)
	tab.MouseLeave:Connect(function() hovering = false; update() end)
	tab.Activated:Connect(function() showPage(name) end)
end

local function addSubTab(parent, menu, name)
	local page = scrollPage(pages[parent], name)
	local b = button(subnav, name, px(0, 0), full, C.base, 7)
	local dot = rect(b, "Dot", dim(0, 7, 0.5, -2), px(4, 4), C.line, 3)
	local text = label(b, name, px(17, 0), dim(1, -18, 1, 0), 12)
	local over = false
	local function update()
		local active = menu.selected == name and not menu.searching
		dot.BackgroundColor3 = active and accent or C.line
		text.TextColor3 = active and accent or (over and C.text or C.muted)
		b.BackgroundColor3 = active and C.base:Lerp(accent, 0.10) or (over and C.card or C.base)
	end
	menu.tabs[name] = {button = b, title = text, dot = dot, page = page, update = update}
	update()
	b.MouseEnter:Connect(function() over = true; update() end)
	b.MouseLeave:Connect(function() over = false; update() end)
	b.Activated:Connect(function() showPage(parent, name) end)
end

for parent, menu in pairs(submenus) do
	menu.arrow = icon(tabs[parent].button, "Chevron", dim(1, -17, 0.5, 0), C.muted)
	configure(Instance.new("UIScale"), menu.arrow, {Scale = 0.74})
	for _, name in ipairs(menu.names) do
		addSubTab(parent, menu, name)
	end
end

-- Home and About share the same rounded blue banner.
local function makeBanner(parent, name, position)
	local card = rect(parent, name, position, dim(1, -5, 0, 150), Color3.new(1, 1, 1), 13)
	card.ClipsDescendants = true
	configure(Instance.new("UIGradient"), card, {
		Rotation = 10,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, rgb(12, 24, 42)),
			ColorSequenceKeypoint.new(0.4, rgb(12, 33, 68)),
			ColorSequenceKeypoint.new(0.78, rgb(18, 62, 130)),
			ColorSequenceKeypoint.new(1, rgb(9, 28, 57)),
		}),
	})
	outline(card, C.base:Lerp(accent, 0.37))
	return card
end

-- Home
local home = pages.Home
local banner = makeBanner(home, "Welcome", px(2, 2))
local system = rect(banner, "Orbit", dim(1, -111, 0.5, 0), px(180, 180))
system.AnchorPoint = center
local artScale = configure(Instance.new("UIScale"), system, {Scale = 1})

do
	local white = Color3.new(1, 1, 1)
	local tilt = math.rad(-23)
	local function disk(parent, name, x, y, diameter, color, transparency)
		local dot = rect(parent, name, px(x, y), px(diameter, diameter), color, diameter)
		dot.AnchorPoint, dot.BackgroundTransparency = center, transparency or 0
		return dot
	end
	for i, point in ipairs({
		{-97, -48}, {-113, 19}, {-81, 8}, {-67, -56}, {-24, -60}, {8, -70}, {41, -49}, {85, -6},
		{75, 18}, {23, 62}, {-71, 55}, {-52, 64}, {-115, 46}, {-101, -12}, {95, 60}, {97, -58},
	}) do
		disk(system, "Stardust", 90 + point[1], 90 + point[2], 1 + i % 2, rgb(188, 224, 255), 0.18 + i % 4 * 0.13)
	end
	for _, star in ipairs({{-92, 3, 10}, {56, -56, 12}, {25, 59, 8}}) do
		local x, y, length = 90 + star[1], 90 + star[2], star[3]
		disk(system, "Glow", x, y, length, accent, 0.89)
		rect(system, "Star", px(x, y), px(1, length), C.text).AnchorPoint = center
		rect(system, "Star", px(x, y), px(length - 2, 1), C.text).AnchorPoint = center
		disk(system, "Star", x, y, 3, white)
	end

	-- Paint once in planet radii. The ring's far side passes behind the sphere.
	local function paintPlanet(width, height)
		local pixels = buffer.create(width * height * 4)
		local unit = 200 / width / 47
		local sin, cos = math.sin(tilt), math.cos(tilt)
		local function byte(value) return math.clamp(math.round(value), 0, 255) end
		for row = 0, height - 1 do
			local y = (row + 0.5 - height / 2) * unit
			for col = 0, width - 1 do
				local x = (col + 0.5 - width / 2) * unit
				local u, v = x * cos + y * sin, y * cos - x * sin
				local radius = math.sqrt(x * x + y * y)
				local light = -0.65 * x - 0.67 * y
				local red, green, blue, alpha = 0, 0, 0, 0
				local cover = math.clamp(0.5 + (1 - radius) / unit, 0, 1)
				if cover < 1 then
					local haze = math.exp(math.min(0, 1 - radius) * 4.7)
					local sun = math.clamp(light, 0, 1)
					red, green, blue = 26 + 110 * haze * sun, 104 + 123 * haze * sun, 255
					alpha = haze * (0.34 + 0.54 * sun)
				end
				if cover > 0 then
					local z = math.sqrt(math.max(0, 1 - radius * radius))
					local latitude = v * 0.96 - z * 0.28
					local ripple = math.noise(u * 2, latitude * 8, z * 3)
					local band = latitude + 0.045 * ripple
					local clouds = math.noise(u * 4, band * 38, z * 4)
					local stripes = 0.55 + 0.21 * math.sin(band * 24) + 0.10 * math.sin(band * 62) + 0.28 * clouds
					local day = math.clamp(light + 0.40 * z + 0.12, 0, 1)
					local ice = day * day * stripes
					local edge = (1 - z) ^ 3
					alpha = cover + alpha * (1 - cover)
					local mix = cover / alpha
					red += (5 + 14 * day + 91 * ice + edge * (25 + 165 * day) - red) * mix
					green += (18 + 67 * day + 145 * ice + edge * (60 + 130 * day) - green) * mix
					blue += (51 + 147 * day + 110 * ice + edge * 172 - blue) * mix
				end

				if v > 0 or radius > 1 then
					local ring = math.sqrt(u * u + (v / 0.28) ^ 2)
					if ring > 1.15 and ring < 2.06 then
						local outer = ring > 1.78
						local dust = math.clamp(1 - math.abs(ring - 1.49) * 3.5, 0, 1)
						local line = math.max(0, 1 - math.abs(ring - 1.74) * 14, 1 - math.abs(ring - 1.93) * 14)
						local strength = math.max(line, dust * (0.98 + 0.11 * math.sin(ring * 72)))
						local front = math.clamp(v * 1.8 + 0.55, 0.25, 1)
						local warm = if outer then 0 else front
						local a = math.min(1, strength * front)
						alpha = a + alpha * (1 - a)
						if a > 0 then
							local mix = a / alpha
							red += (110 + 195 * warm + 72 * line - red) * mix
							green += (180 + 72 * line + 6 * warm - green) * mix
							blue += (255 - 171 * warm + 85 * line - blue) * mix
						end
					end
				end
				local offset = (row * width + col) * 4
				buffer.writeu8(pixels, offset, byte(red))
				buffer.writeu8(pixels, offset + 1, byte(green))
				buffer.writeu8(pixels, offset + 2, byte(blue))
				buffer.writeu8(pixels, offset + 3, byte(alpha * 255))
			end
		end
		return pixels
	end

	-- Keep the illustration local even when the client cannot allocate an EditableImage.
	local function drawWithFrames()
		local function ringHalf(front, radius, thickness, color)
			local segments = 22
			local function point(index)
				local angle = math.pi * (index / segments + (front and 0 or 1))
				local u, v = radius * math.cos(angle), radius * 0.28 * math.sin(angle)
				return u * math.cos(tilt) - v * math.sin(tilt), u * math.sin(tilt) + v * math.cos(tilt)
			end
			local x, y = point(0)
			for i = 1, segments do
				local nx, ny = point(i)
				local dx, dy = nx - x, ny - y
				-- Scale coordinates retain subpixel precision at the joins.
				local position = UDim2.fromScale(0.5 + (x + nx) / 360, 0.5 + (y + ny) / 360)
				local length = math.sqrt(dx * dx + dy * dy) + 1.5
				local face = math.sin((i - 0.5) * math.pi / segments)
				local tint = rgb(18, 62, 130):Lerp(color, if front then 0.58 + 0.42 * face else 0.52 - 0.32 * face)
				local segment = rect(system, "Ring", position, UDim2.fromScale(length / 180, thickness / 180), tint)
				segment.AnchorPoint = center
				segment.Rotation = math.deg(math.atan2(dy, dx))
				x, y = nx, ny
			end
		end
		for i = 1, 5 do
			disk(system, "Atmosphere", 90, 90, 94 + i * 8, accent, 0.92 + i * 0.012)
		end
		local function rings(front)
			ringHalf(front, 72, 4, rgb(255, 166, 68))
			ringHalf(front, 81, 2, rgb(255, 229, 161))
			ringHalf(front, 90, 1, rgb(159, 211, 255))
		end
		rings(false)
		local planet = disk(system, "Planet", 90, 90, 94, white)
		configure(Instance.new("UIGradient"), planet, {
			Rotation = 60,
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, rgb(200, 252, 255)),
				ColorSequenceKeypoint.new(0.22, rgb(110, 220, 255)),
				ColorSequenceKeypoint.new(0.29, rgb(49, 133, 234)),
				ColorSequenceKeypoint.new(0.34, rgb(87, 179, 255)),
				ColorSequenceKeypoint.new(0.46, rgb(24, 104, 216)),
				ColorSequenceKeypoint.new(0.50, rgb(45, 134, 241)),
				ColorSequenceKeypoint.new(0.67, rgb(6, 24, 71)),
				ColorSequenceKeypoint.new(0.82, rgb(5, 19, 48)),
				ColorSequenceKeypoint.new(1, rgb(36, 104, 206)),
			}),
		})
		outline(planet, accent, 0.35)
		rings(true)
	end

	local ok, ready = pcall(function()
		local size = Vector2.new(320, 256)
		local image = game:GetService("AssetService"):CreateEditableImage({Size = size})
		if not image then return end
		gui.Destroying:Connect(function() image:Destroy() end)
		image:WritePixelsBuffer(Vector2.zero, size, paintPlanet(size.X, size.Y))
		configure(Instance.new("ImageLabel"), system, {
			Name = "Planet", AnchorPoint = center, Position = px(90, 90), Size = px(200, 160),
			BackgroundTransparency = 1, ImageContent = Content.fromObject(image),
		})
		return true
	end)
	if not ok or not ready then drawWithFrames() end

	-- Only the moon moves. The planet and rings never need to be repainted.
	local orbit = rect(system, "MoonOrbit", px(0, 0), full)
	disk(orbit, "Glow", 146, 135, 22, rgb(255, 180, 80), 0.91)
	local moon = disk(orbit, "Moon", 146, 135, 16, white)
	configure(Instance.new("UIGradient"), moon, {
		Rotation = 54,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, rgb(255, 245, 202)),
			ColorSequenceKeypoint.new(0.42, rgb(255, 173, 84)),
			ColorSequenceKeypoint.new(1, rgb(113, 56, 33)),
		}),
	})
	orbitTween = Tweens:Create(orbit, TweenInfo.new(42, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1), {Rotation = 360})
	gui.Destroying:Connect(function() orbitTween:Cancel() end)
end

label(banner, "Welcome,", dim(0, 18, 0.5, -43), dim(1, -138, 0, 20), 14, C.text, regular)
local greeting = label(banner, player.DisplayName, dim(0, 17, 0.5, -22), dim(1, -190, 0, 38), 26, C.text, bold)
rect(banner, "Online", dim(0, 19, 0.5, 30), px(7, 7), C.green, 4)
local population = label(banner, "", dim(0, 33, 0.5, 22), dim(1, -148, 0, 22), 12, rgb(209, 220, 241))
local quickTitle = label(home, "Teleport", px(3, 168), dim(1, -6, 0, 22), 15, C.text, bold)
local shortcuts, shortcutIcons = {}, {}
for i, kind in ipairs({"Player", "Coordinates"}) do
	local b = button(home, kind, dim((i - 1) * 0.5, i == 1 and 2 or 5, 0, 200), dim(0.5, -8, 0, 96), C.card, 12)
	outline(b); hover(b, C.card, C.hover)
	local tile = rect(b, "Symbol", px(11, 10), px(36, 36), accent, 11); tile.BackgroundTransparency = 0.87
	icon(tile, kind, UDim2.fromScale(0.5, 0.5)); shortcutIcons[kind] = tile
	icon(b, "Chevron", dim(1, -21, 0, 23), C.muted)
	label(b, kind == "Player" and "To player" or "To coordinates", dim(0, 13, 1, -34), dim(1, -20, 0, 23), 14, C.text, bold)
	shortcuts[kind] = b
end

-- Shared search across all teleport destinations.
local teleportMenu = submenus.Teleport
local searchBar = rect(pages.Teleport, "SearchBar", px(3, 2), dim(1, -10, 0, 40), C.card, 10)
local searchBorder = outline(searchBar)
icon(searchBar, "Search", dim(0, 21, 0.5, 0), C.muted)
teleportSearch = configure(Instance.new("TextBox"), searchBar, {
	Name = "Search", Position = px(40, 0), Size = dim(1, -80, 1, 0), BackgroundTransparency = 1,
	Text = "", PlaceholderText = "Search player, NPC, or location", PlaceholderColor3 = C.muted,
	TextColor3 = C.text, Font = medium, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left,
	ClearTextOnFocus = false, ClipsDescendants = true,
})
teleportSearch.Focused:Connect(function() searchBorder.Color = accent end)
teleportSearch.FocusLost:Connect(function() searchBorder.Color = C.line end)
local clearSearch = button(searchBar, "Clear search", dim(1, -40, 0, 0), px(40, 40), C.card, 10)
icon(clearSearch, "Close", UDim2.fromScale(0.5, 0.5), C.muted)
hover(clearSearch, C.card, C.hover)
clearSearch.Visible = false
clearSearch.Activated:Connect(function() teleportSearch.Text = "" end)

local searchResults = scrollPage(pages.Teleport, "SearchResults")
searchResults.Position, searchResults.Size = px(0, 52), dim(1, 0, 1, -52)
searchResults.AutomaticCanvasSize = Enum.AutomaticSize.None
for _, item in pairs(teleportMenu.tabs) do
	item.page.Position, item.page.Size = searchResults.Position, searchResults.Size
end
local noResults = label(searchResults, "No destinations found.", px(3, 0), dim(1, -10, 0, 44), 13, C.muted)
noResults.TextXAlignment = Enum.TextXAlignment.Center

-- Teleport Player & Coordinates
local people = submenus.Teleport.tabs.Player.page
shortcuts.Player.Activated:Connect(function() showPage("Teleport", "Player") end)
shortcuts.Coordinates.Activated:Connect(function() showPage("Teleport", "Coordinates") end)

local function sectionTitle(parent, text, width)
	return label(parent, text, px(3, 3), dim(1, width or -10, 0, 32), 16, C.text, bold)
end
sectionTitle(people, "Teleport to player", -130)
local playerStatus = label(people, "Select a player.", px(3, 41), dim(1, -118, 0, 26), 13, C.muted)
action(people, "Coordinates", dim(1, -105, 0, 40), px(100, 30), function()
	showPage("Teleport", "Coordinates")
end)
playerStatus.TextWrapped = true
local playerListFrame = rect(people, "Players", px(3, 74), dim(1, -10, 0, 0))
local empty = label(playerListFrame, "No other players here.", px(1, 0), dim(1, -2, 0, 40), 13, C.muted)
local coordPanel = rect(coordinates, "Body", px(3, 49), dim(1, -10, 0, 134))
sectionTitle(coordinates, "Coordinates", -112)
action(coordinates, "Back", dim(1, -105, 0, 2), px(100, 36), function() showPage("Teleport", "Player") end)
local coordStatus = label(coordPanel, "", px(1, 94), dim(1, -2, 0, 36), 12, C.muted)
coordStatus.TextWrapped = true

local function setStatus(output, message, good)
	if good == false then notifyError("Teleport", message) end
	output.Text = good and not settings.Notifikasi and "" or message
	output.TextColor3 = good and accent or C.muted
	local parent = output.Parent
	if output ~= coordStatus and parent and parent:IsA("ScrollingFrame") then parent.CanvasPosition = Vector2.zero end
end

local function selectPlayer(target)
	if target.Parent ~= Players then
		setStatus(playerStatus, "That player left the server.", false)
		return
	end
	local hrp = characterRoot(target.Character)
	local myHRP = characterRoot(player.Character)
	if not hrp or not myHRP then
		setStatus(playerStatus, "Character not ready.", false)
		return
	end
	myHRP.AssemblyLinearVelocity = Vector3.zero
	myHRP.CFrame = CFrame.new(hrp.Position + Vector3.new(0, 3, 0))
	setStatus(playerStatus, "Teleported to @" .. target.Name, true)
	uiAction:Fire("TeleportPlayer", target)
end

local function choiceRow(parent, name, text, y, onSelect, mode)
	local b = button(parent, name, px(0, y), dim(1, 0, 0, 44), C.card, 9)
	b.Activated:Connect(onSelect)
	local showCategory = mode == "Search"
	local title = label(b, text, px(12, 0), dim(1, showCategory and -88 or -46, 1, 0), 13)
	local category
	if showCategory then
		category = label(b, "", dim(1, -80, 0, 0), px(48, 44), 12, accent)
		category.TextXAlignment = Enum.TextXAlignment.Right
	end
	local arrow = icon(b, "Chevron", dim(1, -18, 0.5, 0), C.muted)
	if mode ~= "Picker" then
		hover(b, C.card, C.hover)
		return b, title, category, nil
	end

	local border = outline(b, C.picked, 0, 2)
	local check = label(b, "✓", dim(1, -33, 0, 0), dim(0, 30, 1, 0), 17, C.picked, bold)
	check.Name, check.TextXAlignment = "Checkmark", Enum.TextXAlignment.Center
	local hovered, focused = false, false
	local function paint()
		b.BackgroundColor3 = (hovered or focused) and C.hover or C.card
	end
	b.MouseEnter:Connect(function() hovered = true; paint() end)
	b.MouseLeave:Connect(function() hovered = false; paint() end)
	b.SelectionGained:Connect(function() focused = true; paint() end)
	b.SelectionLost:Connect(function() focused = false; paint() end)
	local function setPicked(picked: boolean)
		check.Visible, arrow.Visible = picked, not picked
		border.Enabled = picked
		title.Font = picked and bold or medium
	end
	return b, title, category, setPicked
end

-- NPCs, search results and Automation options reuse rows as the list scrolls.
local function scrollingChoices(page, offset, mode)
	local showCategory = mode == "Search"
	page.AutomaticCanvasSize = Enum.AutomaticSize.None
	local body = rect(page, "Destinations", px(3, offset), dim(1, -10, 0, 0))
	local items, pool, stride, first, visibleRows = {}, {}, 50, 0, 0
	local function createRow(slot)
		local row = {}
		row.button, row.title, row.tag, row.setPicked = choiceRow(body, "", "", 0, function()
			if slot > visibleRows then return end
			local choice = items[first + slot - 1]
			if not choice then return end
			if showCategory then showPage("Teleport", choice.category) end
			choice.onSelect()
		end, mode)
		row.location = label(row.button, "", px(12, 23), dim(1, -44, 0, 17), 12, C.text)
		row.gps = label(row.button, "", px(12, 40), dim(1, -44, 0, 16), 11, C.muted)
		return row
	end
	local function refresh()
		-- Both positions are screen pixels. Convert their difference back to unscaled UI units.
		local scroll = (page.AbsolutePosition.Y - body.AbsolutePosition.Y) / fit.Scale
		local start = math.max(1, math.floor(scroll / stride))
		-- Keep a small buffer above and below the viewport as the window grows.
		local rows = math.max(10, math.ceil(page.AbsoluteSize.Y / fit.Scale / stride) + 3)
		if start == first and rows == visibleRows then return end
		first, visibleRows = start, rows
		for slot = 1, math.max(#pool, math.min(rows, #items)) do
			local index = first + slot - 1
			local choice, row = slot <= rows and items[index], pool[slot]
			if choice then
				if not row then row = createRow(slot); pool[slot] = row end
				local detailed = choice.location ~= nil
				local height = stride - 6
				row.button.Name, row.button.Visible = choice.name, true
				row.button.Position, row.button.Size = px(0, (index - 1) * stride), dim(1, 0, 0, height)
				row.title.Text = choice.text
				row.title.Size = dim(1, showCategory and -88 or -46, 0, detailed and 26 or height)
				if row.setPicked then row.setPicked(choice.picked) end
				if row.tag then
					row.tag.Text, row.tag.Size = choice.category, px(48, detailed and 26 or height)
				end
				row.location.Visible, row.gps.Visible = detailed, detailed
				if detailed then
					row.location.Text, row.gps.Text = choice.location, choice.gps
					row.gps.TextColor3 = choice.checkGPS and rgb(255, 195, 104) or C.muted
				end
			elseif row then
				row.button.Visible = false
			end
		end
	end
	page:GetPropertyChangedSignal("CanvasPosition"):Connect(refresh)
	page:GetPropertyChangedSignal("AbsoluteSize"):Connect(refresh)
	body:GetPropertyChangedSignal("AbsolutePosition"):Connect(refresh)
	fit:GetPropertyChangedSignal("Scale"):Connect(refresh)
	return function(entries, keepScroll)
		items = entries
		stride = 50
		for _, choice in ipairs(items) do
			if choice.location then stride = 66; break end
		end
		body.Size = dim(1, -10, 0, #items * stride)
		page.CanvasSize = px(0, offset + #items * stride)
		if not keepScroll then page.CanvasPosition = Vector2.zero end
		first = 0
		refresh()
	end
end
local showMatches = scrollingChoices(searchResults, 0, "Search")

local function searchKey(text)
	return (text:lower():gsub("[%s'%-]", ""))
end

local choices = {}
local function addTeleportChoice(category, parent, name, text, y, onSelect)
	local row = choiceRow(parent, name, text, y, onSelect, "Destination")
	choices[row] = {
		category = category, name = name, text = text,
		key = searchKey(text), onSelect = onSelect,
	}
	return row
end

local function updateSearch(keepScroll)
	local query = searchKey(teleportSearch.Text)
	local searching = query ~= ""
	teleportMenu.searching = searching
	clearSearch.Visible = teleportSearch.Text ~= ""
	searchResults.Visible = searching
	for name, item in pairs(teleportMenu.tabs) do
		item.page.Visible = pages.Teleport.Visible and not searching and name == teleportMenu.selected
		item.update()
	end
	if not searching then return end

	local matches, terms = {}, {}
	for part in teleportSearch.Text:gmatch("%S+") do
		local term = searchKey(part)
		if term ~= "" and term ~= "npc" and term ~= "npcs" then table.insert(terms, term) end
	end
	for _, choice in pairs(choices) do
		local match = choice.key:find(query, 1, true)
		if not match and choice.location then
			match = true
			for _, term in ipairs(terms) do
				if not choice.searchText:find(term, 1, true) then match = false; break end
			end
		end
		if match then table.insert(matches, choice) end
	end
	table.sort(matches, function(a, b)
		if (a.key == query) ~= (b.key == query) then return a.key == query end
		if a.key ~= b.key then return a.key < b.key end
		return (a.index or 0) < (b.index or 0)
	end)
	noResults.Visible = #matches == 0
	showMatches(matches, keepScroll)
end
teleportSearch:GetPropertyChangedSignal("Text"):Connect(updateSearch)

local rows = {}
local function refreshPlayers(leaving)
	local others = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= player and p ~= leaving then table.insert(others, p) end
	end
	table.sort(others, function(a, b) return a.Name:lower() < b.Name:lower() end)
	for p, row in pairs(rows) do
		if p == leaving or p.Parent ~= Players then
			choices[row] = nil
			row:Destroy(); rows[p] = nil
		end
	end
	for i, p in ipairs(others) do
		if not rows[p] then
			local text = p.DisplayName .. "  (@" .. p.Name .. ")"
			rows[p] = addTeleportChoice("Player", playerListFrame, p.Name, text, 0, function() selectPlayer(p) end)
		end
		rows[p].Position = px(0, (i - 1) * 50)
	end
	population.Text = #others == 0 and "1 player online" or (#others + 1) .. " players online"
	empty.Visible = #others == 0
	playerListFrame.Size = dim(1, -10, 0, math.max(1, #others) * 50)
	if teleportMenu.searching then updateSearch(true) end
end
action(people, "Refresh list", dim(1, -126, 0, 2), px(120, 38), function()
	refreshPlayers()
	setStatus(playerStatus, "Player list updated.", nil)
end)
listen(Players.PlayerAdded, function() refreshPlayers() end)
listen(Players.PlayerRemoving, refreshPlayers)
refreshPlayers()

local function teleportToCoordinates(x, y, z, output, message)
	local hrp = characterRoot(player.Character)
	if not hrp then
		setStatus(output, "Waiting for your character to spawn.", false)
		return
	end
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.CFrame = CFrame.new(x, y, z)
	setStatus(output, message, true)
	uiAction:Fire("Coordinates", x, y, z)
end

local function addDestinations(category, destinations)
	local page = submenus.Teleport.tabs[category].page
	sectionTitle(page, "Teleport " .. category)
	local status = label(page, "", px(3, 37), dim(1, -12, 0, 26), 13, C.muted)
	local list = rect(page, "Destinations", px(3, 68), dim(1, -10, 0, #destinations * 50))
	for i, destination in ipairs(destinations) do
		local name, x, y, z = table.unpack(destination)
		addTeleportChoice(category, list, name, name, (i - 1) * 50, function()
			teleportToCoordinates(x, y, z, status, "Teleported to " .. name)
		end)
	end
end

-- Locations from Modules/TeleportZone.lua plus the Skycrest zone center from Locations-5356.json.
addDestinations("Area", {
	{"Aether", -110, -500, 1040},
	{"Ancient Archives", 5740, 135, 420},
	{"Atlantis", -4300, -580, 1800},
	{"Azure Lagoon", 1310, 80, 2113},
	{"Brine Pool", -1800, -140, -3300},
	{"Carrot Garden", 415, 133, 275},
	{"Crimson Cavern", -1035, -360, -4800},
	{"Crystal Cove", 1364, -612, 2472},
	{"Cults Curse", 655, 2130, 16984},
	{"Desolate Deep", -1650, -215, -2850},
	{"Desolate Pocket", -1650, -215, -2850},
	{"Drylands", -23525, 2630, -5750},
	{"Forsaken Veil", -2620, 133, 1540},
	{"Gilded Arch", 450, 90, 2850},
	{"Grand Reef", -3530, 130, 550},
	{"Haddock Rock", -530, 125, -420},
	{"Harvesters Spike", -1260, 134, 1570},
	{"Keepers Altar", 1300, -805, -280},
	{"Luminescent Cavern", -1013, -313, -4038},
	{"Mariana's Veil", -1500, 125, 530},
	{"Oil Rig", -2450, 135, -1450},
	{"Personal Aquarium", 3699, 4252, 2999},
	{"Roslit Volcano", -1930, 165, 310},
	{"Shady Bazaar", 990, -710, 1240},
	{"Skycrest", 3144.238037109375, 1716.9381103515626, 950.129150390625},
	{"Snowburrow", 2600, 135, 2400},
	{"Snowcap Cave", 2710, 140, 2480},
	{"The Arch", 1000, 125, -1250},
	{"The Deep", -194, 130, -4669},
	{"The Depths", 990, -710, 1240},
	{"Tidefall", 3223, 130, 850},
	{"Trade Plaza", 535, 82, 775},
	{"Underground Music Venue", 2015, -645, 2460},
	{"Vertigo", -105, -515, 1070},
	{"Wrath of Olympus", -4265, -1117, 1825},
})
addDestinations("Island", {
	{"Ancient Isle", 5850, 135, 320},
	{"Birch Cay", 1700, 125, -2500},
	{"Boreal Pines", 21400, 135, 4123},
	{"Castaway Cliffs", 690, 135, -1693},
	{"Cursed Isle", 1860, 135, 1210},
	{"Earmark Island", 1230, 125, 570},
	{"Emberreach", 2390, 83, -490},
	{"Everturn Forest", 2365, 130, -2330},
	{"Forsaken Shores", -2425, 135, 1555},
	{"Isle of New Beginnings", -300, 83, -380},
	{"Lost Jungle", -2680, 154, -2078},
	{"Lushgrove", 1133, 105, -560},
	{"Moosewood", 380, 134, 235},
	{"Mushgrove Swamp", 2450, 131, -730},
	{"Netter's Haven", -640, 85, 1030},
	{"Northern Expedition", 20000, 133, 5300},
	{"Pine Shoals", 1165, 80, 480},
	{"Roslit Bay", -1475, 133, 680},
	{"Scoria Reach", -4781, 138, -1378},
	{"Snowcap Island", 2625, 135, 2370},
	{"Statue of Sovereignty", 45, 133, -1010},
	{"Sunstone Island", -935, 132, -1125},
	{"Terrapin Island", -185, 134, 1940},
	{"The Cursed Shores", -235, 85, 1930},
	{"Treasure Island", 8582, 175, -17304},
	{"Waveborne", 360, 90, 780},
})

local function addNPCs(destinations)
	local page = teleportMenu.tabs.NPC.page
	sectionTitle(page, "Teleport to NPC", -135)
	local count = label(page, #destinations .. " locations", dim(1, -134, 0, 4), px(123, 30), 12, C.muted)
	count.TextXAlignment = Enum.TextXAlignment.Right
	local status = label(page, "Fischipedia ? GPS not verified in game", px(3, 35), dim(1, -12, 0, 23), 12, C.muted)
	local entries = {}
	for i, data in ipairs(destinations) do
		local name, location, x, y, z, checkGPS = table.unpack(data)
		local key = searchKey(name)
		local choice = {
			category = "NPC", index = i, name = name, text = name, location = location, xyz = {x, y, z},
			key = key, searchText = key .. " " .. searchKey(location),
			gps = (checkGPS and "Check GPS  " or "GPS  ") .. x .. ", " .. y .. ", " .. z,
			checkGPS = checkGPS,
			onSelect = function()
				teleportToCoordinates(x, y, z, status, name .. " ? " .. location)
			end,
		}
		entries[i] = choice
		choices[data] = choice
	end
	local showNPCs = scrollingChoices(page, 63, "NPC")
	showNPCs(entries)
end

-- GPS data adapted from Official Fisch Wiki contributors, https://fischipedia.org/wiki/NPCs
-- CC BY-NC-SA 4.0 https://creativecommons.org/licenses/by-nc-sa/4.0/ (data only).
-- NPCs-Fischipedia.json records the individual sources. Rows: name, location, X, Y, Z, check GPS (optional).
addNPCs({
	{"..?", "Moosewood", 693, 168, 303},
	{"???", "Frigid Cavern", 19873, 448, 5556},
	{"???", "Olympian Fissure", -8945, -4235, -245},
	{"???", "Vertigo", -170, -515, 1153},
	{"???", "Vertigo", -85, -515, 1135},
	{"Abe", "Trade Plaza", 629, 80, 2092},
	{"Admin Relic Dealer", "The Shady Bazaar", -2973, -1030, 5944},
	{"Adrian (Talk)", "The Sanctum", 4428, -2697, -4728},
	{"Aero", "Skycrest", 3216, 1673, 709},
	{"Aeronaut Vance", "Skycrest", 2909, 1638, 945},
	{"Agaric", "Mushgrove Swamp", 2595, 130, -725},
	{"Agaric", "Personal Aquarium", 2931, 4268, 3039},
	{"Alfie", "Roslit Bay / Roslit Hamlet", -1515, 141, 765},
	{"Amanojaku Idol", "Skycrest", 3516, 1742, 841},
	{"Amulet", "The Sanctum", 4338, -2704, -4665},
	{"Analyst Archaeologist", "Ancient Isle", 6085, 195, 277},
	{"Angler", "Ancient Isle", 5738, 177, -51},
	{"Angler", "Crimson Cavern", -1070, -356, -4809},
	{"Angler", "Forsaken Shores", -2702, 169, 1798},
	{"Angler", "Lost Jungle", -2726, 226, -2186},
	{"Angler", "Luminescent Cavern", -1046, -332, -4078},
	{"Angler", "Moosewood", 480, 150, 302},
	{"Angler", "Roslit Bay / Roslit Hamlet", -1512, 140, 687},
	{"Angler", "Scoria Reach / Ashbrook Town", -5137, 153, -1331},
	{"Angler", "Sunstone Island", -885, 135, -1115},
	{"Angler", "Terrapin Island", -152, 144, 1951},
	{"Angler", "The Depths", 980, -700, 1230},
	{"Apollo's Overseer", "Apollo's Song of Light", -8785, -2903, 610},
	{"Appraiser", "Moosewood", 445, 150, 210},
	{"Apprentice Archaeologist", "Ancient Isle", 6087, 195, 283},
	{"Aquarium Guy", "Trade Plaza", 915, -1175, 912, true},
	{"Architect Brickshell", "The Laboratory", -1945, 225, -445},
	{"Arnold", "Moosewood", 320, 134, 264},
	{"Artisan Nix", "Deep City", 680, -2290, -11655},
	{"Ash", "Scoria Reach", -5132, 157, -1791},
	{"Ashe", "Roslit Bay", -1705, 150, 735},
	{"Asher", "Enchanted Crevice", 824, -756, -63},
	{"Aspicientis", "The Depths", 1215, -705, 1320},
	{"Astronomer Vega", "The Laboratory", -1878, 225, -414},
	{"Aurus", "Shark Sanctuary", -3982, -1881, -840},
	{"Axel", "Sunstone Island", -970, 202, -1066},
	{"Bait Dealer", "The Shady Bazaar", -2940, -1030, 6054},
	{"Bazaar Guard", "Moosewood", 688, 138, 322},
	{"Bellona's Overseer", "Bellona's Frenzy of War", -8721, -2362, 788},
	{"Black Market Shopkeeper", "The Shady Bazaar", -3060, -1030, 6065},
	{"Bounty Tracker", "Deep City", 486, -2255, -11790},
	{"Brasshook Benji", "Trade Plaza", 557, 82, 1815},
	{"Brayden", "Boreal Pines", 21627, 140, 4483},
	{"Brindle Oakshade", "Everturn Forest", 2515, 130, -2520},
	{"Brother Eli (Talk)", "Hall of Whispers", 4333, -2234, -4702},
	{"Brother Ezra (Talk)", "The Sanctum", 4446, -2687, -4676},
	{"Brother Kaede", "Skycrest", 2789, 1621, 826},
	{"Brother Spax (Talk)", "The Sanctum", 4369, -2710, -4714},
	{"Brother Tobias (Talk)", "Cultist Lair", 4299, -2009, -4697},
	{"Bubble Mermaid", "Grand Reef", -3550, 130, 568},
	{"Builder Archaeologist", "Ancient Isle", 5550, 170, -315},
	{"Cadet Shimmerfin", "Ocean", 240, 136, -11880},
	{"Caleb", "Enchanted Crevice", 793, -756, -198},
	{"Caleb", "Toxic Grove", -2760, -316, -2288},
	{"Caleb (Talk)", "Hall of Whispers", 4285, -2233, -4692},
	{"Caleia", "The Arch", 980, 130, -1235},
	{"Calyra", "Mermaid Cove", -3822, -1280, 500},
	{"Captain Ahab", "Moosewood", 441, 135, 358},
	{"Captain Neptune", "Grand Reef", -3820, 135, 575},
	{"Carbon", "The Bunker", 1860, -320, -2400},
	{"Carl", "Lost Jungle", -2796, 163, 1905, true},
	{"Carpenter Doma", "Skycrest", 3239, 1678, 987},
	{"Cepo", "Crimson Cavern", -1161, -313, -4970},
	{"Chief Engineer Nereus", "Deep City", 353, -2243, -11895},
	{"Chiseler", "Ancient Isle", 6087, 195, 294},
	{"Chloe", "Sunstone Island", -920, 207, -1049},
	{"Clarence", "Desolate Deep", -1625, -230, -2900},
	{"Claudia", "Sovereignty Mines", -8, 157, -1066},
	{"Cole (Statue of Sovereignty)", "Sovereignty Mines", -20, 135, -1130},
	{"Colton", "Enchanted Crevice", 824, -755, -338},
	{"Companion Dealer", "The Shady Bazaar", -3016, -1025, 6120},
	{"Construction Jim", "The Laboratory", -1955, 225, -495},
	{"Construction Lead", "Sunstone Island", -943, 222, -969},
	{"Construction Sam", "The Laboratory", -1815, 130, -520},
	{"Construction Steel", "The Laboratory", -1999, 256, -463},
	{"Construction Worker", "Sunstone Island", -932, 244, -975},
	{"Construction Worker", "Sunstone Island", -937, 202, -923},
	{"Cookiecutter Shark", "Shark Sanctuary", -4031, -1864, -938},
	{"Corbin", "Crystal Fissure", 21783, 137, 4029},
	{"Corin (Talk)", "Hall of Whispers", 4367, -2234, -4650},
	{"Corvus", "Abyssal Zenith - Astral Cavern", -13830, -11565, -120},
	{"Crazy Cat Lady", "Underground Music Venue", 2011, -644, 2462},
	{"Crazy Stylist", "Moosewood", 407, 135, 248},
	{"Crew Architect", "Moosewood", 622, 164, 240},
	{"Crew Herald", "Moosewood", 605, 163, 210},
	{"Crew Overseer", "Moosewood", 606, 164, 232},
	{"Crimson Guard", "Luminescent Cavern", -1019, -336, -4332},
	{"Crimson King", "Crimson Cavern", -1012, -335, -4904},
	{"Curator Lyra", "Lower Deep", 1375, -2595, -11860},
	{"Daily Challenger", "Moosewood", 625, 164, 213},
	{"Daily Shopkeeper", "Moosewood", 229, 139, 42},
	{"Daisy", "Living Garden", -2495, -316, -2846},
	{"Daisy", "Moosewood", 580, 165, 220},
	{"Dan", "Trade Plaza", 732, 83, 1659},
	{"Dave", "The Arch", 1078, 306, -1244},
	{"Dead Man Joe", "Forsaken Shores", -2951, 184, 1623},
	{"Deep Diver", "Ocean", 3221, 129, 896},
	{"Deep Merchant", "The Deep", 640, -2287, -11595},
	{"Diggity Dredge", "Castaway Cliffs", 277, 213, -2092},
	{"Disco Dan", "Sunstone Island", 1063, 207, -937, true},
	{"Diver", "Moosewood", 517, 153, 304},
	{"Diver Barry", "Tidefall", 3320, -1093, 930},
	{"Diver Benny", "Coral Bastion", 2561, -1084, 740},
	{"Diver Billy", "Collapsed Ruins", 3246, -1133, 1546},
	{"Diver Bobby", "Coral Bastion", 2547, -1095, 901},
	{"Diver Buddy", "Tidefall", 2966, -1101, 919},
	{"Diver Corey", "Sunken Reliquary", 2912, -1102, 456},
	{"Diver Danny", "Coral Bastion", 2621, -1099, 877},
	{"Diver Eddie", "Sunken Reliquary", 2902, -1102, 202},
	{"Diver Frankie", "Sunken Reliquary", 2980, -1101, -104},
	{"Diver Freddie", "Tidefall", 3099, -1093, 930},
	{"Diver Gary", "Tidefall", 3181, -1090, 685},
	{"Diver Henry", "Tidefall", 3039, -1100, 663},
	{"Diver Jerry", "Tidefall", 3254, -1100, 1137},
	{"Diver Jim", "Sunken Reliquary", 2992, -1102, 182},
	{"Diver Jimmy", "Collapsed Ruins", 3290, -1066, 1416},
	{"Diver Joey", "Crowned Ruins", 3160, -1126, 2028},
	{"Diver Johnny", "Coral Bastion", 2802, -1067, 849},
	{"Diver Kenny", "Crowned Ruins", 3202, -1126, 1995},
	{"Diver Larry", "Tidefall", 3397, -1099, 857},
	{"Diver Lenny", "Coral Bastion", 2613, -1083, 799},
	{"Diver Manny", "Sunken Reliquary", 2970, -1102, 23},
	{"Diver Mikey", "Crowned Ruins", 3075, -1128, 2054},
	{"Diver Nicky", "Sunken Reliquary", 2923, -1096, 557},
	{"Diver Percy", "Tidefall", 3125, -1052, 1204},
	{"Diver Perry", "Tidefall", 3173, -1052, 1297},
	{"Diver Ricky", "Crowned Ruins", 3158, -1126, 1930},
	{"Diver Ronnie", "Coral Bastion", 2510, -1063, 871},
	{"Diver Rudy", "Tidefall", 3029, -1107, 1086},
	{"Diver Sammy", "Collapsed Ruins", 2944, -1077, 1554},
	{"Diver Sonny", "Coral Bastion", 2460, -1096, 758},
	{"Diver Teddy", "Tidefall", 3152, -1100, 795},
	{"Diver Terry", "Tidefall", 3371, -1098, 987},
	{"Diver Timmy", "Collapsed Ruins", 3121, -1102, 1585},
	{"Diver Tommy", "Collapsed Ruins", 3180, -1125, 1851},
	{"Diver Tony", "Sunken Reliquary", 2961, -1102, 312},
	{"Diver Wesley", "Tidefall", 2861, -1089, 749},
	{"Divine Hunter", "Ocean", -1527, 127, 2199},
	{"Dockhand Rin", "Skycrest", 2905, 1638, 1029},
	{"Doug", "The Laboratory", -1868, 224, -602},
	{"Dr Glimmerfin", "The Laboratory", -1942, 133, -365},
	{"Dr. Crookspine", "The Laboratory", -1915, 225, -530},
	{"Dr. Isbert", "Frozen Furnace", 19708, 143, 5300},
	{"Dr. It Fish", "Dr. It Fish's Lair", -888, -256, -2653},
	{"Dr. Vane", "Outer Deep", -430, -2390, -12703},
	{"Drew", "Sovereignty Mines", -36, 140, -1105},
	{"Drowned", "Crystal Cove", 1380, -608, 2375},
	{"Drowned Appraiser", "Tidefall", 3165, -1100, 780},
	{"Dunhaven Merchant", "Drylands", -6298, 211, -18135},
	{"Ebisu Idol", "Skycrest", 2937, 1642, 1134},
	{"Elder Kaito", "Skycrest", 3006, 1637, 902},
	{"Eldran", "Cultist Lair", 4292, -2009, -4626},
	{"Elias (Talk)", "Passage of Oaths", 4272, -2482, -4707},
	{"Elijah", "Toxic Grove", -2533, -272, -2327},
	{"Evelyn", "Enchanted Crevice", 803, -757, -461},
	{"Fabulous Deity", "Calm Zone", -4303, -11003, 3655},
	{"Fan Boy", "Trade Plaza", 945, -1175, 960, true},
	{"Felix", "Toxic Grove", -2638, -315, -2398},
	{"Fisher", "Moosewood", 635, 164, 195},
	{"Flint", "Forsaken Shores", -2599, 150, 1066},
	{"Forge Hand Marcus", "Deep City", 1040, -2470, -11800},
	{"Forgemaster Torin", "Skycrest", 2984, 1640, 1010},
	{"Fritz", "Living Garden", -2535, -309, -3058},
	{"Fudo Idol", "Skycrest", 3137, 1736, 1228},
	{"Furnisher", "Sunstone Island", -981, 224, -1000},
	{"Gale", "Skycrest", 2980, 1635, 812},
	{"Gardener", "Living Garden", -2394, -316, -2763},
	{"Gemstone Whale Shark", "Shark Sanctuary", -3987, -1877, -909},
	{"Ghosts Quest NPC", "Ghosts Tavern", 295, 800, -6910},
	{"Gianni", "Enchanted Crevice", 791, -751, -249},
	{"Glacius", "Challenger's Deep", 730, -3363, -1692, true},
	{"Goggobite", "Ancient Isle", 5525, 165, -277},
	{"Goriki Idol", "Skycrest", 3142, 1688, 794},
	{"Great Hammerhead Shark", "Shark Sanctuary", -4020, -1862, -1062},
	{"Great White Shark", "Shark Sanctuary", -4053, -1878, -902},
	{"Greeter", "Trade Plaza", 900, -1175, 895, true},
	{"Guard", "Mushgrove Swamp", 2520, 135, -890},
	{"Hades' Overseer", "Hades' Underworld of Indefinite", -8720, -4245, 530},
	{"Hammi", "Shark Sanctuary", -4021, -1874, -911},
	{"Hana", "Skycrest", 2936, 1635, 871},
	{"Harper", "Enchanted Crevice", 758, -755, -352},
	{"Harris", "Grand Reef", -3808, 136, 568},
	{"Hayate Idol", "Skycrest", 2864, 1648, 1151},
	{"Hector", "Personal Aquarium", 2959, 4253, 3019},
	{"Henry", "Moosewood", 484, 152, 236},
	{"Hiker #1", "Northern Summit", 19603, 169, 5351},
	{"Hiker #2", "Northern Summit", 19526, 132, 5236},
	{"Hiker #3", "Northern Summit", 19824, 130, 5216},
	{"Hiker #4", "Northern Summit", 19596, 132, 5271},
	{"Hiker #5", "Cryogenic Canal", 20163, 781, 5726},
	{"Hiker #5 (Black)", "Frigid Cavern", 19790, 415, 5419},
	{"Hiker #6", "Northern Expedition", 20130, 209, 5453},
	{"Hiker #7", "Cryogenic Canal", 20221, 730, 5672},
	{"Hiker #7 (Blue)", "Cryogenic Canal", 20221, 756, 5782},
	{"Hiker #7 (Tan)", "Northern Summit", 19669, 141, 5302},
	{"Hiker #8", "Overgrowth Caves", 20203, 208, 5201},
	{"Hiker #9", "Overgrowth Caves", 19714, 415, 5452},
	{"Hiker #10", "Glacial Grotto", 19945, 1142, 5541},
	{"Hiker #11", "Glacial Grotto", 20062, 1136, 5521},
	{"Hiker #12", "Glacial Grotto", 19922, 1137, 5356},
	{"Hollow", "Underground Music Venue", 2038, -645, 2463},
	{"Horatio", "Frozen Furnace", 20071, 73, 5634},
	{"Hunter Dan", "Outer Deep", -570, -2080, -12010},
	{"Hunting Angler", "The Shady Bazaar", -2999, -1027, 6107},
	{"Icebeard Shark", "Shark Sanctuary", -4085, -1874, -909},
	{"Idle Fishing NPC", "Moosewood", 418, 134, 340},
	{"Idle Fishing NPC", "Moosewood", 365, 132, 182},
	{"Idle Fishing NPC", "Roslit Bay", -1429, 133, 686},
	{"Idle Fishing NPC", "Roslit Bay", -1779, 148, 648},
	{"Idle Fishing NPC", "Terrapin Island", -71, 133, 2037},
	{"Idle Fishing NPC", "Terrapin Island", 72, 133, 2139},
	{"Ignis", "Volcanic Vents", -3146, -2034, 4141},
	{"Inn Keeper", "Abyssal Zenith", -13508, -11048, 155},
	{"Inn Keeper", "Ancient Isle", 6047, 198, 335},
	{"Inn Keeper", "Atlantis", -4275, -603, 1818},
	{"Inn Keeper", "Calm Zone", -4251, -11200, 1802},
	{"Inn Keeper", "Castaway Cliffs", 492, 204, -1931},
	{"Inn Keeper", "Challenger's Deep", -750, -3282, -715},
	{"Inn Keeper", "Cryogenic Canal", 20300, 705, 5750},
	{"Inn Keeper", "Crystal Cove", 1376, -614, 2464},
	{"Inn Keeper", "Desolate Pocket", -1650, -215, -2835},
	{"Inn Keeper", "Forsaken Shores", -2475, 135, 1575},
	{"Inn Keeper", "Frigid Cavern", 19750, 415, 5380},
	{"Inn Keeper", "Glacial Grotto", 19890, 1155, 5510},
	{"Inn Keeper", "Living Garden", -2512, -309, -3101},
	{"Inn Keeper", "Lost Jungle", -2678, 148, -2059},
	{"Inn Keeper", "Luminescent Cavern", -1009, -336, -4059},
	{"Inn Keeper", "Moosewood", 490, 150, 245},
	{"Inn Keeper", "Northern Expedition", 19665, 130, 5245},
	{"Inn Keeper", "Roslit Bay", -1505, 135, 630},
	{"Inn Keeper", "Scoria Reach", -5206, 143, -1508},
	{"Inn Keeper", "Shark Sanctuary", -4052, -1875, -904},
	{"Inn Keeper", "Snowcap Island", 2665, 155, 2395},
	{"Inn Keeper", "Sunstone Island", -905, 130, -1105},
	{"Inn Keeper", "Tidefall", 3202, -1099, 759},
	{"Inn Keeper", "Volcanic Vents", -3509, -2258, 3829},
	{"Inspector Halden", "Skycrest", 2939, 1635, 864},
	{"Jack", "Terrapin Island", -180, 145, 1955},
	{"Jack Marrow", "Forsaken Shores", -2830, 215.2, 1518},
	{"Jack Merchant", "Boreal Pines", 21471, 189, 4058},
	{"James", "Enchanted Crevice", 786, -756, -254},
	{"Jim", "Lost Jungle", -2694, 222, -2219},
	{"Joey", "Trade Plaza", 647, 83, 2027},
	{"John", "Lost Jungle", -2889, 255, -2077},
	{"Jonah (Talk)", "The Sanctum", 4456, -2710, -4641},
	{"Jordan", "Living Garden", -2448, -316, -2961},
	{"Joseph", "Sunstone Island", -925, 187, -1055},
	{"Joseph", "Toxic Grove", -2632, -316, -2200},
	{"Jungle Adventurer", "Forgotten Temple", -5226, -1758, -10009},
	{"Kareth", "Hall of Whispers", 4389, -2233, -4663},
	{"Keeper of the Sky", "Skycrest", 2722, 1615, 869},
	{"Keeper Warden", "Enchanted Crevice", 662, -755, -469},
	{"Kenith", "Sunstone Cave", -1143, 135, -1077},
	{"Klaus", "Snowcap Island", 3499, 131, 2848},
	{"Lantern Keeper", "Moosewood", 710, 165, 335},
	{"Lantern Keeper", "Moosewood", 665, 165, 275},
	{"Lars", "Personal Aquarium", 2937, 4267, 2958},
	{"Lars", "Treasure Island", 8317, 194, -17125},
	{"Lazy Worker", "Roslit Pond", -1780, 150, -655},
	{"Lepo", "Luminescent Cavern", -1023, -329, -4423},
	{"Lookout Suzu", "Skycrest", 3093, 1725, 1219},
	{"Lost Spirit", "Hades' Underworld of Indefinite", -8960, -4242, 430},
	{"Lost Spirit", "Hades' Underworld of Indefinite", -8880, -4242, 150},
	{"Lost Spirit", "Hades' Underworld of Indefinite", -8520, -4244, 350},
	{"Lost Spirit", "Hades' Underworld of Indefinite", -7690, -4260, 397},
	{"Lucas", "Moosewood", 450, 180, 175},
	{"Lucien (Talk)", "Passage of Oaths", 4362, -2482, -4694},
	{"Lumberjack Alex", "Boreal Pines", 21449, 252, 3852},
	{"Lumberjack Pat", "Boreal Pines", 21600, 135, 4348},
	{"Lumberjack Tim", "Boreal Pines", 21799, 137, 4123},
	{"Luminis", "Calm Zone", -4225, -11183, 3696},
	{"Lyren", "Boreal Hollow", 1000, -2600, 1630},
	{"Mad Chemist", "Toxic Grove", -2573, -316, -2390},
	{"Maelira", "Cultist Lair", 4341, -2009, -4657},
	{"Maelstorm Shark", "Shark Sanctuary", -4102, -1874, -904},
	{"Magical Diver", "Sunken Reliquary", 2996, -1101, -40},
	{"Man Working On Rowboat", "Roslit Bay", -1446, 135, 702},
	{"Mann Merchant", "Ancient Isle", 6080, 195, 309},
	{"Marc Merchant", "Moosewood", 465, 151, 224},
	{"Marcus (Talk)", "Cultist Lair", 4256, -1982, -4735},
	{"Marina", "Statue of Sovereignty", 68, 159, -1040},
	{"Marlon Friend", "Moosewood", 358, 132, 199},
	{"Marvin", "Boreal Pines", 21579, 134, 4151},
	{"Master Hiroto", "Skycrest", 2804, 1631, 771},
	{"Matey Merchant", "Forsaken Shores", -2510, 135, 1580},
	{"Matt Merchant", "Roslit Bay / Roslit Hamlet", -1459, 133, 672},
	{"Maverick Merchant", "Desolate Deep", -983, -245, -2693},
	{"Max Merchant", "Sunstone Island", -930, 130, -1105},
	{"Max Merchant", "Terrapin Island", -239, 143, 1965},
	{"Megamouth", "Shark Sanctuary", -4038, -1881, -849},
	{"Mel Merchant", "Desolate Pocket", -1660, -215, -2820},
	{"Mella", "Sunken Reliquary", 2910, -1107, -140},
	{"Merlin", "Sunstone Island", -950, 222, -990},
	{"Merrick Merchant", "Lost Jungle", -2719, 150, -2043},
	{"Meteor Maniac Matthew", "Frigid Cavern", 19748, 435, 5342},
	{"Meteoriticist", "Ancient Isle", 5922, 262, 596},
	{"Micah Merchant", "Boreal Pines", 21396, 135, 4103},
	{"Midas' Mates Quest NPC", "Treasure Island", 8199, 197, -17257},
	{"Mike", "Living Garden", -2527, -310, 2935, true},
	{"Mike Merchant", "Snowcap Island", 2715, 155, 2375},
	{"Miles Merchant", "Scoria Reach / Ashbrook Town", -5070, 145, -1506},
	{"Miller Merchant", "Northern Expedition", 19574, 132, 5312},
	{"Milo", "Moosewood", 308, 132, 50},
	{"Milo Merchant", "The Depths", 958, -711, 1262},
	{"Minish", "Harvesters Spike", -1322, 140, 1543},
	{"Miso", "Nate's Cave", -431, -853, -1244},
	{"Mur Merchant", "Boreal Pines", 21889, 137, 4150},
	{"Mutated Shark", "Shark Sanctuary", -4120, -1878, -946},
	{"Myrion Merchant", "Atlantis", -4458, -606, -1881, true},
	{"Mysterious Songstress", "Underground Music Venue", 2032, -628, 2481},
	{"Nagomi Idol", "Skycrest", 3077, 1648, 668},
	{"Nate", "Dr. It Fish's Lair", -867, -240, -2744},
	{"Nick", "The Depths", 1261, -723, 1289},
	{"Nurse Shark", "Shark Sanctuary", -3931, -1878, -947},
	{"Occultus", "The Depths", 1020, -705, 1560},
	{"Oddie", "Sunstone Island", -936, 202, -921},
	{"Old Benzo", "Skycrest", 3301, 1681, 806},
	{"Old Man", "Personal Aquarium", 2965, 4253, 2980},
	{"Old Man", "Roslit Bay", -1429, 134, 719},
	{"Oliver", "Lost Jungle", -2972, 143, -2161},
	{"Olivia", "Toxic Grove", -2617, -317, -2447},
	{"Orc", "Roslit Bay", -1850, 165, 160},
	{"Orin", "Skycrest", 3111, 1640, 1070},
	{"Paleontologist Petri", "Dunehaven", -6449, 207, -1561},
	{"Paul", "Moosewood", 368, 134, 322},
	{"Perdido", "Vertigo", -95, -565, 1550},
	{"Phineas", "Moosewood", 470, 150, 275},
	{"Pierre", "Moosewood", 390, 135, 200},
	{"Pilgrim Sable", "Skycrest", 2705, 1618, 954},
	{"Pirate", "Ancient Isle", 5467, 133.5, -299.8},
	{"Plagued Reaper", "Toxic Grove", -2676, -316, -2293},
	{"Poseidon's Overseer", "Poseidon's Storm of Floods", -8897, -3185, 705},
	{"Quartermaster Bram", "Skycrest", 3008, 1636, 874},
	{"Quartermaster Val", "Deep City", 500, -2255, -11750},
	{"Ralph", "Living Garden", -2302, -320, -2994},
	{"Rare Goods Dealer", "The Shady Bazaar", -2982, -1021, 6043},
	{"Red Keeper", "Trade Plaza", 640, 89, 1813},
	{"Red Marlins Quest NPC", "Castaway Cliffs", 560, 310, -2035},
	{"Resonus", "Veil of the Forsaken", -2370, -11145, 6542},
	{"Rhea", "Sunstone Island", -1038, 203, -1115},
	{"Rod Dealer", "The Shady Bazaar", -2924, -1028, 6105},
	{"Roddy", "Desolate Deep", -1000, -245, -2735},
	{"Rokko", "Luminescent Cavern", -985, -334, -4217},
	{"RoRed", "Roslit Bay", -1921, 262, 119},
	{"Rory", "Living Garden", -2376, -314, -2850},
	{"Rowan (Talk)", "Hall of Whispers", 4335, -2234, -4659},
	{"Royal Guard 1", "Bellona's Frenzy of War", -8632, -2343, 620},
	{"Royal Guard 2", "Bellona's Frenzy of War", -9000, -2362, 952},
	{"Royal Guard 3", "Bellona's Frenzy of War", -8996, -2292, 206},
	{"Ryusei", "Skycrest", 3208, 1705, 573},
	{"Sangry", "Castaway Cliffs", 632, 160, -1863},
	{"Sarah", "Lost Jungle", -2673, 147, -2021},
	{"Scoria Guard", "Scoria Reach", -4903, 138, -1358},
	{"Scribe Ume", "Skycrest", 3077, 1636, 751},
	{"Scrip Vendor", "The Shady Bazaar", -2913, -1030, 5957},
	{"Scrip Vendor", "Trade Plaza", 613, 81, 1964},
	{"Sea Traveler", "Terrapin Island", 149, 150, 2031},
	{"Seth", "Living Garden", -2476, -317, -2926},
	{"Shady Alchemist", "The Shady Bazaar", -3000, -1018, 6200},
	{"Shady Angler", "The Shady Bazaar", -2928, -1030, 5900},
	{"Shady Appraiser", "The Shady Bazaar", -3028, -1029, 6055},
	{"Shady Merchant", "The Shady Bazaar", -3058, -1029, 6042},
	{"Sharkiplier", "Shark Sanctuary", -4070, -1864, -1064},
	{"Shipwright", "Ancient Isle", 5869, 143, 7},
	{"Shipwright", "Ancient Isle", 5511, 138, 586},
	{"Shipwright", "Ancient Isle", 5487, 139, -355},
	{"Shipwright", "Ancient Isle", 6238, 137, 246},
	{"Shipwright", "Ancient Isle", 6293, 134, 888},
	{"Shipwright", "Boreal Pines", 21370, 135, 4114},
	{"Shipwright", "Castaway Cliffs", 706, 134, -1690},
	{"Shipwright", "Everturn Forest", 2934, 137, -2304},
	{"Shipwright", "Forsaken Shores", -2476, 133, 1540},
	{"Shipwright", "Forsaken Shores", -2674, 131, 1830},
	{"Shipwright", "Forsaken Shores", -2721, 134, 1178},
	{"Shipwright", "Grand Reef", -3600, 143, 476},
	{"Shipwright", "Grand Reef", -3820, 131, 361},
	{"Shipwright", "Grand Reef", -3642, 131, 772},
	{"Shipwright", "Lost Jungle", -2373, 131, -2046},
	{"Shipwright", "Moosewood", 360, 135, 260},
	{"Shipwright", "Mushgrove Swamp", 2775, 142, -622},
	{"Shipwright", "Mushgrove Swamp Approach", 2455, 130, -665},
	{"Shipwright", "Northern Expedition", 19609, 131, 5186},
	{"Shipwright", "Roslit Bay / Roslit Hamlet", -1452, 133, 744},
	{"Shipwright", "Roslit Bay / Roslit Hamlet", -2027, 130, 586},
	{"Shipwright", "Scoria Reach", -4700, 136, -1406},
	{"Shipwright", "Snowcap Island", 2622, 136, 2401},
	{"Shipwright", "Snowcap Island", 2944, 137, 2397},
	{"Shipwright", "Statue of Sovereignty", 23, 135, -1007},
	{"Shipwright", "Sunstone Island", -945, 130, -1115},
	{"Shipwright", "Terrapin Island", -228, 143, 1915},
	{"Shipwright", "The Laboratory", -1822, 131, -437},
	{"Shipwright", "Toxic Grove", -2647, -316, -2437},
	{"Shipwright", "Trade Plaza", 541, 79, 2112},
	{"Shipwright", "Trade Plaza", 690, 79, 1544},
	{"Shipwright Kael", "Deep City", 667, -2500, -12010},
	{"Shunsoku Idol", "Skycrest", 2767, 1627, 771},
	{"Sister Lydia (Talk)", "Cultist Lair", 4344, -2009, -4717},
	{"Sister Ruth (Talk)", "Cultist Lair", 4367, -2003, -4670},
	{"Sister Selah (Talk)", "The Sanctum", 4422, -2710, -4627},
	{"Skin Crate Seller", "Castaway Cliffs", 430, 200, -1785},
	{"Skin Crate Seller", "Ghosts Tavern", 335, 800, -6890},
	{"Skin Crate Seller", "Treasure Island", 8278, 194, -17104},
	{"Skin Merchant", "Ancient Isle", 6031, 195, 267},
	{"Skin Merchant", "Desolate Pocket", -1571, -289, -2970},
	{"Skin Merchant", "Forsaken Shores", -2568, 149, 1644},
	{"Skin Merchant", "Moosewood", 415, 135, 194},
	{"Skin Merchant", "Mushgrove Swamp", 2636, 129, -708},
	{"Skin Merchant", "Roslit Bay", -1625, 135, 615},
	{"Skin Merchant", "Snowcap Island", 2650, 142, 2534},
	{"Skin Merchant", "The Depths", 1034, -804, 1451},
	{"Skin Merchant", "Trade Plaza", 568, 81, 1950},
	{"Sledge", "Outer Deep", 1540, -2480, -12025},
	{"Sno", "Snowcap Island", 2878, 355, 2657},
	{"Sophisticated Glorp", "Roslit Bay", -1717, 155, 489},
	{"Spirit Guide", "Hades' Underworld of Indefinite", -8579, -4242, 438},
	{"Spirit of Apollo", "Atlantis", -4342, -590, 1757},
	{"Spirit of Ares", "Atlantis", -4585, -596, 1838},
	{"Spirit of Athena", "Atlantis", -4588, -596, 1846},
	{"Spirit of Cronus", "Atlantis", -4184, -890, 1828},
	{"Spirit of Hades", "Kraken Lair", -4413, -996, 2048},
	{"Spirit of Nyx", "Atlantis", -4449, -593, 1804},
	{"Spirit of Poseidon", "Poseidon Temple", -4267, -694, 1141},
	{"Spirit of Zeus", "Atlantis", -4311, -582, 2167},
	{"Sporeticus", "Castaway Cliffs", 318, 200, -1835},
	{"Sporeticus", "Personal Aquarium", 2928, 4267, 3033},
	{"Sporeticus", "Treasure Island", -1648, 107, -12224, true},
	{"Sporey", "Personal Aquarium", 2942, 4270, 3047},
	{"Sporey Mom", "Personal Aquarium", 2934, 4268, 3042},
	{"Sprout", "Lost Jungle", -2578, 159, -2078},
	{"Stonecutter Garo", "Skycrest", 2984, 1640, 957},
	{"Stylist Corin", "Deep City", 557, -2280, -12125},
	{"Submariner", "Abyssal Zenith", -13430, -11050, 145},
	{"Submariner", "Calm Zone", -4198, -11200, 1404},
	{"Submariner", "Challenger's Deep", -820, -3295, -615},
	{"Submariner", "Volcanic Vents", -3355, -2270, 3800},
	{"Synth", "Moosewood", 560, 150, 350},
	{"Synth", "Trade Plaza", 858, -1175, 997, true},
	{"Synth", "Vertigo", -145, -515, 1140},
	{"Sythra", "Passage of Oaths", 4255, -2482, -4634},
	{"Talk", "Cultist Lair", 4407, -1997, -4670},
	{"Talk", "Cultist Lair", 4254, -1999, -4648},
	{"Talk", "Cultist Lair", 4338, -2009, -4633},
	{"Talk", "The Sanctum", 4445, -2710, -4674},
	{"Talon", "Ancient Isle", 6368, 139, 379},
	{"Tenebris", "Abyssal Zenith", -14039, -11044, 81},
	{"Tenebris", "Ghosts Tavern", 282, 800, -6905},
	{"Tenebris", "Ghosts Tavern", 295, 800, -6895},
	{"Tenebris", "Ghosts Tavern", 315, 800, -6905},
	{"Tenebris", "The Depths", 1060, -630, 1310},
	{"Tessael", "The Sanctum", 4248, -2704, -4678},
	{"Thalor Virewood", "Everturn Forest", 2395, 145, -2445},
	{"The Blind Oracle", "Outer Deep", 1511, -2485, -11965},
	{"The Cartographer", "Outer Deep", 450, -2070, -13245},
	{"The Evil Guide", "Underground Music Venue", 2070, -645, 2458},
	{"The Ferryman", "Hades' Underworld of Indefinite", -8843, -4246, 385},
	{"The Keeper", "Vertigo", 20, -705, 1255},
	{"The Restless One", "Cultist Lair", 4259, -2003, -4698},
	{"Thomas", "Boreal Pines", 21830, 137, 4383},
	{"Thomas", "Sunstone Island", -952, 202, -922},
	{"Tilli", "Crimson Cavern", -1070, -353, -4763},
	{"Tinkerer Orik", "Outer Deep", 1105, -2175, -12085},
	{"Title Writer", "The Shady Bazaar", -2978, -1027, 6087},
	{"Tobi", "Skycrest", 3059, 1636, 828},
	{"Tobias (Talk)", "The Sanctum", 4265, -2710, -4626},
	{"Todd", "Moosewood", 500, 155, 220},
	{"Totem Carver", "Sunstone Island", -1025, 205, -935},
	{"Trade Plaza Traveler", "Moosewood", 380, 135, 370},
	{"Treasure Appraiser", "Treasure Island", 8189, 232, -17175},
	{"Tristan (Talk)", "The Sanctum", 4423, -2710, -4714},
	{"Tyler", "Lost Jungle", -2793, 163, -1886},
	{"Umbral Shark", "Shark Sanctuary", -4046, -1878, -1024},
	{"Vaelor", "Roslit Bay", -1415, 134, 482},
	{"Varn", "Passage of Oaths", 4225, -2482, -4698},
	{"Vesper of the Deep", "Lower Deep", 1610, -2830, -11765},
	{"Vimble", "Luminescent Cavern", -1065, -335, -4113},
	{"Wanderer Kestrel", "Skycrest", 3056, 1636, 834},
	{"Watchman", "Moosewood", 503, 154, 381},
	{"Weekly Challenger", "Moosewood", 628, 164, 217},
	{"Whale Shark", "Shark Sanctuary", -3914, -1875, -917},
	{"Wilson", "Snowcap Island", 2935, 280, 2565},
	{"Wind Master", "Glacial Grotto", 19947, 1212, 5276},
	{"Wish Echo", "Skycrest", 3206, 1705, 578},
	{"Wixie", "Crimson Cavern", -1034, -353, -4868},
	{"Wyatt", "Living Garden", -2444, -316, -3106},
	{"Yorick", "Nevermoor (Sub-Location)", 20267, -38, 6096},
	{"Zane", "Living Garden", -2637, -316, -2839},
	{"Zane", "Scoria Reach", -5350, 182, -1532},
	{"Zara", "Scoria Reach / Ashbrook Town", -5157, 153, -1335},
	{"Zeke", "Scoria Reach / Ashbrook Town", -5267, 143, -1439},
	{"Zen", "Scoria Reach", -5042, 156, -1237},
	{"Zeus's Overseer", "Zeus's Thunder of Chaos", -8795, -3525, 680},
	{"Zion", "Scoria Reach / Ashbrook Town", -5096, 138, -1455},
	{"Zoe", "Lost Jungle", -2820, 188, -1781},
	{"Zoey", "Scoria Reach / Ashbrook Town", -5235, 141, -1455},
})

local inputs = {}
for i, axis in ipairs({"X", "Y", "Z"}) do
	local field = rect(coordPanel, axis, dim((i - 1) / 3, (i - 1) * 3, 0, 0), dim(1 / 3, -6, 0, 40), C.base, 8)
	local border = outline(field)
	label(field, axis, px(9, 0), px(14, 40), 12, C.muted, bold)
	local box = configure(Instance.new("TextBox"), field, {
		Name = axis, Size = dim(1, -30, 1, 0), Position = px(24, 0), BackgroundTransparency = 1,
		Text = "", PlaceholderText = "0", PlaceholderColor3 = C.muted, TextColor3 = C.text,
		Font = medium, TextSize = 14, ClearTextOnFocus = false, ClipsDescendants = true,
	})
	box.Focused:Connect(function() border.Color = accent end)
	box.FocusLost:Connect(function() border.Color = C.line end)
	inputs[i] = box
end

action(coordPanel, "Teleport to coordinates", px(0, 50), dim(1, 0, 0, 40), function()
	local xyz = {}
	for i, box in ipairs(inputs) do
		local n = tonumber(box.Text)
		if not n or n ~= n or math.abs(n) > 3.4028234663852886e38 then
			setStatus(coordStatus, "Enter a valid number for " .. box.Name .. ".", false)
			box:CaptureFocus(); return
		end
		xyz[i] = n
	end
	local x, y, z = table.unpack(xyz)
	teleportToCoordinates(x, y, z, coordStatus, string.format("Coordinates · %g, %g, %g", x, y, z))
end)

-- Toggle
local function toggle(parent, text, state, key, y, height, onChange, caption: string?)
	local b = button(parent, text, px(2, y), dim(1, -8, 0, height), C.card, 10)
	outline(b); hover(b, C.card, C.hover)
	label(b, caption or text, px(14, 0), dim(1, -82, 1, 0), 14)
	local track = rect(b, "Switch", dim(1, -56, 0.5, -11), px(42, 22), C.line, 11)
	local knob = rect(track, "Knob", px(3, 3), px(16, 16), C.text, 8)
	local function render()
		local on = state[key]
		animate(track, {BackgroundColor3 = on and accent or C.line})
		animate(knob, {Position = px(on and 23 or 3, 3), BackgroundColor3 = on and C.dark or C.text})
	end
	render()
	table.insert(syncRefreshers, render)
	b.Activated:Connect(function()
		state[key] = not state[key]
		render()
		if onChange then onChange(state[key]) end
		uiAction:Fire(key, state[key])
	end)
	return render
end

-- Preserve the action keys used by existing listeners.
for i, option in ipairs({
	{"Notifications", "Notifikasi", function(on) if not on then clearErrors() end end},
	{"Sound", "Suara"},
	{"Animations", "Animasi", syncOrbit},
}) do
	toggle(pages.Misc, option[1], settings, option[2], 2 + (i - 1) * 66, 56, option[3])
end

type MouseInput = VirtualInputManager & {
	SendMouseButtonEvent: (VirtualInputManager, number, number, number, boolean, Instance, number) -> (),
}
local function sendClick(x, y)
	local manager = game:GetService("VirtualInputManager") :: MouseInput
	manager:SendMouseButtonEvent(x, y, 0, true, game, 0)
	manager:SendMouseButtonEvent(x, y, 0, false, game, 0)
end

-- Window focus is separate from minimizing the Arvane panel.
do
	local helpText = "Sends a virtual click on idle or while Roblox is in the background."
	local status = label(pages.Misc, helpText, px(6, 367), dim(1, -16, 0, 39), 12, C.muted)
	status.TextWrapped = true
	local idleConnection: RBXScriptConnection?
	local backgroundConnection: RBXScriptConnection?
	local inBackground = false
	local backgroundClicks = 0
	local lastClick = -math.huge
	local backgroundInterval = 60
	local renderAntiAFK

	local function sendFallbackClick()
		local user = game:GetService("VirtualUser")
		user:CaptureController()
		user:ClickButton2(Vector2.zero)
	end
	local function stopBackground()
		if backgroundConnection then
			backgroundConnection:Disconnect()
			backgroundConnection = nil
		end
	end
	local function stopAntiAFK()
		settings.AntiAFK = false
		stopBackground()
		backgroundClicks = 0
		lastClick = -math.huge
		if idleConnection then idleConnection:Disconnect(); idleConnection = nil end
	end
	local function onIdle()
		if disposed or not settings.AntiAFK then return end
		-- Idled and WindowFocusReleased can arrive together.
		local now = os.clock()
		if now - lastClick < 2 then return end
		lastClick = now
		if pcall(sendClick, 0, 0) or pcall(sendFallbackClick) then
			if inBackground then
				backgroundClicks += 1
				status.Text = "Roblox in background. Virtual clicks sent: " .. backgroundClicks
			else
				status.Text = "Idle detected. Virtual click sent."
			end
		else
			stopAntiAFK()
			renderAntiAFK()
			status.Text = "Anti AFK stopped. Virtual input is unavailable."
			notifyError("Anti AFK", status.Text)
			uiAction:Fire("AntiAFK", false)
		end
	end
	local function startBackground()
		if disposed or not settings.AntiAFK or backgroundConnection then return end
		status.Text = "Roblox in background. Anti AFK is on."
		backgroundConnection = RunService.Heartbeat:Connect(function()
			if inBackground and os.clock() >= lastClick + backgroundInterval then onIdle() end
		end)
		onIdle()
	end
	listen(Input.WindowFocusReleased, function()
		if inBackground then return end
		inBackground = true
		backgroundClicks = 0
		startBackground()
	end)
	listen(Input.WindowFocused, function()
		if not inBackground then return end
		inBackground = false
		stopBackground()
		if settings.AntiAFK and not disposed then
			status.Text = "Anti AFK is on. Background clicks sent: " .. backgroundClicks
		end
	end)
	local function syncAntiAFK()
		if settings.AntiAFK then
			if not idleConnection then idleConnection = player.Idled:Connect(onIdle) end
			if inBackground then
				startBackground()
			else
				status.Text = "Anti AFK is on. Waiting for inactivity."
			end
		else
			stopAntiAFK()
			status.Text = helpText
		end
	end
	renderAntiAFK = toggle(pages.Misc, "Anti AFK", settings, "AntiAFK", 312, 52, syncAntiAFK)
	syncAntiAFK()
	gui.Destroying:Connect(stopAntiAFK)
	table.insert(syncRefreshers, syncAntiAFK)
end

local config = _G.Config

-- MiscFishing cleanup runs locally and only for the current UI session.
local function setupMiscCleanup(fishNames, inventoryFish)
	local fishConnections, hidden = {}, {}
	local fishGeneration, hiddenCount = 0, 0
	local fishStatus
	local fishHelp = "Hides catches, held fish and fish in the water. Keeps inventory items."
	local catalog = {tuna = true, bass = true, snapper = true}
	local verifiedTools = setmetatable({}, {__mode = "k"})
	for _, name in ipairs(fishNames) do catalog[searchKey(name)] = true end
	local fishContainers = {
		fish = true, fishes = true, fishmodel = true, fishmodels = true, roamingfish = true,
		caughtfish = true, catchmodel = true, reelfish = true, fishdisplay = true,
		reelingfish = true, hookedfish = true, fishmesh = true, fishclone = true,
	}
	local protected = {
		boats = true, events = true, hunts = true, npcs = true, zones = true, map = true,
		nature = true, props = true, decorations = true, structures = true, islands = true,
		inventory = true, hotbar = true, backpack = true, bestiary = true, arvaneui = true,
	}
	local function isException(name)
		local lower = name:lower()
		return lower:find("crate", 1, true) or lower:find("chest", 1, true) or lower:find("totem", 1, true)
	end
	local function containsLocalCharacter(item)
		local character = player.Character
		return character and (item == character or character:IsDescendantOf(item))
	end
	local function updateFishStatus()
		if not fishStatus or disposed then return end
		if not config.DeleteFishModel then fishStatus.Text = fishHelp
		elseif hiddenCount == 0 then fishStatus.Text = "Watching for catches, held fish and fish in the water..."
		else fishStatus.Text = "Fish visuals hidden this session · " .. hiddenCount end
	end
	local function isFishVisual(item)
		local current, matched, viewport, catchUI = item, false, false, false
		while current and current ~= workspace and current ~= playerGui do
			local name = current.Name
			local key = searchKey(name):gsub("_", "")
			if protected[key] or isException(name) then return false end
			if current:IsA("ViewportFrame") then viewport = true end
			if key == "catch" or key == "caught" or key == "catchdisplay" then catchUI = true end
			local model = current:IsA("Model")
			local tool = current:IsA("Tool")
			if current == player.Character or (model and current:FindFirstChildOfClass("Humanoid")) then
				-- Character body parts must never inherit a match from a player's name.
				return matched
			end
			local species = current:GetAttribute("FishName")
			if type(species) == "string" and species ~= "" then
				if isException(species) then return false end
				matched = true
			end
			if fishContainers[key] or current:GetAttribute("IsFish") == true or verifiedTools[current] then matched = true end
			if model or tool or current:IsA("BasePart") then
				local baseName = searchKey(name:gsub("%b[]", ""):gsub("_%d+$", ""))
				if catalog[key] or catalog[baseName] or fishContainers[baseName] then matched = true end
			end
			if tool and not matched then return false end
			current = current.Parent
		end
		-- A catch viewport may live in PlayerGui. Never hide the 2D reel controls.
		return (current == workspace and matched) or (current == playerGui and viewport and (matched or catchUI))
	end
	local function visualProperty(item)
		if item:IsA("BasePart") or item:IsA("Decal") then return "LocalTransparencyModifier", 1 end
		if item:IsA("ViewportFrame") then return "ImageTransparency", 1 end
		if item:IsA("Beam") or item:IsA("Trail") or item:IsA("ParticleEmitter")
			or item:IsA("Highlight") or item:IsA("BillboardGui") or item:IsA("SurfaceGui") then
			return "Enabled", false
		end
		return nil, nil
	end
	local function restoreVisual(item)
		local state = hidden[item]
		if not state then return end
		hidden[item] = nil
		state.connection:Disconnect()
		if item[state.key] == state.target then item[state.key] = state.original end
	end
	local function cleanItem(item)
		if disposed or not config.DeleteFishModel or hidden[item] then return end
		local key, target = visualProperty(item)
		if not key or not isFishVisual(item) then return end
		local state = {key = key, target = target, original = item[key]}
		hidden[item] = state
		item[key] = target
		-- Camera and catch animations can overwrite transparency while the fish is visible.
		state.connection = item:GetPropertyChangedSignal(key):Connect(function()
			if hidden[item] ~= state or item[key] == target then return end
			state.original = item[key]
			item[key] = target
		end)
		hiddenCount += 1
		updateFishStatus()
	end
	local function scanVisuals(container)
		for _, item in ipairs(container:GetDescendants()) do cleanItem(item) end
	end
	local function checkHeld()
		local character = player.Character
		local tool = character and character:FindFirstChildOfClass("Tool")
		if not tool or isException(tool.Name) then return end
		local key = searchKey(tool.Name)
		if not verifiedTools[tool] and not catalog[key] and not key:find("rod", 1, true)
			and tool:FindFirstChild("link") and inventoryFish(tool) then
			-- A generic tool name is not evidence that every object with that name is a fish.
			verifiedTools[tool] = true
		end
		if tool.Parent == character then scanVisuals(tool) end
	end
	local function DeleteFishModel(value)
		config.DeleteFishModel = value
		fishGeneration += 1
		local generation = fishGeneration
		for _, conn in ipairs(fishConnections) do conn:Disconnect() end
		table.clear(fishConnections)
		for item in pairs(hidden) do restoreVisual(item) end
		hiddenCount = 0
		updateFishStatus()
		if not value then return end
		local function watch(signal, callback)
			table.insert(fishConnections, signal:Connect(callback))
		end
		local function added(item)
			if generation ~= fishGeneration or disposed or not item.Parent then return end
			if not visualProperty(item) and not item:IsA("Tool") then return end
			local world = workspace:FindFirstChild("world")
			local map = world and world:FindFirstChild("map")
			if map and item:IsDescendantOf(map) then return end
			cleanItem(item)
			if hidden[item] then return end
			local parent = item.Parent
			if not (item:IsA("Tool") or parent:IsA("Model") or parent:IsA("Tool")
				or parent == workspace or parent == workspace.CurrentCamera or parent.Name:lower() == "active") then return end
			task.delay(0.01, function()
				if generation ~= fishGeneration or disposed or not item.Parent then return end
				if item:IsA("Tool") and item.Parent == player.Character then checkHeld()
				else cleanItem(item) end
			end)
		end
		for _, scene in ipairs({workspace, playerGui}) do
			watch(scene.DescendantAdded, added)
			watch(scene.DescendantRemoving, restoreVisual)
			for _, child in ipairs(scene:GetChildren()) do
				local key = searchKey(child.Name)
				if not protected[key] and key ~= "world" and not child:IsA("Terrain") then
					cleanItem(child)
					scanVisuals(child)
				end
			end
		end
		local world = workspace:FindFirstChild("world")
		if world then
			for _, child in ipairs(world:GetChildren()) do
				local key = searchKey(child.Name)
				if key == "active" or fishContainers[key] then scanVisuals(child) end
			end
		end
		local elapsed = 0
		watch(RunService.Heartbeat, function(delta)
			elapsed += delta
			if elapsed < 1 then return end
			elapsed = 0
			checkHeld()
		end)
		checkHeld()
	end

	-- Detach locally and keep the original parents for each independent toggle.
	local scenery = {"nature", "props", "decorations", "structures", "islands"}
	local removedMap, removedCharacters, owners = {}, {}, {}
	local platform: Part?
	local lastRoot, cleanupConnection
	local function detach(item, cache)
		local parent = item.Parent
		if parent and not containsLocalCharacter(item) and pcall(function() item.Parent = nil end) then
			cache[item] = parent
		end
	end
	local function restore(cache)
		for item, parent in pairs(cache) do
			if not item.Parent and (parent == workspace or parent:IsDescendantOf(workspace)) then
				-- Streaming may already have destroyed a cached instance.
				pcall(function() item.Parent = parent end)
			end
		end
		table.clear(cache)
	end
	local function refreshMap()
		if disposed or not config.DeleteMap then return end
		local root = characterRoot(player.Character)
		if not root then return end
		local pos = root.Position
		local base = platform
		if not base or not base.Parent then
			base = Instance.new("Part")
			base.Name = "AntiFallBaseplate"
			base.Size = Vector3.new(512, 2, 512)
			base.Anchored, base.CanCollide = true, true
			base.Transparency, base.Color = 0.5, C.green
			base.Material = Enum.Material.SmoothPlastic
			platform = base
			lastRoot = nil
		end
		if lastRoot ~= root then
			lastRoot = root
			base.Position = Vector3.new(pos.X, pos.Y - 4.2, pos.Z)
			base.Parent = workspace
		else
			local floor = base.Position
			if math.abs(pos.X - floor.X) > 128 or math.abs(pos.Z - floor.Z) > 128 then
				base.Position = Vector3.new(pos.X, floor.Y, pos.Z)
			end
			if pos.Y < floor.Y - 20 then
				root.AssemblyLinearVelocity = Vector3.zero
				root.CFrame = CFrame.new(pos.X, floor.Y + 4, pos.Z)
			end
		end
		local world = workspace:FindFirstChild("world")
		if not world then return end
		local map = world:FindFirstChild("map")
		if map then
			for _, item in ipairs(map:GetChildren()) do detach(item, removedMap) end
		end
		for _, name in ipairs(scenery) do
			local item = world:FindFirstChild(name)
			if item then detach(item, removedMap) end
		end
	end
	local function forgetOldCharacters()
		for model, owner in pairs(owners) do
			if owner.Parent ~= Players or owner.Character ~= model then
				removedCharacters[model], owners[model] = nil, nil
			end
		end
	end
	local function refreshCharacters()
		if disposed or not config.DeletePlayer then return end
		forgetOldCharacters()
		if not player.Character then return end
		for _, other in ipairs(Players:GetPlayers()) do
			local model = other.Character
			if other ~= player and model and model:IsDescendantOf(workspace) then
				detach(model, removedCharacters)
				if removedCharacters[model] then owners[model] = other end
			end
		end
		-- Match MiscFishing's top-level Humanoid models. Leave world.npcs alone.
		for _, model in ipairs(workspace:GetChildren()) do
			if model:IsA("Model") and model.Name ~= player.Name and model:FindFirstChildOfClass("Humanoid") then
				detach(model, removedCharacters)
			end
		end
	end
	local function syncCleanupLoop()
		if config.DeleteMap or config.DeletePlayer then
			if cleanupConnection then return end
			local elapsed = 0
			cleanupConnection = RunService.Heartbeat:Connect(function(delta)
				elapsed += delta
				if elapsed < 1 then return end
				elapsed = 0
				refreshMap()
				refreshCharacters()
			end)
		elseif cleanupConnection then
			cleanupConnection:Disconnect()
			cleanupConnection = nil
		end
	end
	local function DeleteAllMap(value)
		config.DeleteMap = value
		syncCleanupLoop()
		if value then
			refreshMap()
		else
			restore(removedMap)
			if platform then platform:Destroy() end
			platform, lastRoot = nil, nil
		end
	end
	local function DeleteAllCharacters(value)
		config.DeletePlayer = value
		syncCleanupLoop()
		if value then
			refreshCharacters()
		else
			forgetOldCharacters()
			restore(removedCharacters)
			table.clear(owners)
		end
	end
	local function resetCleanup()
		DeleteFishModel(false)
		DeleteAllMap(false)
		DeleteAllCharacters(false)
	end
	resetCleanup()
	gui.Destroying:Connect(resetCleanup)
	table.insert(syncRefreshers, resetCleanup)
	local function cleanupToggle(title, key, y, callback, description)
		toggle(pages.Misc, title, config, key, y, 52, callback)
		local hint = label(pages.Misc, description, px(6, y + 55), dim(1, -16, 0, 39), 12, C.muted)
		hint.TextWrapped = true
		return hint
	end
	fishStatus = cleanupToggle("Delete Fish Model", "DeleteFishModel", 414, DeleteFishModel, fishHelp)
	cleanupToggle("Delete All Map", "DeleteMap", 516, DeleteAllMap,
		"Removes scenery locally and adds a safety floor. Turn off to restore the map.")
	cleanupToggle("Delete All Characters", "DeletePlayer", 618, DeleteAllCharacters,
		"Hides other players and top-level humanoid models locally. Keeps your character.")
end

local fishing = submenus.Main.tabs.Fishing.page
local fishSettings = submenus.Main.tabs["Fishing Settings"].page
sectionTitle(fishing, "Fishing")
sectionTitle(fishSettings, "Fishing Settings")

-- MiscFishing.AutoEquipRod, using the current character and backpack after respawns.
local function autoEquipRod()
	local character = player.Character
	if not character or not character.Parent then return end
	local name = selectedRodName()
	if not name or character:FindFirstChild(name) then return end
	local backpack = player:FindFirstChildOfClass("Backpack")
	local rod = backpack and backpack:FindFirstChild(name)
	if not rod or not rod:IsA("Tool") then return end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.Health > 0 then
		humanoid:EquipTool(rod)
	end
end

local AUTO_EQUIP_INTERVAL = 1
local equipElapsed = AUTO_EQUIP_INTERVAL
listen(RunService.Heartbeat, function(delta)
	if disposed or not fishingEnabled("isEquipRpd") then return end
	equipElapsed += delta
	if equipElapsed < AUTO_EQUIP_INTERVAL then return end
	equipElapsed = 0
	autoEquipRod()
end)

local sellStatus = label(fishSettings, "", px(5, 366), dim(1, -14, 0, 36), 12, C.muted)
sellStatus.TextWrapped = true

local function findSellAll(parent)
	if not parent then return nil end
	for _, name in ipairs({"sellall", "SellAll", "sellAll"}) do
		local remote = parent:FindFirstChild(name)
		if remote and (remote:IsA("RemoteEvent") or remote:IsA("RemoteFunction")) then
			return remote
		end
	end
	return nil
end

local function requestInventorySale()
	local events = ReplicatedStorage:FindFirstChild("events") or ReplicatedStorage:FindFirstChild("Events")
	local sale = findSellAll(events) or findSellAll(ReplicatedStorage)
	if not sale then return "Sell All unavailable", C.red end
	if sale:IsA("RemoteEvent") then
		sale:FireServer()
		return "Sale sent, unconfirmed", C.muted
	end
	local result = sale:InvokeServer()
	if type(result) == "table" then result = result.success end
	if result == false then return "Sale declined", C.red end
	if result == 0 then return "No items sold", C.muted end
	if result == true then return "Sale accepted", C.green end
	return "Sale sent, unconfirmed", C.muted
end

-- Keep the timer tied to this panel so reloading the UI disconnects it.
local sellElapsed, sellRevision = 0, 0
local lastSale, saleColor = "", C.muted
local function displaySellStatus()
	local message = "Auto Sell is off. Enable it in Main > Fishing."
	local color = C.muted
	if config.AutoSell then
		if _G.__ArvaneSalePending then
			message = "Waiting for sale confirmation..."
		elseif _G.__ArvaneFishingMode then
			message = "Auto Sell paused during Automation."
		else
			local remaining = math.ceil(config.AutoSellInterval - sellElapsed)
			message = lastSale .. "Next attempt in " .. remaining .. "s"
			color = saleColor
		end
	end
	if sellStatus.Text ~= message then
		sellStatus.Text, sellStatus.TextColor3 = message, color
	end
end

local function restartSellTimer()
	sellRevision += 1
	sellElapsed = 0
	lastSale, saleColor = "", C.muted
	displaySellStatus()
end
table.insert(syncRefreshers, restartSellTimer)
restartSellTimer()
listen(RunService.Heartbeat, function(delta)
	if disposed or not config.AutoSell or _G.__ArvaneSalePending or _G.__ArvaneFishingMode then return end
	local previousSecond = math.floor(sellElapsed)
	sellElapsed += delta
	if sellElapsed < config.AutoSellInterval then
		if math.floor(sellElapsed) ~= previousSecond then displaySellStatus() end
		return
	end
	sellElapsed = 0
	local revision = sellRevision
	_G.__ArvaneSalePending = true
	displaySellStatus()
	local ok, message, color = pcall(requestInventorySale)
	_G.__ArvaneSalePending = nil
	if disposed or revision ~= sellRevision then return end
	if not ok then
		warn("[Arvane] Auto Sell failed", message)
		message, color = "Sale request failed", C.red
	end
	lastSale, saleColor = message .. ". ", color
	if color == C.red then notifyError("Auto Sell", message) end
	displaySellStatus()
end)

-- The same picker styling and layout apply to Reel Mode and the Lullaby settings.
local function modePicker(parent, title, menuName, modes, getValue, setValue, relayout)
	local header = button(parent, title, px(2, 0), dim(1, -8, 0, 41), C.card, 10)
	outline(header); hover(header, C.card, C.hover)
	label(header, title, px(14, 0), dim(0.4, -14, 1, 0), 14)
	local value = label(header, "", dim(0.4, 0, 0, 0), dim(0.6, -38, 1, 0), 13, accent)
	value.TextXAlignment = Enum.TextXAlignment.Right
	local arrow = icon(header, "Chevron", dim(1, -18, 0.5, 0), C.muted)
	local menu = rect(parent, menuName, px(2, 0), dim(1, -8, 0, #modes * 48))
	local painters = {}
	local function render(open)
		local selected = getValue()
		value.Text = selected
		menu.Visible = open
		arrow.Rotation = open and -90 or 90
		for mode, paint in pairs(painters) do paint(mode == selected) end
	end
	for index, mode in ipairs(modes) do
		local _, _, _, paint = choiceRow(menu, mode, mode, (index - 1) * 48, function()
			setValue(mode)
			render(false)
			relayout()
			saveConfig()
		end, "Picker")
		painters[mode] = paint
	end
	header.Activated:Connect(function() render(not menu.Visible); relayout() end)
	table.insert(syncRefreshers, function() render(false); relayout() end)
	render(false)
	return function(y)
		header.Position = px(2, y)
		menu.Position = px(2, y + 48)
		return y + 48 + (menu.Visible and #modes * 48 or 0)
	end
end

local syncLullaby, renderLullaby
local fishingOptions = {
	{"Auto Equip Rod", "isEquipRpd", saveConfig},
	{"Auto Cast", "AutoCast", function(on)
		if not on and _G.ResetAutoCastState then pcall(_G.ResetAutoCastState) end
		saveConfig()
	end},
	{"Auto Shake", "AutoShake", function() saveConfig() end},
	{"Instant Bobber", "InstantCast", function() saveConfig() end},
	{"Auto Perfect Catch", "AutoPerfectCatch", function() saveConfig() end},
	{"Auto Lullaby", "AutoLullaby", function() syncLullaby(); saveConfig() end},
	{"Auto Nuke Minigame", "AutoMinigame", function(on)
		if _G.SetNukeEnabled then pcall(_G.SetNukeEnabled, on) end
		saveConfig()
	end},
	{"Auto Sell", "AutoSell", function()
		restartSellTimer()
		saveConfig()
	end},
	{"Auto Buy Rod", "AutoBuyRod", function() saveConfig() end},
	{"Break Streak", "BreakStreakEnabled", function() saveConfig() end},
}
do
	local rest = rect(fishing, "More Fishing", px(0, 0), dim(1, 0, 0, #fishingOptions * 48))
	local modes = {"Off", "Instant Reel V1", "Instant Reel V2", "Legit V1", "Legit V2"}
	local placeReel
	local function layout() rest.Position = px(0, placeReel(44)) end
	placeReel = modePicker(fishing, "Reel Mode", "Reel Choices", modes, selectedReelMode, setReelMode, layout)
	layout()
	for i, option in ipairs(fishingOptions) do
		local render = toggle(rest, option[1], config, option[2], (i - 1) * 48, 41, option[3])
		if option[2] == "AutoLullaby" then renderLullaby = render end
	end
end
if config.AutoMinigame and _G.SetNukeEnabled then pcall(_G.SetNukeEnabled, true) end

-- Adapted from Modules/Autos.lua. Save choices, never start transactions on login.
local function setupAutomation()
	local page = submenus.Main.tabs.Automation.page
	page.AutomaticCanvasSize = Enum.AutomaticSize.None
	local controls = rect(page, "Controls", px(0, 0), full)
	local picker = rect(page, "Picker", px(0, 0), full, C.base)
	picker.Visible = false
	local pickerTitle = sectionTitle(picker, "", -144)
	local filter = configure(Instance.new("TextBox"), picker, {
		Name = "Filter", Position = px(3, 42), Size = dim(1, -10, 0, 36), BackgroundColor3 = C.card,
		BorderSizePixel = 0, Text = "", PlaceholderText = "Search options", ClearTextOnFocus = false,
		TextColor3 = C.text, PlaceholderColor3 = C.muted, Font = medium, TextSize = 13,
	})
	round(filter, 8)
	local list = scrollPage(picker, "Options")
	list.Position, list.Size, list.Visible = px(0, 86), dim(1, 0, 1, -86), true
	-- Leave room for the first row's outline inside the scrolling frame.
	local showOptions = scrollingChoices(list, 3, "Picker")
	local emptyOptions = label(list, "No matches", px(6, 0), dim(1, -14, 0, 34), 13, C.muted)
	local active, savedScroll = nil, Vector2.zero
	local jobs, switches, selectors = {}, {}, {}
	local overview = {body = controls, height = 0}
	local currentGroup, sections = overview, {}
	local function preferences()
		if type(config.Automation) ~= "table" then config.Automation = {} end
		return config.Automation
	end
	local function path(parent, ...)
		for i = 1, select("#", ...) do
			if not parent then return nil end
			local name = select(i, ...)
			parent = parent:FindFirstChild(name)
		end
		return parent
	end
	-- Each row keeps its position inside its section. Folding only moves the sections.
	local function reserve(height)
		local offset = currentGroup.height
		currentGroup.height += height
		return offset
	end
	local function layoutSections()
		local top = overview.height + 3
		for _, section in ipairs(sections) do
			section.header.Position = px(2, top)
			top += section.header.Size.Y.Offset + 8
			if section.body.Visible then
				section.body.Position = px(8, top)
				section.body.Size = dim(1, -8, 0, section.height)
				top += section.height + 4
			end
		end
		controls.Size = dim(1, 0, 0, top)
		page.CanvasSize = px(0, top + 6)
	end
	local function closePicker()
		active = nil
		picker.Visible, controls.Visible = false, true
		layoutSections()
		page.CanvasPosition = savedScroll
	end
	page:GetPropertyChangedSignal("Visible"):Connect(function()
		if active and not page.Visible then closePicker() end
	end)
	local function renderOptions(keep)
		local spec = active
		if not spec then return end
		local query, entries, selected = searchKey(filter.Text), {}, spec.read()
		local picked = {}
		if spec.multi then
			for _, value in ipairs(selected) do picked[value] = true end
		else
			picked[selected] = true
		end
		for _, opt in ipairs(spec.options) do
			local text = type(opt) == "table" and opt.text or opt
			local value = type(opt) == "table" and opt.id or opt
			if searchKey(text):find(query, 1, true) then
				table.insert(entries, {
					name = text, text = text, picked = picked[value] == true,
					onSelect = function()
						if active ~= spec then return end
						if spec.multi then
							local selection = spec.read()
							local values = table.clone(selection)
							local i = table.find(values, value)
							if i then table.remove(values, i) else table.insert(values, value) end
							spec.write(values)
							renderOptions(true)
						else
							spec.write(value)
							closePicker()
						end
					end,
				})
			end
		end
		emptyOptions.Visible = #entries == 0
		emptyOptions.Text = #spec.options == 0 and "No items available. Refresh your inventory." or "No matches"
		showOptions(entries, keep)
	end
	filter:GetPropertyChangedSignal("Text"):Connect(function() renderOptions(false) end)
	action(picker, "Done", dim(1, -69, 0, 2), px(62, 34), closePicker)
	local clear = action(picker, "Clear", dim(1, -137, 0, 2), px(62, 34), function()
		if active and active.multi then active.write({}); renderOptions(true) end
	end)
	local function group(name)
		local header = button(controls, name .. "Header", px(2, 0), dim(1, -8, 0, 42), C.card, 9)
		local border = outline(header)
		hover(header, C.card, C.hover)
		local arrow = icon(header, "Chevron", dim(0, 18, 0.5, 0), accent)
		configure(Instance.new("UIScale"), arrow, {Scale = 0.8})
		local title = label(header, name, px(35, 0), dim(1, -110, 1, 0), 13, C.text, bold)
		local running = label(header, "Running", dim(1, -75, 0, 0), px(62, 42), 12, C.green)
		running.TextXAlignment, running.Visible = Enum.TextXAlignment.Right, false
		local body = rect(controls, name .. "Body", px(0, 0), dim(1, 0, 0, 0))
		body.Visible = false
		currentGroup = {name = name, header = header, body = body, height = 0, running = running}
		table.insert(sections, currentGroup)
		header.Activated:Connect(function()
			if disposed or active then return end
			body.Visible = not body.Visible
			arrow.Rotation = body.Visible and 90 or 0
			title.TextColor3 = body.Visible and accent or C.text
			border.Color = body.Visible and accent or C.line
			layoutSections()
			-- Reveal the newly opened options without scrolling the header out of view.
			local scroll = page.CanvasPosition.Y
			local viewport = page.AbsoluteSize.Y
			if body.Visible then
				local bottom = (body.Position.Y.Offset + body.Size.Y.Offset + 4) * fit.Scale
				local headerTop = (header.Position.Y.Offset - 2) * fit.Scale
				scroll = math.max(scroll, math.min(headerTop, bottom - viewport))
			end
			local limit = math.max(0, page.CanvasSize.Y.Offset * fit.Scale - viewport)
			page.CanvasPosition = Vector2.new(0, math.clamp(scroll, 0, limit))
		end)
	end
	local function refreshRunning(section)
		for _, item in pairs(jobs) do
			if item.section == section and item.run then
				section.running.Visible = true
				return
			end
		end
		section.running.Visible = false
	end
	local function hint(text, height: number?)
		local h = height or 32
		local line = label(currentGroup.body, text, px(6, reserve(h + 5)), dim(1, -16, 0, h), 12, C.muted)
		line.TextWrapped = true
		return line
	end
	local function selector(title, key, options, default)
		local spec = {multi = type(default) == "table"}
		local b = button(currentGroup.body, title, px(2, reserve(55)), dim(1, -8, 0, 49), C.card, 9)
		hover(b, C.card, C.hover)
		label(b, title, px(13, 4), dim(1, -48, 0, 21), 13, C.text)
		local summary = label(b, "", px(13, 24), dim(1, -48, 0, 19), 12, accent)
		icon(b, "Chevron", dim(1, -18, 0.5, 0), C.muted)
		function spec.read()
			local value = preferences()[key]
			if type(value) ~= type(default) then return default end
			return value
		end
		function spec.render()
			local v = spec.read()
			summary.Text = spec.multi and (#v == 0 and "Choose one or more" or (#v .. " selected")) or v
		end
		function spec.write(value)
			preferences()[key] = value
			spec.render()
			saveConfig()
		end
		local function open()
			if active then return end
			savedScroll = page.CanvasPosition
			pickerTitle.Text, clear.Visible, filter.Text = title, spec.multi, ""
			controls.Visible, picker.Visible = false, true
			page.CanvasPosition, page.CanvasSize = Vector2.zero, px(0, 0)
			active = spec
			spec.options = {}
			if type(options) == "function" then
				emptyOptions.Text, emptyOptions.Visible = "Reading inventory...", true
				showOptions({})
				local ok, data = pcall(options)
				if active ~= spec or disposed then return end
				spec.options = ok and data or {}
			else
				spec.options = options
			end
			renderOptions(false)
		end
		b.Activated:Connect(open)
		selectors[key] = spec
		spec.render()
		return spec.read, open
	end
	local function command(text, fn)
		action(currentGroup.body, text, px(2, reserve(46)), dim(1, -8, 0, 38), fn)
	end
	-- Each run owns its waits and cleanup. Old callbacks cannot resume a restarted job.
	local function stop(job, message, bad)
		local run = job.run
		job.run, switches[job.key] = nil, false
		if run and job.lock then
			_G.__ArvaneFishingMode = nil
			if not disposed then displaySellStatus() end
		end
		if run and run.finish then pcall(run.finish) end
		if disposed then return end
		refreshRunning(job.section)
		if job.render then job.render() end
		job.status.Text = message or job.help
		job.status.TextColor3 = bad and C.red or C.muted
		if bad and message then notifyError(job.title, message) end
	end
	local function start(job)
		if disposed or job.run then return end
		if job.lock then
			for _, other in pairs(jobs) do
				if other.run and other.lock == job.lock then
					stop(job, "Turn off " .. other.title .. " first.", true)
					return
				end
			end
		end
		local run = {}
		job.run = run
		refreshRunning(job.section)
		function run.mode(mode)
			if job.run == run and not disposed then
				_G.__ArvaneFishingMode = mode
				displaySellStatus()
			end
		end
		if job.lock then run.mode("tools") end
		function run.check()
			if disposed or job.run ~= run then error("Cancelled", 0) end
		end
		function run.wait(t)
			task.wait(t)
			run.check()
		end
		function run.say(text)
			run.check()
			job.status.Text, job.status.TextColor3 = text, accent
		end
		run.say("Starting...")
		task.spawn(function()
			-- Successful jobs return their summary and true. A stop reason alone is an error.
			local ok, result, completed = pcall(function()
				run.check()
				return job.work(run)
			end)
			if job.run == run and not disposed then
				if not ok then
					warn("[Arvane] " .. job.title, result)
					stop(job, "Stopped. Check Output for details.", true)
				else
					stop(job, result or "Finished.", result ~= nil and completed ~= true)
				end
			end
		end)
	end
	local function job(key, title, help, work, lock, once, statusHeight: number?)
		local item = {key = key, title = title, help = help, work = work, lock = lock, run = nil, section = currentGroup}
		jobs[key] = item
		if once then
			command(title, function()
				if item.run then stop(item, "Cancelled.") else start(item) end
			end)
		else
			local caption = if title == currentGroup.name then "Enabled" else title
			item.render = toggle(currentGroup.body, title, switches, key, reserve(45), 42, function(on)
				if on then start(item) else stop(item) end
			end, caption)
		end
		item.status = hint(help, statusHeight)
	end
	local function stopAll()
		for _, item in pairs(jobs) do if item.run then stop(item) end end
	end
	gui.Destroying:Connect(stopAll)
	listen(player.CharacterRemoving, stopAll)
	table.insert(syncRefreshers, function()
		stopAll()
		if active then closePicker() end
		for _, spec in pairs(selectors) do spec.render() end
	end)
	local namefish = {
		"Aaurora Trout", "Abyss Dart", "Abyss Flicker", "Abyss Snapper", "Abyssacuda", "Abyssal Bearded Seadevil",
		"Abyssal Devourer", "Abyssal Goliath", "Abyssal King", "Abyssal Maw", "Abyssborn Monstrosity", "Acanthodii",
		"Akkorokamui", "Algae Lurker", "Alligator", "Alligator Gar", "Amberjack", "Amblypterus",
		"Amethyst", "Anchovy", "Ancient Algae", "Ancient Depth Serpent", "Ancient Eel", "Ancient Fragment",
		"Ancient Kraken", "Ancient Lobster", "Ancient Megalodon", "Ancient Orca", "Ancient Serpent Skull", "Ancient Serpent Spine",
		"Ancient Wood", "Angelfish", "Anglerfish", "Anglers Lantern", "Anomalocaris", "Apex Leviathan",
		"Aqua Scribe", "Arapaima", "Arctic Char", "Ashcloud Archerfish", "Ashscale Minnow", "Atlantean Alchemist",
		"Atlantean Anchovy", "Atlantean Guardian", "Atlantean Sardine", "Aurora Pearl", "Axolotl", "Azure Prowler",
		"Azure Studfish", "Azureback Haddock School", "Baby Bloop Fish", "Baby Pond Emperor", "Bait Crate", "Banana",
		"Banditfish", "Barbed Shark", "Barracuda", "Barracuda's Spine", "Barreleye Fish", "Basalt",
		"Basalt Pike", "Basic Present", "Beach Ball Pufferfish", "Beach Crate", "Bearded Toadfish", "Beluga",
		"Bigfin Squid", "Birgeria", "Black Dragon Fish", "Black Grouper", "Black Iron Bucket", "Black Swallower",
		"Black Veil Ray", "Blackfish", "Blarney McBreeze", "Blazebelly", "Blisterback Blenny", "Blistered Eel",
		"Blisterfish", "Blobfish", "Blobfish School", "Bloodscript Eel", "Bloomtail", "Bloop Cosmetic Crate",
		"Bloop Fish", "Blue Energy Crystal", "Blue Foamtail", "Blue Langanose", "Blue Tang", "Blue Whale",
		"Bluefin Tuna", "Bluefin Tuna School", "Bluefish", "Bluegem Angelfish", "Bluegill", "Bluehead Wrasse",
		"Boarfish", "Bog Lantern Goby", "Bogscale", "Bone", "Bone Lanternfish", "Boot",
		"Boots", "Borealis Snapper", "Bowfin", "Brackscale", "Brainy Smurf", "Breaker Moth",
		"Bream", "Brickhorse", "Brimstone Angler", "Brine Phantom", "Brine Shrimp", "Buccaneer Barracuda",
		"Bull Shark", "Burbot", "Burnt Betta", "Butterflyfish", "Candy Cane Carp", "Candy Fish",
		"Canopy Tetra", "Captain's Goldfish", "Capybass", "Carbon Crate", "Cardinal Studfish", "Carp",
		"Carrot Eel", "Carrot Goldfish", "Carrot Minnow", "Carrot Pufferfish", "Carrot Salmon", "Carrot Shark",
		"Carrot Snapper", "Carrot Turtle", "Catfish", "Celestial Koi", "Charybdis", "Chasm Leech",
		"Chillback Whitefish", "Chillfin Chimaera", "Chillfin Herring", "Chillshadow Chub", "Chinfish", "Chinook Salmon",
		"Chronos Deep Swimmer", "Chub", "Cinder Carp", "Cinder Dart", "Cladoselache", "Clam",
		"Claw Gill", "Clown Brickfish", "Clowned Triggerfish", "Clownfish", "Cluckfin", "Clumsy Smurf",
		"Cobalt Angelfish", "Cobia", "Cockatoo Squid", "Coconut", "Cod", "Coelacath",
		"Coin Piranha", "Coin Squid", "Coin Triggerfish", "Colossal Carp", "Colossal Saccopharynx", "Colossal Squid",
		"Column Crawler", "Common Crate", "Coney Grouper", "Confetti Shark", "Cookie", "Cookiecutter Shark",
		"Coral Chromis", "Coral Emperor", "Coral Geode", "Coral Guard", "Coralwing Guppy School", "Corsair Grouper",
		"Cosmic Relic", "Countdown Perch", "Crab", "Crab Stud", "Cragscale", "Crawling Angler",
		"Crescent Madtom", "Crestscale", "Crocokoi", "Crown Bass", "Crowned Anglerfish", "Crowned Royal Gramma",
		"Cryo Coelacanth", "Cryoskin", "Crystal Carp", "Crystal Chorus", "Crystal Corydoras", "Crystal Frilled Shark",
		"Crystal Lobster", "Crystal Wrasse", "Crystallized Seadragon", "Cursed Eel", "Cursed Thread", "Cutlass Fish",
		"Cyclone Mako", "Cyclone Scorpionfish", "Dasyatis", "Deep Behemoth", "Deep Crownfish", "Deep Emperor",
		"Deep Freeze Devilfish", "Deep One", "Deep Pearl", "Deep Sea Fragment", "Deep-sea Dragonfish", "Deep-sea Hatchetfish",
		"Deeplight Footballfish", "Depth Drifter", "Depth Lurker", "Depth Octopus", "Destroyed Fossil", "Diamond Discus",
		"Diplomystus", "Diplurus", "DJ Spinopus", "Doctorfish Tang", "Dogefin", "Dolphin",
		"Doubloon", "Dreaming Aberration", "Drift Claw", "Driftfin", "Drifting Gildfin", "Driftwood",
		"Duckfin Tuna", "Dumbo Octopus", "Dunkleosteus", "Duskwave Herring School", "Dweller Catfish", "Earth Fragment",
		"Echo Fisher", "Edestus", "Eecho Koi", "Eel", "Eldritch Horror", "Eldritch Spineback",
		"Ember Catfish", "Ember Perch", "Ember Snapper", "Embertail Eel", "Emberwing", "Emerald Angelfish",
		"Emerald Elephantnose", "Emperor Jellyfish", "Enchant Relic", "Eternal Frostwhale", "Exalted Relic", "Eyefestation",
		"Fangborn Gar", "Fangtooth", "Festive Bait Crate", "Firecrest", "Fish Barrel", "Flamangler",
		"Flamekissed Hawkfish", "Flashlight", "Floppy", "Flounder", "Flying Fish", "Foamrunner",
		"Fogstripe", "Forsaken Algae", "Fossil Fan", "Four Eyes Fish", "Frank", "Freezing Shroom",
		"French Grunt", "Fridge", "Friend Fish", "Frigid Antlers", "Frigid Crab", "Frigid Mammoth Tusk",
		"Frigid Shrimp", "Frigid Taco", "Frilled Shark", "Frost Minnow", "Frost Ray", "Frostbite Flounder",
		"Frostjaw Cod", "Frostling Goby", "Frostscale Fangtooth", "Frozen Fangfish", "Frozen Leviathan", "Frozen Pike",
		"Frozen Walnut", "Fungal Cluster", "Furnace Leaper", "Gale Snapper", "Galleon Goliath", "Gazerfish",
		"Gem Anchovy", "Gem Blobfish", "Gem Dolphin", "Gem Eel", "Gem Marlin", "Gem Salmon",
		"Gemscale Mandarinfish", "Gemstone Whale Shark", "Ghost", "Ghoul", "Ghoulfish", "Giant Lamprey",
		"Giant Manta", "Giant Moray", "Giant Seadevil", "Gilded Pearl", "Gillicus", "Gingerbread Fish",
		"Ginsu Shark", "Glacial Fragment", "Glacial Sturgeon", "Glacier Glowfish", "Glacier Pike", "Glacier Swordfish",
		"Glacierfish", "Glade Lurker", "Glass Diamond", "Glass of Milk", "Glassfish", "Glimmer Guppy",
		"Gloamfin Gar", "Globe Jellyfish", "Gloombiter", "Glow Brick", "Glowfin Skipper", "Goblin Shark",
		"Goldband Butterflyfish", "Goldbrick", "Golden Coin", "Golden Dorado", "Golden Nessie", "Golden Scylla",
		"Golden Sea Pearl", "Golden Seahorse", "Golden Smallmouth Bass", "Goldfin Octopus", "Goldfish", "Gorgon Grouper",
		"Grand Reef Guardian", "Grayling", "Great Barracuda", "Great Goldcursed Shark", "Great Hammerhead Shark", "Great White Shark",
		"Green Energy Crystal", "Grey Carp", "Grouchy Smurf", "Gudgeon", "Gulf Toadfish", "Gust Tail",
		"Haddock", "Halibut", "Hallucigenia", "Handfish", "Harbinger Koi", "Hefty",
		"Helicoprion", "Helios Ray", "Hellfire Haddock", "Hellmaw Eel", "Herring", "Hexeye Snapper",
		"Hidden Filefish", "Hidden Pipefish", "Hogchoker", "Hollow Flake Catfish", "Hollow Gazer", "Hollow Snapper",
		"Hollowfin", "Hollyscale Trout", "Horizon Tetra", "Horseshoe Crab", "Hourglass Bass", "Hydra Haddock",
		"Hyneria", "Ice", "Ice Anchovy", "Ice Eel", "Ice Jellyfish", "Ice Octopus",
		"Icebeard Shark", "Iceberg Isopod", "Icebreaker Haddock", "Iced Perch", "Icefang Barracuda", "Icicle",
		"Icy Carp", "Icy Daggerfish", "Icy Goldfish", "Icy Salmon", "Icy Tuna", "Icy Walleye",
		"Idolfish", "Infant Giant Seadevil", "Infernal Halibut School", "Infernal Iguanafish", "Inferno Chaser", "Inferno Hide",
		"Inferno Wood", "Islandhopper Butterflyfish", "Isonade", "Jellystud", "Jungle Phantom", "Jurassic Helicoprion",
		"Jurassic Mosasaurus", "Keepers Guardian", "Ken", "King Jellyfish", "King Oyster", "Kittyfish",
		"Knifefish", "Krabbit", "Kraken Koi", "Kraken's Herald", "Lagoon Dart", "Lagoon Lobster",
		"Langoustine", "Lantern Snapper", "Lapis Lazuli", "Lapisjack", "Largemouth Bass", "Lava Bream",
		"Lava Lamprey", "Leedsichthys", "Lepidotes", "Leviathan Bass", "Leviathan Humpback Anglerfish", "Lifeguard Whistle",
		"Lightning Minnow", "Lightning Pike", "Lingcod", "Lobster", "Lobster King", "Log",
		"Long Pike", "Longtail Bass", "Lovestorm Eel", "Lovestorm Eel Supercharged", "Luminescent Minnow", "Lumpclinger",
		"Lunar Monkfish", "Lurkerfish", "Lurking Crescent Pike", "Lusca", "Mackerel", "Maelstorm Shark",
		"Mage Marlin", "Magician Narwhal", "Magma Leviathan", "Magma Pike", "Magma Tang", "Mahi Mahi",
		"Mained Lionfish", "Mama Poot", "Manatee", "Mandarinfish", "Mango", "Mango Smoothie",
		"Mango Whale", "Manta Ray", "Marble Maiden", "Marsh Gar", "Massive Marlin", "Mauve Pearl",
		"Meg's Fang", "Meg's Spine", "Megalodon", "Message in a Bottle", "Midnight Axolotl", "Minnow",
		"Minnowse", "Mirage Toadfish", "Moby", "Molten Banshee", "Molten Minnow", "Molten Moray",
		"Molten Ripple", "Moltenstripe", "Moon Arctic Char", "Moon Idol", "Moon Idol Sea 1", "Moon Idol Sea 2",
		"Moon Wood", "Moonfish", "Moonridge Catfish", "Moonstone", "Moonveil Killifish", "Moonveil Salmon School",
		"Mosaic Swimmer", "Mosasaurus", "Mosslurker", "Moxie", "Mullet", "Murkdrifter",
		"Murkfin", "Murkslither", "Mushgrove Algae", "Mushgrove Crab", "Musical Crab", "Mussel",
		"Mustard", "Mustard Hat", "Mutated Crystal Shrimp", "Mutated Shark", "Mythic Fish", "Napoleonfish",
		"Narwhal", "Nautilus", "Neptune's Nibbler", "Nessie", "Nessie's Spine", "Net Wolffish",
		"Night Shrimp", "No Name", "Northstar Serpent", "Nurse Shark", "O'Mango Goldgrin", "Oak Stripetail",
		"Oarfish", "Obsidian Koi", "Obsidian Salmon", "Obsidian Swordfish", "Ocean Triggerfish", "Octophant",
		"Olm", "Olmdeer", "Onychodus", "Ooreochima", "Opal", "Opalescent Catfish",
		"Oracle Minnow", "Oracle's Eye", "Orca", "Orcanda", "Ornament Fish", "Oyster",
		"Oyster toadfish", "Palaeoniscum", "Pale Ghost Lumpfish", "Pale Tang", "Papa Smurf", "Parktail Spinesnapper",
		"Parrotfish", "Pearl", "Pelican Eel", "Penguin", "Pengwhal", "Perch",
		"Phanerorhynchus", "Phantom Brine", "Phantom Koi", "Phantom Megalodon", "Phantom Ray", "Philosopher's Fish",
		"Piglet Pike", "Pike", "Pine Zephyrfish", "Piranha", "Piranhamunk", "Plumrick O'Luck",
		"Polar Alligator", "Polar Prowler", "Pollock", "Poltergeist", "Pond Emperor", "Popsicle",
		"Porcufish", "Porgy", "Poseidon's Perch", "Prawn", "Primordial Levi", "Prismatic Parrotfish",
		"Profane Ray", "Psychedelic Frogfish", "Pufferfish", "Pufferflute", "Pufferling School", "Pumpkinseed",
		"Pupfish", "Pyre Fang", "Pyrite Pufferfish", "Pyro Pike", "Pyrogrub", "Quality Bait Crate",
		"Quartzfin Queenfish", "Queen Angelfish", "Rabbitfish", "Racuda", "Radiant Triplewart Seadevil", "Rainbow Grouper",
		"Red Drum", "Red Energy Crystal", "Red Snapper", "Red Tang", "Redeye Bass", "Redwood Duskray",
		"Reed Striker", "Reef Goby", "Reef Minnow", "Reef Parrotfish", "Reefdart", "Reefrunner Snapper",
		"Relic Dart", "Resin", "Rhizodus", "Ribbon Eel", "Ringle", "Ripple Spine",
		"Rock", "Rock Gunnel", "Rock Hind", "Rock Lobster", "RocketFuel", "Rockstar Hermit Crab",
		"Rose Pearl", "Roslit Ray Lobster", "Rotfin Eel", "Rotjaw", "Rowdy McCharm", "Royal Tigerfish",
		"Rubber Ducky", "Ruby", "Ruby Lionfish", "Ruby Rasbora", "Sailfish", "Salmon",
		"Salmoose", "Sand Castle", "Sand Dollar", "Sandslasher", "Santa Pufferfish", "Santa Salmon",
		"Sapphire Stargazer", "Sarcastic Fringehead", "Sardine", "Sardines School", "Sawfish", "Scalding Swordfish",
		"Scallop", "Scalloped Hammerhead", "Scalloped Spiny Lobster", "Scooty Salmon", "Scorchray", "Scrap Metal",
		"Scrawled Filefish", "Screaming Fluke", "Scurvy Sailfish", "Scylla", "Sea Bass", "Sea Leviathan",
		"Sea Mine", "Sea Pickle", "Sea Snake", "Sea Sponge", "Sea Turtle", "Sea Urchin",
		"Seacow", "Searfin", "Seaspawn Shrimp School", "Seaweed", "Second Sea Lobster", "Sergeant Major",
		"Serpent Surgeonfish", "Shadowfang Snapper", "Shark Fang", "Shell", "Shellphone", "Shimmering Silverside",
		"Shipwreck Barracuda", "Shiver Swarmfish School", "Shiverfin Haddock", "Shortfin Mako Shark", "Shrimp", "Shrimpanzee",
		"Silver Scuttler", "Singularity", "Siren Sculpin", "Siren Sheep", "Siren Singer", "Siren’s Guppy",
		"Skelefish", "Skipjack Tuna", "Slain Maw", "Slate Tuna", "Slenderfish", "Slipper Lobster",
		"Slurpfloth", "Small Spine Chimera", "Smallmouth Bass", "Smogfish", "Smolderfang", "Smoldering Stingray",
		"Smooth toadfish", "Snakehead", "Snipefish", "Snook", "Snowback Char", "Snowcap Algae",
		"Snowcap Lobster", "Snowfish", "Snowflake", "Snowflake Flounder", "Snowflake Smelt", "Snowgill Dace",
		"Snowman", "Sockeye Salmon", "Solar Fragment", "Song of the Deep", "Spadefish", "Sparkfin Tetra",
		"Spectral Serpent", "Speed Core", "Spider Crab", "Spiderfish", "Spine Blade", "Spine Bone",
		"Spined Fin", "Spiny Sunstone Lobster", "Splendid toadfish", "Split Eye Snapper", "Spotted Moray Eel", "Sprayfin",
		"Squid", "Squirrelfish", "Squirrelray", "Stalactite", "Starbellied Wolf Fish", "Starfish",
		"Starlit Weaver", "Static Ray", "Stingray", "Stoplight Parrotfish", "Storm Eel", "Storm Skipper",
		"Stormcloud Angelfish", "String", "Stringed Grouper", "Stud Koi", "Stud Shark", "Stud Turtle",
		"Studling Crab", "Studolodon", "Studphin", "Studster", "Sturgeon", "Subzero Stargazer",
		"Suckermouth Catfish", "Sulfur Snapper", "Sunfish", "Sunflare Tetra", "Sunglasses", "Sunken Silverscale",
		"Sunny O'Coin", "Sunray Sunscale", "Sunscreen Bottle", "Sunsquid", "Supreme Present", "Surfboard Ray",
		"Surge Pike", "Swamp Bass", "Swamp Scallop", "Swampjaw", "Sweetfish", "Swordfish",
		"Tarnished Moongill", "Tartaruga", "Telescopefish", "Tempest Ray", "Temple Drifter", "Temple Perch",
		"Tentabrick", "Tentacle Eel", "Tentacled Horror", "Terrapin Lobster", "The Depths Key", "The Kraken",
		"The Whispering One", "Thornfish", "Three-eyed Fish", "Thunder Bass", "Thunder Serpet", "Tidal Pike",
		"Tidallow", "Tide Fang", "Tidepopper", "Tiki Mask", "Tilefish", "Tire",
		"Titan Tuna", "Titanfang Grouper", "Titanic Black Seadevil", "Titanic Sturgeon", "Toilet Fish", "Treble Bass",
		"Trevally", "Tripod Fish", "Triton's Herald", "Tropical Bait Crate", "Tropicspike", "Trout",
		"Trumpetfish", "Tumor Pike", "Turkey", "Twilight Eel", "Twilight Glowfish", "Twilight Tentaclefish",
		"Typhoon Tailfin", "Typhoon Tuna", "Umbral Shark", "Unique Present", "Vanity", "Veilborn Parasite",
		"Veinfin Tetra School", "Veinspawn", "Velvet Belly Lanternshark", "Verdant Mirage", "Vinefish", "Void Angler",
		"Void Emperor", "Void Wood", "Voidfin Mahi", "Voidglow Ghostfish", "Voidscale Guppy", "Volcanic Geode",
		"Volcanic Prowler", "Voltfin Carp", "Voltfish", "Vortex Barracuda", "Vortex Ray", "Walleye",
		"Warty Angler", "Warty Frogfish", "Watching Glowfin", "Wave Piercer", "Western Rock Lobster", "Whale Shark",
		"Whiptail Catfish", "Whirlpool Marlin", "Whisker Bill", "Whisper Eel", "White Bass", "White Perch",
		"White Sturgeon", "Wiifish", "Wraithfin", "Wretched Guppy", "X-ray Tetra", "Xiphactinus",
		"Yellow Boxfish", "Yellow Energy Crystal", "Yellow Studfish", "Yellowfin Tuna", "Zebrafishlet", "Zeus' Herald",
		"Zombiefish",
	}
	local appraiseOptions = {
		"Mourned", "Fallen", "Coral", "Sweet", "Spooky", "Frightful",
		"Vined", "Poisoned", "Shrouded", "Spirit", "Beachy", "Popsicle",
		"Summer", "Mythical", "Greedy", "Abyssal", "Fossilized", "Lunar",
		"Midas", "Sparkling", "Shiny", "Glossy", "Silver", "Mosaic",
		"Hexed", "Electric", "Crimson", "Festive", "Jolly", "Scorched",
		"Darkened", "Translucent", "Frozen", "Negative", "Albino", "Amber",
		"Big", "Giant",
	}
	local enchanList = {
		"Frightful", "Blessed Song", "Sea King", "Swift", "Long", "Ghastly",
		"Lucky", "Divine", "Mutated", "Unbreakable", "Steady", "Blessed",
		"Wormhole", "Resilient", "Controlled", "Storming", "Scrapper", "Breezed",
		"Insight", "Clever", "Noir", "Hasty", "Quality", "Abyssal",
		"Herculean", "Mystical", "Quantum", "Invincible", "Piercing", "Anomalous",
		"Sea Overlord", "Immortal", "Flashline", "Scavenger", "Chaotic", "Blood Reckoning",
		"Chronos", "Momentum", "Overclocked", "Tenacity", "Tryhard", "Wise",
		"Cryogenic", "Sea Prince", "Glittered",
	}
	local totemOptions = {
		"Sundial Totem", "Clearcast Totem", "Tempest Totem", "Windset Totem", "Smokescreen Totem", "Meteor Totem",
		"Avalanche Totem", "Eclipse Totem", "Blizzard Totem", "Aurora Totem", "Zeus Storm Totem", "Poseidon Wrath Totem",
		"Blue Moon Totem", "Shiny Totem", "Sparkling Totem", "Mutation Totem", "Starfall Totem", "Rainbow Totem",
		"Megalodon Hunt Totem", "Kraken Hunt Totem", "Colossal Dragon Hunt Totem", "Scylla Hunt Totem", "Dripstone Collapse Totem",
	}
	-- Fallback route from https://cohenembleton73-cloud.github.io/tidebook/wiki/totems.html
	local auroraCoordinates = {
		{-1813, -137, -3281},
		{-1836, -103, -3321},
		{-1716, -100, -3392},
		{-950, -232, -2751},
		{-1155, -329, -4366},
		{-1161, -345, -4922},
		{-934, -361, -4771},
		{-5120, 158, -1629},
		{-5502, 153, -1962},
		{-5219, 158, -1511},
		{-4508, -699, -2027},
		{15, 136, 1933},
		{4376, -2009, -4728},
		{4453, -2710, -4600},
		{4376, -2706, -4749},
		{-4061, -561, 1529},
		{-3552, -550, 924},
		{-4231, -627, 2664},
		{-3952, -673, 2421},
		{-5018, -589, 1762},
		{-9068, -2346, 1050},
		{-8972, -2272, 150},
		{-8560, -2881, 847},
		{-8780, -2838, 786},
		{-9084, -2799, 860},
		{-8635, -3091, 504},
		{-8905, -3171, 464},
		{-7638, -4242, 426},
		{-8406, -4250, 148},
		{-8279, -4252, 596},
		{-8699, -4196, -521},
		{-8685, -4243, -313},
		{-8862, -4303, -892},
		{-8904, -4300, -874},
		{-2885, 142, -2258},
		{-2819, -286, -2431},
		{-2437, -267, -2557},
		{-2584, -309, -3109},
		{-2570, -310, -2928},
		{-1934, -302, -3349},
		{-1885, 354, 198},
		{-3393, -1974, 3887},
		{-2941, -1954, 4252},
		{-4418, -11167, 1595},
		{-106, -566, 1578},
		{-87, -724, 1154},
		{908, -620, 616},
		{1007, -596, 1212},
		{1357, -614, 2357},
		{6026, 258, 589},
		{5944, 154, 453},
		{-3105, -756, 1667},
		{-3222, -768, 1866},
		{3038, -1102, 431},
		{4630, -1083, 835},
		{4311, -1086, 1045},
		{2999, -1126, 2046},
		{2383, -1011, 747},
		{20260, 273, 5596},
		{19862, 424, 5390},
		{20016, 900, 5675},
		{20067, 1226, 5413},
		{21236, 617, 3561},
		{21779, 133, 3909.5},
		{-711, -864, -9},
		{-790, -812, -316},
		{-265, -897, -99},
		{1523, -802, -238},
		{790, -716, -14},
		{567, 281, -2121},
		{285, 211, -2233},
		{-2796, 208, 1542},
		{2884, 136, 2705},
		{2794, 89, 2498},
		{1821, -324, -2440},
	}

	local function root(): BasePart?
		return characterRoot(player.Character)
	end
	local function held()
		return player.Character and player.Character:FindFirstChildOfClass("Tool")
	end
	local function toolId(tool)
		local link = path(tool, "link")
		return link and link.Value
	end
	local function tools()
		local result = {}
		local item = held()
		if item then table.insert(result, item) end
		local backpack = player:FindFirstChild("Backpack")
		if backpack then
			for _, child in ipairs(backpack:GetChildren()) do
				if child:IsA("Tool") then table.insert(result, child) end
			end
		end
		return result
	end
	local function equip(run, tool)
		run.check()
		if not tool or not tool.Parent or not player.Character then return false end
		if tool == held() then return true end
		local human = player.Character:FindFirstChildOfClass("Humanoid")
		if not human or human.Health <= 0 then return false end
		human:EquipTool(tool)
		run.wait(0.25)
		return held() == tool
	end
	local function stats()
		return path(workspace, "PlayerStats", player.Name, "T", player.Name)
	end
	local controllers = {}
	local function dataIndex(key)
		local controller = controllers[key]
		if not controller then
			local client = ReplicatedStorage:FindFirstChild("client")
			local legacy = path(client, "legacyControllers", "DataController")
			local current = path(client, "controllers", "DataController")
			local source = (key == "quests" and current) or legacy or current
			if not source then return nil end
			controller = require(source)
			controllers[key] = controller
		end
		local rep = key == "Inventory" and controller.InventoryReplicator or nil
		if key == "quests" then rep = controller.PlayerDataReplicator end
		if rep then return rep:Index({key}) end
		if controller.fetch then return controller.fetch(key) end
		if controller.Get then return controller:Get(key) end
		return nil
	end
	local function data(key)
		local ok, result = pcall(dataIndex, key)
		if ok and type(result) == "table" then return result end
		return nil
	end
	local function net(name)
		return path(ReplicatedStorage, "packages", "Net", name)
	end
	local function send(run, remote, ...)
		run.check()
		if not remote then return false end
		if remote:IsA("RemoteEvent") then
			remote:FireServer(...)
			return true
		end
		if remote:IsA("RemoteFunction") then
			-- Preserve secondary return values such as false, reason, code.
			local reply = table.pack(remote:InvokeServer(...))
			run.check()
			local result = reply[1]
			local rejected = result == false or (type(result) == "table" and result.success == false)
			return not rejected, table.unpack(reply, 1, reply.n)
		end
		return false
	end
	local function move(run, cf)
		run.check()
		local part = root()
		if not part then return false end
		part.AssemblyLinearVelocity = Vector3.zero
		part.CFrame = cf
		run.wait(0.8)
		return part == root()
	end
	local function returnAfter(run)
		local part = root()
		if not part then return false end
		local origin = part.CFrame
		run.finish = function()
			if root() == part then part.CFrame = origin end
		end
		return true
	end
	local function prompt(run, object)
		local p = object and object:FindFirstChildWhichIsA("ProximityPrompt", true)
		local part = root()
		if not p or not p.Enabled or not part then return false end
		local parent = p.Parent
		if not parent then return false end
		local point = parent:IsA("Attachment") and parent.WorldPosition or parent:GetPivot().Position
		if (part.Position - point).Magnitude > p.MaxActivationDistance then return false end
		run.check()
		p:InputHoldBegin()
		if p.HoldDuration > 0 then task.wait(p.HoldDuration) end
		p:InputHoldEnd()
		run.check()
		return true
	end
	local function nearestNPC(name)
		local npcs = path(workspace, "world", "npcs")
		local part = root()
		if not npcs or not part then return nil end
		local nearest, distance = nil, math.huge
		for _, model in ipairs(npcs:GetDescendants()) do
			if model:IsA("Model") and (searchKey(model.Name) == searchKey(name) or model:GetAttribute("NpcType") == name) then
				local d = (model:GetPivot().Position - part.Position).Magnitude
				if d < distance then nearest, distance = model, d end
			end
		end
		return nearest
	end
	local function visit(run, name, location)
		for _, choice in pairs(choices) do
			if choice.category == "NPC" and choice.name == name and (not location or choice.location == location) then
				local point = choice.xyz
				if not move(run, CFrame.new(point[1], point[2] + 1, point[3] + 3)) then return nil end
				local npc = nearestNPC(name)
				local part = root()
				if npc and part and (npc:GetPivot().Position - part.Position).Magnitude <= 30 then
					if not move(run, npc:GetPivot() * CFrame.new(0, 1, -3)) then return nil end
					return npc
				end
				return nil
			end
		end
		return nil
	end
	local knownFish = {}
	for _, name in ipairs(namefish) do knownFish[name] = true end
	local function isFish(item)
		return type(item) == "table" and item.name and (knownFish[item.name] or (item.sub and item.sub.Weight))
	end
	setupMiscCleanup(namefish, function(tool)
		local id = toolId(tool)
		if id == nil then return false end
		local inventory = data("Inventory")
		if not inventory then return false end
		local item = inventory[id] or inventory[tostring(id)] or inventory[tonumber(id)]
		return isFish(item) and item.sub and item.sub.Weight ~= nil
	end)

	sectionTitle(controls, "Automation").Position = px(3, reserve(38))
	hint("Equipment tasks run one at a time. Stop them to resume fishing.")
	command("Stop All Automation", stopAll)

	group("Auto Favorite")
	local favorites = selector("Fish to favorite", "Favorites", namefish, {})
	job("AutoFavorite", "Auto Favorite", "Favorite matching fish as they enter your backpack.", function(run)
		local sent = {}
		if #favorites() == 0 then return "Select fish to favorite first." end
		local remote = net("RE/Backpack/Favourite")
		if not remote then return "Favorite action unavailable." end
		while #favorites() > 0 do
			local selected, current = {}, {}
			for _, name in ipairs(favorites()) do selected[name] = true end
			for _, item in ipairs(tools()) do
				local id = toolId(item)
				if id and selected[item.Name] then
					if not sent[id] then
						if not send(run, remote, id, true) then return "Favorite request rejected." end
						run.wait(0.12)
					end
					current[id] = true
				end
			end
			sent = current
			run.say("Watching " .. #favorites() .. " selected fish.")
			run.wait(1)
		end
		return "Select fish to favorite first."
	end)

	group("Auto Sell on Held")
	job("AutoSellOnHeld", "Auto Sell on Held", "Sells the held fish only. Skips favorites and Shady items.", function(run)
		while true do
			local tool = held()
			local id = toolId(tool)
			if config.AutoSell or _G.__ArvaneSalePending then return "Turn off Auto Sell in Fishing first." end
			if id then
				local inventory = data("Inventory")
				local item = inventory and inventory[id]
				local sub = item and item.sub or {}
				local mutation = tostring(sub.Mutation or ""):lower()
				if not isFish(item) or not (sub.Weight or item.type == "Fish") then
					run.say("Hold a fish with inventory data.")
				elseif item.favorite or item.favourite or item.Favorite or item.Favourite or sub.Favorite or sub.Favourite
					or item.favorited or item.favourited or sub.Favorited or sub.Favourited
					or table.find(favorites(), item.name) or mutation:find("shady") or mutation:find("sludge") then
					run.say("Skipped protected fish.")
				else
					local npc = nearestNPC("Marc Merchant")
					local idle = path(npc, "description", "idle")
					if not idle then return "Marc Merchant unavailable." end
					if held() ~= tool or toolId(tool) ~= id then return "Held fish changed." end
					local ok = send(run, path(ReplicatedStorage, "events", "Sell"), {npc = npc, idle = idle, voice = 12})
					if not ok then return "Held sale unavailable or rejected." end
					run.wait(1)
					local after = data("Inventory")
					if not after or after[id] then return "Sale unconfirmed. Check your inventory." end
					run.say("Removed from inventory · " .. tool.Name)
				end
			else
				run.say("Waiting for a held fish.")
			end
			run.wait(0.8)
		end
	end, "equipment")

	group("Auto Open Bait")
	job("AutoOpenBait", "Auto Open Bait", "Opens bait crates. Confirm quantities in the game.", function(run)
		local last, count, repeats
		while true do
			local crate
			for _, item in ipairs(tools()) do
				local n = item.Name:lower()
				if n:find("bait") and (n:find("crate") or n:find("box") or n:find("pack")) then crate = item; break end
			end
			if not crate then return "No bait crates available.", true end
			local inventory = data("Inventory")
			local entry = inventory and inventory[toolId(crate)]
			local stack = entry and entry.sub and entry.sub.Stack
			repeats = last == crate and count == stack and repeats + 1 or 0
			if repeats >= 2 then return "No change. Check the quantity prompt." end
			if not equip(run, crate) then return "Could not equip bait crate." end
			last, count = crate, stack
			run.say("Opening " .. crate.Name)
			crate:Activate()
			run.wait(2)
		end
	end, "equipment")


	group("Auto Appraise")
	local mutations = selector("Target mutations", "Mutations", appraiseOptions, {})
	local appraiser = selector("Appraiser location", "Appraiser", {"Appraiser", "Drowned Appraiser"}, "Appraiser")
	-- Inventory keys and Tool.link can represent the same ID as a number or a string.
	local function fishId(tool)
		local id = toolId(tool)
		if id ~= nil and id ~= "" then return tostring(id) end
		return nil
	end
	local function fishSnapshot()
		local inventory = data("Inventory")
		if not inventory then return nil end
		-- Keep the old set of IDs even when replication updates the table in place.
		local snapshot = {}
		for id, item in pairs(inventory) do snapshot[tostring(id)] = item end
		return snapshot
	end
	local function syncFishSelection(inventory, oldId, newId)
		local spec = selectors.AppraisalIDs
		local previous, updated, seen = spec.read(), {}, {}
		local changed = false
		for _, raw in ipairs(previous) do
			local id = tostring(raw)
			if id == oldId then id = newId end
			if not seen[id] and (oldId or isFish(inventory[id])) then
				table.insert(updated, id)
				seen[id] = true
			end
			if raw ~= id then changed = true end
		end
		if changed or #updated ~= #previous then spec.write(updated) end
	end
	local function fishInventory()
		local options = {}
		local snapshot = fishSnapshot()
		if not snapshot then return options end
		if next(snapshot) and not jobs.AppraiseHeld.run and not jobs.AppraiseSelected.run then
			syncFishSelection(snapshot)
		end
		local available = {}
		for _, tool in ipairs(tools()) do
			local id = fishId(tool)
			if id then available[id] = true end
		end
		for id, item in pairs(snapshot) do
			if isFish(item) then
				local sub = item.sub or {}
				local text = item.name .. (sub.Mutation and (" · " .. sub.Mutation) or "") .. " · " .. id:sub(-6)
				if not available[id] then text ..= " · Not loaded" end
				table.insert(options, {text = text, id = id})
			end
		end
		table.sort(options, function(a, b) return a.text < b.text end)
		return options
	end
	local selectedFish, refreshFish = selector("Fish to appraise", "AppraisalIDs", fishInventory, {})
	command("Refresh Appraise Dropdown", refreshFish)
	local function matchesMutation(sub)
		for _, keyword in ipairs(mutations()) do
			if sub[keyword] == true or searchKey(sub.Mutation or "") == searchKey(keyword) then return true end
		end
		return false
	end
	local function equipFish(run, id, batch)
		local attempted
		for tick = 0, 20 do
			run.check()
			local current = held()
			if fishId(current) == id then return current end
			if current and not batch and fishId(current) then return nil, "Held item changed. Appraisal stopped." end
			if tick < 20 and tick % 5 == 0 then
				local human = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
				if not human or human.Health <= 0 then return nil, "Character not ready." end
				for _, tool in ipairs(tools()) do
					if fishId(tool) == id then
						attempted = true
						human:EquipTool(tool)
						break
					end
				end
			end
			-- EquipTool may move or replace the instance on a later frame.
			if tick < 20 then run.wait(0.15) end
		end
		if attempted then return nil, "Equip not confirmed. Hold the selected fish and retry." end
		return nil, "Fish " .. id:sub(-6) .. " not in Backpack. Hold it or refresh the list."
	end
	local function selectedForAppraisal(id, batch)
		if #mutations() == 0 then return false end
		if not batch then return true end
		for _, selected in ipairs(selectedFish()) do
			if tostring(selected) == id then return true end
		end
		return false
	end
	local function confirmFish(run, id, batch)
		if not selectedForAppraisal(id, batch) then return nil, "Selection changed." end
		-- Dialogue may unequip the fish. Don't override a different held fish.
		return equipFish(run, id, false)
	end
	local function appraisalResult(run, id, fish, name, previous, before)
		-- Wait for both the inventory and the tool to replicate before spending again.
		for attempt = 1, 20 do
			run.wait(attempt == 1 and 0.6 or 0.2)
			local after = fishSnapshot()
			run.check()
			if not after then continue end
			local key = id
			if not after[id] then
				-- A re-roll can replace the inventory entry. Never substitute an existing duplicate.
				local linked = fishId(fish)
				if linked and not previous[linked] and isFish(after[linked]) and after[linked].name == name then
					key = linked
				else
					local replacement
					for candidate, item in pairs(after) do
						if not previous[candidate] and isFish(item) and item.name == name then
							if replacement then return nil, "Multiple new fish. Refresh and select the right one." end
							replacement = candidate
						end
					end
					if not replacement then continue end
					-- A newly created Tool can be returned to the Backpack instead of the character.
					local found = false
					for _, tool in ipairs(tools()) do
						if fishId(tool) == replacement then found = true; break end
					end
					if not found then continue end
					key = replacement
				end
			end
			local item = after[key]
			if not isFish(item) or item.name ~= name or not item.sub then continue end
			local sub = item.sub
			if key ~= id then syncFishSelection(after, id, key) end
			if key ~= id or matchesMutation(sub) or sub.Mutation ~= before[1] or sub.Weight ~= before[2]
				or sub.Shiny ~= before[3] or sub.Sparkling ~= before[4] then
				return key, sub
			end
		end
		return nil, "No confirmed result. Check the fish before retrying."
	end
	local function appraise(run, batch)
		local other = batch and jobs.AppraiseHeld or jobs.AppraiseSelected
		other.status.Text, other.status.TextColor3 = other.help, C.muted
		if #mutations() == 0 then return "Select at least one target mutation." end
		local ids = batch and table.clone(selectedFish()) or {fishId(held())}
		if #ids == 0 then return batch and "Select inventory fish first." or "Hold a fish first." end
		local dialog = net("RF/DialogInteract")
		if not dialog then return "Appraiser dialogue unavailable." end
		if not returnAfter(run) then return "Waiting for character." end
		local which = appraiser()
		local npc
		for i, raw in ipairs(ids) do
			local id = tostring(raw)
			while #mutations() > 0 do
				if not selectedForAppraisal(id, batch) then return "Selection changed." end
				local inv = fishSnapshot()
				run.check()
				if not inv then return "Inventory data unavailable. Try again shortly." end
				local item = inv[id]
				if not isFish(item) then return "Fish missing. Refresh your selection." end
				local sub = item.sub or {}
				if matchesMutation(sub) then break end
				run.say("Equipping " .. item.name .. " · " .. id:sub(-6))
				local fish, reason = equipFish(run, id, batch)
				if not fish then return reason end
				run.say(("Appraising %d/%d · %s"):format(i, #ids, item.name))
				if not npc then npc = visit(run, which) end
				if not npc or not prompt(run, npc) then return "Appraiser prompt unavailable." end
				run.wait(1)
				fish, reason = confirmFish(run, id, batch)
				if not fish then return reason end
				if not send(run, dialog, 1, 1) then return "Dialogue rejected." end
				run.wait(0.3)
				fish, reason = confirmFish(run, id, batch)
				if not fish then return reason end
				inv = fishSnapshot()
				run.check()
				if not inv or not isFish(inv[id]) or inv[id].name ~= item.name then return "Fish no longer available." end
				fish = held()
				if fishId(fish) ~= id or not selectedForAppraisal(id, batch) then return "Selection changed." end
				sub = inv[id].sub or {}
				if matchesMutation(sub) then break end
				local before = {sub.Mutation, sub.Weight, sub.Shiny, sub.Sparkling}
				if not send(run, dialog, which == "Drowned Appraiser" and 6 or 3, 1) then return "Appraisal rejected." end
				local nextId, nextSub = appraisalResult(run, id, fish, item.name, inv, before)
				if not nextId then return nextSub end
				id = nextId
				if matchesMutation(nextSub) then break end
			end
			if #mutations() == 0 then return "Select a target mutation." end
		end
		return "Target matched for " .. #ids .. " fish.", true
	end
	job("AppraiseHeld", "Auto Appraise on Held", "Rerolls the held fish until a target matches. Costs C$.", function(run)
		return appraise(run, false)
	end, "equipment")
	job("AppraiseSelected", "Auto Appraise All Selected Fish", "Appraises each selected fish. Costs C$ per attempt.", function(run)
		return appraise(run, true)
	end, "equipment")

	group("Auto Enchant")
	local pickEnchant = selector("Target enchant", "Enchants", {"None", table.unpack(enchanList)}, "None")
	local function enchants()
		local value = pickEnchant()
		return value ~= "None" and {value} or {}
	end
	local function cycle()
		local object = path(ReplicatedStorage, "world", "cycle")
		return object and object.Value
	end
	job("AutoEnchant", "Auto Enchant", "Rolls at night using your held relic, or an Enchant Relic.", function(run)
		if #enchants() == 0 then
			print("[AutoEnchant] Pilih enchant target dulu")
			return "Select a target enchant first."
		end
		local ok, helper = pcall(function()
			return require(ReplicatedStorage.shared.modules.SharedDataHelper)
		end)
		if not ok then return "Cannot load SharedDataHelper." end
		local interact = net("RF/EnchantAltar/Interact")
		if not interact then return "Altar remote not found." end
		local rod = selectedRodName()
		if not rod then return "Select a rod first." end
		local atAltar = false
		while #enchants() > 0 do
			if selectedRodName() ~= rod then return "Selected rod changed." end
			local read, record = pcall(helper.indexNewFormat, player, {"Rods", rod})
			run.check()
			if not read or not record then return "Cannot read rod data." end
			for _, target in ipairs(enchants()) do
				for _, current in ipairs({record.enchant or "none", record.secondaryEnchant or "none"}) do
					if searchKey(tostring(current)) == searchKey(target) then return "Matched " .. target .. ".", true end
				end
			end
			if record.keeperboundActive then return "Rod is Keeperbound. Talk to the Keeper Warden first." end
			local shift = path(ReplicatedStorage, "world", "cycle_timeshift")
			if cycle() ~= "Night" and (not shift or math.abs(shift.Value - 0.04) < 0.001) then
				run.say("Waiting for night.")
				run.wait(3)
				continue
			end
			if not atAltar then
				if not returnAfter(run) or not move(run, CFrame.new(1310.5, -799.4, -87.7)) then return "Character not ready." end
				atAltar = true
				run.wait(1)
			end
			local relic = held()
			if not relic or not relic.Name:find("Relic", 1, true) then
				relic = nil
				for _, tool in ipairs(tools()) do
					if tool.Name == "Enchant Relic" then relic = tool; break end
				end
				if not relic then return "No Enchant Relic found." end
				if not equip(run, relic) then return "Could not equip the relic." end
				run.wait(0.5)
			end
			run.say("Enchanting with " .. relic.Name .. "...")
			local sent, accepted, message = pcall(function()
				return interact:InvokeServer(relic.Name)
			end)
			run.check()
			if not sent then
				warn("[AutoEnchant]", accepted)
				return "Altar request failed."
			end
			if not accepted then
				print("[AutoEnchant]", message)
				return tostring(message or "Altar rejected the relic."):gsub("<.->", "")
			end
			run.wait(3)
		end
		return "Select a target enchant first."
	end, "equipment")

	group("Treasure Tools")
	command("Teleport to Jack Marrow", function()
		for _, choice in pairs(choices) do
			if choice.category == "NPC" and choice.name == "Jack Marrow" then choice.onSelect(); break end
		end
	end)
	job("RepairMap", "Repair Map", "Teleports to Jack Marrow and repairs your treasure maps.", function(run)
		-- Same call as Autos.lua: equip the map, then invoke Jack Marrow's repairmap remote.
		local maps = {}
		for _, tool in ipairs(tools()) do
			if tool.Name == "Treasure Map" then table.insert(maps, tool) end
		end
		if #maps == 0 then return "No tool named Treasure Map found." end
		if not move(run, CFrame.new(-2826, 215, 1518)) then return "Character not ready." end
		local repair
		for _ = 1, 20 do
			repair = path(workspace, "world", "npcs", "Jack Marrow", "treasure", "repairmap")
			if not repair then
				for _, container in ipairs({workspace, ReplicatedStorage}) do
					for _, item in ipairs(container:GetDescendants()) do
						if item:IsA("RemoteFunction") and item.Name:lower() == "repairmap" then repair = item; break end
					end
					if repair then break end
				end
				if repair then print("[RepairMap] found", repair:GetFullName()) end
			end
			if repair then break end
			run.say("Waiting for Jack Marrow to load...")
			run.wait(0.5)
		end
		if not repair then return "No repairmap remote found anywhere." end
		if not repair:IsA("RemoteFunction") then return "repairmap is a " .. repair.ClassName .. "." end
		run.wait(1)
		local reply = "none"
		for i, tool in ipairs(maps) do
			if not equip(run, tool) then return "Could not equip map " .. i .. "." end
			run.wait(0.35)
			run.say(("Repairing map %d/%d"):format(i, #maps))
			local ok, result, detail = pcall(function()
				return repair:InvokeServer()
			end)
			run.check()
			reply = tostring(result) .. (detail and (" " .. tostring(detail)) or "")
			print("[RepairMap]", i, ok, result, detail)
			if not ok then return "Remote error: " .. reply end
			run.wait(1)
		end
		return ("Sent %d. Last reply: %s"):format(#maps, reply), true
	end, "equipment", true)
	job("CollectTreasure", "Collect Treasure", "Visit loaded chests. Tap again to stop.", function(run)
		local chests = path(workspace, "world", "chests")
		if not chests or not returnAfter(run) then return "No chests loaded." end
		local count = 0
		for _, part in ipairs(chests:GetDescendants()) do
			if part:IsA("BasePart") and part:FindFirstChild("ChestSetup") then
				if not move(run, part.CFrame * CFrame.new(0, 2, 2)) then return "Character changed." end
				if prompt(run, part) then count += 1 end
				run.say("Chest interactions · " .. count)
				run.wait(1)
			end
		end
		return "Chest interactions · " .. count, true
	end, "equipment", true)

	group("Auto Treasure Appraise")
	local treasureTarget = selector("Treasure mutation", "Treasure", {"Big", "Giant"}, "Big")
	local function hasTarget(container)
		if not container then return false end
		for _, item in ipairs(container:GetChildren()) do
			local title = item:FindFirstChild("ItemName")
			if title and title.Text:lower():find(treasureTarget():lower(), 1, true) then return true end
		end
		return false
	end
	job("AutoTreasureAppraise", "Auto Treasure Appraise", "Runs while the event appraisal service is available.", function(run)
		local function service(method, request)
			return net((request and "RF/" or "RE/") .. "EventAppraiseService/" .. method)
		end
		local request, begin = service("RequestAppraiseUI"), service("StartAppraise")
		local selectSlot, take = service("SelectIndex", true), service("TakeNow")
		if not request or not begin or not selectSlot or not take then return "Treasure appraisal unavailable." end
		while true do
			if hasTarget(path(playerGui, "backpack", "hotbar")) or hasTarget(path(playerGui, "backpack", "inventory", "itemContainer")) then
				return "Target found in inventory.", true
			end
			if not send(run, request) then return "Could not open appraisal." end
			run.wait(0.5)
			local items = path(playerGui, "EventAppraise", "EventAppraise", "List")
			if not items then return "Appraisal UI unavailable." end
			if not send(run, begin) then return "Appraisal rejected." end
			run.wait(0.8)
			for row = 0, 6 do
				run.say("Selecting treasure row " .. (row + 1) .. " of 7")
				local selected = false
				for slot = row * 3 + 1, row * 3 + 3 do
					local ok, result = send(run, selectSlot, slot)
					if ok and result then selected = true; break end
				end
				if not selected then return "Row unavailable. Check your treasure." end
				run.wait(0.25)
			end
			run.wait(0.5)
			if not items:FindFirstChildWhichIsA("TextLabel", true) then return "No appraisal results available." end
			local matched = hasTarget(items)
			if not send(run, take) then return "Could not take the results." end
			if matched then return "Target found. Check your inventory.", true end
			run.wait(1.5)
		end
	end, "equipment")


	group("Auto Angler")
	local anglerLocations = {}
	for _, choice in pairs(choices) do
		if choice.category == "NPC" and choice.name == "Angler" then
			table.insert(anglerLocations, choice.location)
		end
	end
	table.sort(anglerLocations)
	local angler = selector("Quest Angler location", "Angler", anglerLocations, "Moosewood")
	local function quest()
		local folder = path(stats(), "Quests")
		if folder then
			for _, q in ipairs(folder:GetChildren()) do
				if q.Name:find("Angler Quest", 1, true) then
					local skip = {AutoComplete = true, Icon = true, Tracking = true}
					for _, child in ipairs(q:GetChildren()) do
						if not skip[child.Name] and not child.Name:find("_Goal", 1, true) then
							return child.Name, q:IsA("StringValue") and q.Value or ""
						end
					end
					return nil, ""
				end
			end
		end
		local quests = data("quests")
		for key, q in pairs(quests or {}) do
			if tostring(key):lower():find("angler", 1, true) and type(q) == "table" then
				local text = tostring(q.Description or q.Text or q.Value or "")
				local target = q.Fish or q.Target or q.FishName
				if type(target) ~= "string" then
					target = nil
					for _, fish in ipairs(namefish) do
						if (not target or #fish > #target) and text:lower():find(fish:lower(), 1, true) then target = fish end
					end
				end
				return target, text
			end
		end
		if not folder and not quests then return nil, nil end
		return false, ""
	end
	local function fishingZone(description, location)
		local zones = path(workspace, "zones", "fishing")
		local best
		for _, zone in ipairs(zones and zones:GetChildren() or {}) do
			if zone:IsA("BasePart") and (not best or #zone.Name > #best.Name) and
				searchKey(description):find(searchKey(zone.Name), 1, true) then best = zone end
		end
		if not best and zones then best = zones:FindFirstChild(location) end
		if best and best:IsA("BasePart") then return best.CFrame * CFrame.new(0, best.Size.Y / 2 + 3, 0) end
		for _, choice in pairs(choices) do
			if choice.category == "NPC" and choice.name == "Angler" and choice.location == location then
				return CFrame.new(choice.xyz[1], choice.xyz[2] + 1, choice.xyz[3] + 3)
			end
		end
		return nil
	end
	job("AutoAngler", "Auto Angler", "Accept, fish and hand in quests at the selected Angler.", function(run)
		if not returnAfter(run) then return "Character not ready." end
		local dialog = net("RF/DialogInteract")
		if not dialog then return "Dialogue unavailable." end
		local fishingFor, lastRequest, attempts
		while true do
			local target, description = quest()
			run.check()
			if not description then return "Quest data unavailable." end
			if target == nil then return "Cannot identify the requested fish." end
			local location = angler()
			for _, areaName in ipairs(anglerLocations) do
				if description:lower():find(areaName:match("^([^/]+)"):lower():gsub("%s+$", ""), 1, true) then
					location = areaName
					break
				end
			end
			local catch
			for _, tool in ipairs(tools()) do if tool.Name == target then catch = tool; break end end
			if not target or catch then
				run.mode("tools")
				fishingFor = nil
				local request = target or "New quest"
				attempts = lastRequest == request and attempts + 1 or 1
				lastRequest = request
				if attempts > 2 then return "Quest unchanged. Check the Angler dialogue." end
				run.say(catch and ("Returning " .. target) or ("Requesting quest · " .. location))
				local npc = visit(run, "Angler", location)
				if catch and not equip(run, catch) then return "Could not equip the quest fish." end
				if not prompt(run, npc) then return "Angler prompt unavailable." end
				run.wait(0.8)
				if not send(run, dialog, 1, 1) then return "Angler dialogue rejected." end
				run.wait(2)
			else
				lastRequest = nil
				if fishingFor ~= target then
					local cf = fishingZone(description, location)
					if not cf or not move(run, cf) then return "Fishing location unavailable." end
					fishingFor = target
					run.mode("angler")
					run.say("Fishing for " .. target .. " · " .. location)
				end
				run.wait(1.5)
			end
		end
	end, "equipment")

	group("Auto Totem")
	local day = selector("Day totems", "SelectedDayTotems", totemOptions, {})
	local night = selector("Night totems", "SelectedNightTotems", totemOptions, {})
	local function stack(name)
		local inventory = data("Inventory")
		if not inventory then return nil end
		local total = 0
		for _, item in pairs(inventory) do
			if type(item) == "table" and item.name == name then
				total += (item.sub and item.sub.Stack) or 1
			end
		end
		return total
	end
	job("AutoTotemToggle", "Auto Multi Totem", "Use each selected totem once per day or night.", function(run)
		local previous, used = nil, {}
		while #day() + #night() > 0 do
			local now = cycle()
			if now ~= "Day" and now ~= "Night" then return "World cycle unavailable." end
			if previous ~= now then previous, used = now, {} end
			local chosen = now == "Day" and day() or night()
			local missing = 0
			for _, name in ipairs(chosen) do
				if cycle() ~= now then break end
				if not used[name] and table.find(totemOptions, name) then
					local item = path(player.Character, name) or path(player, "Backpack", name)
					local before = stack(name)
					if not before then return "Inventory unavailable." end
					if item and item:IsA("Tool") and before > 0 then
						run.mode("tools")
						if not equip(run, item) then return "Could not equip " .. name end
						if cycle() ~= now then break end
						run.say("Using " .. name)
						item:Activate()
						run.wait(4)
						local after = stack(name)
						if not after or after >= before then return name .. " use unconfirmed." end
						used[name] = true
					else
						missing += 1
					end
				end
			end
			run.mode(nil)
			run.say(now .. " · " .. (missing > 0 and (missing .. " unavailable") or "Waiting for cycle change"))
			run.wait(2)
		end
		return "Choose day or night totems first."
	end, "equipment")
	local function coins()
		local cash = path(stats(), "Stats", "coins") or path(player, "leaderstats", "C$")
		return cash and tonumber(cash.Value)
	end

	-- A totem can stream in after leaving a waypoint. Watch only world.interactables.
	local function watchAurora(run, visited)
		local folder, added
		local candidates = {}
		local function track(obj)
			if (obj:IsA("Model") or obj:IsA("BasePart")) and searchKey(obj.Name) == "auroratotem" then
				candidates[obj] = true
			end
		end
		local restorePosition = run.finish
		run.finish = function()
			if added then added:Disconnect() end
			restorePosition()
		end
		return function(part)
			local current = path(workspace, "world", "interactables")
			if folder ~= current then
				if added then added:Disconnect(); added = nil end
				table.clear(candidates)
				folder = current
				if folder then
					added = folder.DescendantAdded:Connect(track)
					for _, obj in ipairs(folder:GetDescendants()) do track(obj) end
				end
			end
			if not current then return nil end
			local closest, distance = nil, math.huge
			for obj in pairs(candidates) do
				if not obj:IsDescendantOf(current) or searchKey(obj.Name) ~= "auroratotem" then
					candidates[obj] = nil
				elseif not candidates[obj.Parent] and (obj:IsA("BasePart") or obj:FindFirstChildWhichIsA("BasePart", true)) then
					local point = obj:GetPivot().Position
					local d = (part.Position - point).Magnitude
					if d < distance and not visited(point) then
						closest, distance = obj, d
					end
				end
			end
			return closest
		end
	end

	-- Show only transaction status and user-facing fields, never dump a whole response.
	local function auroraReply(reply)
		local parts = {}
		local alreadyPurchased = false
		local function add(value, depth)
			if #parts >= 6 then return end
			if type(value) == "table" and depth < 2 then
				for _, key in ipairs({"code", "Code", "errorCode", "reason", "Reason", "message", "Message", "error", "Error", "status"}) do
					if value[key] ~= nil then add(value[key], depth + 1) end
				end
				for i = 1, 2 do add(value[i], depth + 1) end
			elseif type(value) == "number" or type(value) == "string" then
				local text = tostring(value):gsub("%s+", " "):match("^%s*(.-)%s*$")
				if text and text ~= "" and not table.find(parts, text) then
					local reason = text:lower():gsub("’", "'"):gsub("%.$", "")
					if reason == "you've already purchased this totem" or reason == "you have already purchased this totem" then
						alreadyPurchased = true
					end
					table.insert(parts, text)
				end
			end
		end
		-- pcall and send contribute the first two values.
		for i = 3, reply.n do add(reply[i], 0) end
		local result = reply[3]
		local flag = if type(result) == "table" then result.success else result
		if type(flag) == "boolean" then
			if not flag and #parts == 0 then return "false (no reason provided)", false end
			table.insert(parts, 1, tostring(flag))
		end
		if #parts == 0 then return result == nil and "No reply" or "No message or code", false end
		local text = table.concat(parts, " · ")
		local cut = utf8.offset(text, 161)
		return cut and (text:sub(1, cut - 1) .. "…") or text, alreadyPurchased
	end

	group("Auto Buy Aurora")
	job("AutoBuyAurora", "Auto Buy Aurora", "Spends 500,000 C$ per totem. Repeats while affordable.", function(run)
		local cost = 500000
		local purchase = net("RF/AuroraTotem/Purchase")
		if not purchase then return "Aurora purchase unavailable." end
		local part = root()
		if not part or not returnAfter(run) then return "Character not ready." end
		local visitedSpots = {}
		local bought, skipped, rejected, nextSpot = 0, 0, 0, 1
		local lastRejection = ""
		local function visited(point)
			for _, previous in ipairs(visitedSpots) do
				if (point - previous).Magnitude <= 3 then return true end
			end
			return false
		end
		local function summary()
			return ("Bought %d · Skipped %d · Rejected %d"):format(bought, skipped, rejected)
		end
		local nearest = watchAurora(run, visited)
		while #visitedSpots < #auroraCoordinates do
			local balance = coins()
			if not balance then return "C$ balance unavailable." end
			if balance < cost then break end
			local found = nearest(part)
			-- Resume the route after each purchase or skip, even when a model streams out.
			while not found and nextSpot <= #auroraCoordinates do
				local i, v = nextSpot, auroraCoordinates[nextSpot]
				nextSpot += 1
				local waypoint = CFrame.new(v[1], v[2], v[3])
				if visited(waypoint.Position) then continue end
				run.say(("Searching for Aurora · %d/%d\n%s"):format(i, #auroraCoordinates, summary()))
				if not move(run, waypoint) then return "Character changed." end
				if not path(workspace, "world", "interactables") then
					run.say("Waiting for world interactables...")
					for _ = 1, 20 do
						run.wait(0.25)
						if path(workspace, "world", "interactables") then break end
					end
					if not path(workspace, "world", "interactables") then return "World interactables did not load." end
				end
				for attempt = 1, 4 do
					if attempt > 1 then run.wait(0.2) end
					if part ~= root() then return "Character changed." end
					found = nearest(part)
					if found then break end
				end
			end
			if not found then
				return ("Route complete · %d spots\n%s"):format(#auroraCoordinates, summary()) .. lastRejection, true
			end

			run.say("Aurora found. Moving into range...")
			local point = found:GetPivot().Position
			if (part.Position - point).Magnitude > 6 then
				if not move(run, CFrame.new(point.X, point.Y + 2, point.Z + 3)) then return "Character changed." end
			else
				run.wait(0.2)
			end
			local previous = stack("Aurora Totem")
			local before = coins()
			if not before then return "C$ balance unavailable." end
			if before < cost then break end
			local folder = path(workspace, "world", "interactables")
			if part ~= root() then return "Character changed." end
			if not folder or not found:IsDescendantOf(folder) or searchKey(found.Name) ~= "auroratotem" then
				return "Aurora Totem disappeared before purchase."
			end
			point = found:GetPivot().Position
			local distance = (part.Position - point).Magnitude
			if distance > 6 then return "Aurora Totem is out of reach." end

			local target = ("GPS %.0f, %.0f, %.0f · %.1f studs"):format(point.X, point.Y, point.Z, distance)
			local attempt = ("Attempt %d · "):format(#visitedSpots + 1)
			local request = "Buying Aurora Totem... " .. attempt .. summary() .. "\n" .. target
			run.say(request)
			print("[Arvane] Auto Buy Aurora · " .. request)
			local reply = table.pack(pcall(send, run, purchase, found))
			run.check()
			local function report(status, detail)
				local message = status .. " " .. attempt .. summary() .. "\n" .. detail .. "\n" .. target
				print("[Arvane] Auto Buy Aurora · " .. message)
				return message
			end
			if not reply[1] then
				return report("Request failed.", "Call error: " .. tostring(reply[2]))
			end
			local accepted, result = reply[2], reply[3]
			local response, alreadyPurchased = auroraReply(reply)
			local detail = "Server: " .. response
			if not accepted then
				if reply.n < 3 then return report("Request unavailable.", "No purchase response.") end
				-- A refusal applies to this spot. Never submit it again during this run.
				table.insert(visitedSpots, point)
				if alreadyPurchased then
					skipped += 1
					run.say(report("Already purchased. Skipping.", detail))
				else
					rejected += 1
					lastRejection = "\nLast rejection: " .. response .. "\n" .. target
					run.say(report("Purchase rejected. Skipping.", detail))
					local reason = response:gsub("^false · ", "")
					if reason == "false (no reason provided)" then reason = "Purchase rejected. No reason provided." end
					notifyError("Auto Buy Aurora", reason, target)
				end
				run.wait(alreadyPurchased and 1 or 0.25)
				continue
			end
			-- Never retry a purchase while its inventory or balance update may still be in flight.
			run.say(report("Confirming purchase.", detail))
			local confirmed = false
			local success = result == true or (type(result) == "table" and result.success == true)
			for _ = 1, 20 do
				run.wait(0.25)
				local after = coins()
				if after and before - after == cost then
					local current = previous and stack("Aurora Totem")
					if success or (current and current > previous) then
						confirmed = true
						break
					end
				end
			end
			if not confirmed then return report("Purchase unconfirmed. Check C$ and inventory.", detail) end
			table.insert(visitedSpots, point)
			bought += 1
			run.say(summary() .. "\n" .. detail .. "\n" .. target)
		end
		if #visitedSpots == 0 then return "Requires 500,000 C$." end
		return ("Aurora Totems bought · %d · Skipped %d · Rejected %d"):format(bought, skipped, rejected) .. lastRejection, true
	end, "equipment", false, 106)


	-- Misc only. Opt in each session. No reporting endpoint or application shutdown.
	local staffStatus = label(pages.Misc, "", px(6, 257), dim(1, -16, 0, 46), 12, C.muted)
	staffStatus.TextWrapped = true
	local staffHelp = "Leaves this server if a staff role is found. No external reports."
	staffStatus.Text = staffHelp
	local groupService = game:GetService("GroupService")
	local roles = {
		mod = true, moderator = true, admin = true, administrator = true, staff = true,
		dev = true, developer = true, owner = true, founder = true, supervisor = true,
		manager = true, management = true, executive = true, president = true,
		director = true, chairman = true, chairwoman = true, chairperson = true, tester = true,
	}
	local function staffRole(other)
		local result = groupService:GetRolesInGroupAsync(other.UserId, game.CreatorId)
		for _, entry in ipairs(result.Roles or {}) do
			local name = entry.Name:lower()
			for word in name:gmatch("%a+") do
				if roles[word] then return true end
			end
			if name:find("content creator", 1, true) then return true end
		end
		return other:IsInGroupAsync(1200769)
	end
	local generation = 0
	local function checkPlayer(other)
		if not switches.AntiStaff or other == player then return end
		local ticket = generation
		task.spawn(function()
			if disposed or ticket ~= generation then return end
			local ok, staff = pcall(staffRole, other)
			if disposed or ticket ~= generation or not switches.AntiStaff or other.Parent ~= Players then return end
			if not ok then
				staffStatus.Text = "Some roles could not be checked."
			elseif staff then
				generation += 1
				stopAll()
				player:Kick("Arvane · Anti Staff detected a staff role. You left the server.")
			end
		end)
	end
	local renderStaff
	local function setStaff(on)
		generation += 1
		staffStatus.Text = staffHelp
		if not on then return end
		if game.CreatorType ~= Enum.CreatorType.Group then
			staffStatus.Text = "This experience has no creator group."
			switches.AntiStaff = false
			renderStaff()
			return
		end
		staffStatus.Text = "Watching staff roles. A match will disconnect you."
		for _, other in ipairs(Players:GetPlayers()) do checkPlayer(other) end
	end
	renderStaff = toggle(pages.Misc, "Anti Staff", switches, "AntiStaff", 200, 52, setStaff)
	listen(Players.PlayerAdded, checkPlayer)
	table.insert(syncRefreshers, function()
		switches.AntiStaff = false
		setStaff(false)
		renderStaff()
	end)

	closePicker()
end
setupAutomation()

-- Perfect Catch percentage
local sliderCard = rect(fishSettings, "Perfect Catch", px(2, 48), dim(1, -8, 0, 104), C.card, 11)
outline(sliderCard)
label(sliderCard, "Perfect Catch", px(15, 7), dim(1, -94, 0, 32), 14, C.text, bold)
local valueLabel = label(sliderCard, "", dim(1, -77, 0, 7), px(62, 32), 15, accent, bold)
valueLabel.TextXAlignment = Enum.TextXAlignment.Right
local hit = button(sliderCard, "Slider", px(49, 44), dim(1, -98, 0, 46))
hit.Selectable = false
local bar = rect(hit, "Track", dim(0, 9, 0.5, -3), dim(1, -18, 0, 6), C.line, 4)
local fill = rect(bar, "Fill", px(0, 0), full, accent, 4)
local knob = rect(bar, "Thumb", UDim2.fromScale(1, 0.5), px(18, 18), C.text, 9)
knob.AnchorPoint = center
outline(knob, accent, 0, 2)

local function setChance(n, fireSave)
	local chance = math.clamp(math.floor(n + 0.5), 0, 100)
	config.PerfectCatchChance = chance
	valueLabel.Text = chance .. "%"
	fill.Size = UDim2.fromScale(chance / 100, 1)
	knob.Position = UDim2.fromScale(chance / 100, 0.5)
	if fireSave then
		saveConfig()
		uiAction:Fire("PerfectCatchChance", chance)
	end
end
setChance(config.PerfectCatchChance or 100, false)
table.insert(syncRefreshers, function() setChance(config.PerfectCatchChance or 100, false) end)

for _, step in ipairs({-1, 1}) do
	local pos = step < 0 and px(8, 47) or dim(1, -48, 0, 47)
	local b = button(sliderCard, step < 0 and "Minus" or "Plus", pos, px(40, 40), C.bar, 9)
	hover(b, C.bar, C.hover)
	label(b, step < 0 and "−" or "+", px(0, 0), full, 20, C.text, bold).TextXAlignment = Enum.TextXAlignment.Center
	b.Activated:Connect(function() setChance((config.PerfectCatchChance or 100) + step, true) end)
end
local function bindSlider(surface, applyX)
	surface.InputBegan:Connect(function(input)
		if confirming or minimized or sliderInput or drag then return end
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			sliderInput = {input = input, applyX = applyX}
			applyX(input.Position.X)
		end
	end)
end
bindSlider(hit, function(x)
	local width = bar.AbsoluteSize.X
	if width > 0 then setChance(100 * (x - bar.AbsolutePosition.X) / width, true) end
end)
listen(Input.InputChanged, function(input)
	if not sliderInput then return end
	local mouse = sliderInput.input.UserInputType == Enum.UserInputType.MouseButton1
	if input == sliderInput.input or (mouse and input.UserInputType == Enum.UserInputType.MouseMovement) then
		sliderInput.applyX(input.Position.X)
	end
end)
listen(Input.InputEnded, function(input)
	if not sliderInput then return end
	local mouse = sliderInput.input.UserInputType == Enum.UserInputType.MouseButton1
	if input == sliderInput.input or (mouse and input.UserInputType == Enum.UserInputType.MouseButton1) then
		sliderInput = nil
	end
end)

-- Fishing settings sliders and configuration controls
local function makeMiniSlider(parent, title, y, minV, maxV, step, suffix, getter, setter)
	local card = rect(parent, title, px(2, y), dim(1, -8, 0, 62), C.card, 10)
	outline(card)
	label(card, title, px(14, 6), dim(1, -90, 0, 20), 13, C.text, bold)
	local vLbl = label(card, "", dim(1, -78, 0, 6), px(64, 20), 13, accent, bold)
	vLbl.TextXAlignment = Enum.TextXAlignment.Right
	local tr = rect(card, "Track", px(14, 36), dim(1, -28, 0, 8), C.base, 4)
	local fl = rect(tr, "Fill", px(0, 0), dim(0, 0, 1, 0), accent, 4)
	local sliderHit = button(card, "Slider", px(4, 24), dim(1, -8, 0, 34))
	sliderHit.Selectable = false
	local function render()
		local v = math.clamp(tonumber(getter()) or minV, minV, maxV)
		local p = (maxV == minV) and 0 or ((v - minV) / (maxV - minV))
		fl.Size = dim(p, 0, 1, 0); vLbl.Text = tostring(v) .. (suffix or "")
	end
	local function applyX(x)
		local w = tr.AbsoluteSize.X
		if w <= 0 then return end
		local p = math.clamp((x - tr.AbsolutePosition.X) / w, 0, 1)
		local sn = math.clamp(math.floor((minV + p * (maxV - minV)) / step + 0.5) * step, minV, maxV)
		if sn == getter() then return end
		setter(sn); render(); saveConfig()
	end
	bindSlider(sliderHit, applyX)
	table.insert(syncRefreshers, render); render()
	return card
end

toggle(fishSettings, "Bar Size Full", config, "barSize", 162, 60, saveConfig)
makeMiniSlider(fishSettings, "Break Streak Count", 232, 1, 50, 1, "",
	function() return config.BreakStreakCount end,
	function(v) config.BreakStreakCount = v end
)
makeMiniSlider(fishSettings, "Auto Sell Interval", 302, 1, 120, 1, "s",
	function() return config.AutoSellInterval end,
	function(v)
		config.AutoSellInterval = v
		restartSellTimer()
	end
)

local cfgRow = rect(fishSettings, "ConfigButtons", px(2, 408), dim(1, -8, 0, 36))
action(cfgRow, "Save", dim(0, 0, 0, 0), dim(0.33, -4, 1, 0), function() saveConfig() end)
action(cfgRow, "Load", dim(0.33, 2, 0, 0), dim(0.33, -4, 1, 0), function()
	loadConfig()
	for _, fn in ipairs(syncRefreshers) do pcall(fn) end
end)
action(cfgRow, "Reset", dim(0.66, 4, 0, 0), dim(0.34, -4, 1, 0), function()
	resetConfig()
	settings.AntiAFK = true
	for _, fn in ipairs(syncRefreshers) do pcall(fn) end
end)

local help = label(fishSettings, "Drag the slider or use + and − to adjust the percentage.", px(4, 452), dim(1, -12, 0, 36), 13, C.muted, regular)
help.TextWrapped, help.TextYAlignment = true, Enum.TextYAlignment.Top

-- Follow the visible metronome. The game scores each tap.
local function setupLullaby(status)
	local connection: RBXScriptConnection?
	local meter, needle, reelTick
	local candidates = {}
	local attempts, skipped, zone, nextScan = 0, 0, nil, 0
	local function reset(current)
		meter, needle, reelTick = current, nil, _G.ReelStartTick
		attempts, skipped, zone, nextScan = 0, 0, nil, 0
		table.clear(candidates)
	end
	local function display(message)
		if status.Text ~= message then status.Text = message end
	end
	local function visible(obj)
		while obj and obj ~= playerGui do
			if obj:IsA("GuiObject") and not obj.Visible then return false end
			obj = obj.Parent
		end
		return obj == playerGui
	end

	-- Look for actual rotation. A static outline or an inherited rotation is not a beat.
	local function movingArm()
		if needle and needle:IsDescendantOf(meter) and visible(needle) then return needle end
		local now = os.clock()
		if now >= nextScan then
			nextScan = now + 0.3
			table.clear(candidates)
			for _, obj in ipairs(meter:GetDescendants()) do
				if obj:IsA("GuiObject") and visible(obj) then candidates[obj] = obj.Rotation end
			end
			return nil
		end
		local moving, count = nil, 0
		for obj, initial in pairs(candidates) do
			local angle = obj.Rotation
			if math.abs(angle - initial) > 0.2 and math.abs(angle) <= 91
				and obj:IsDescendantOf(meter) and visible(obj) then
				local name = obj.Name:lower()
				if name:find("pendulum") or name:find("needle") or name:find("pointer") or name == "arm" then
					return obj
				end
				moving, count = obj, count + 1
			end
		end
		if count == 1 then return moving end
		return nil
	end

	-- Angle is measured from vertical. Aim inside the bright sections of each pattern.
	local function beat(angle)
		local mode = config.LullabyRodMode
		if math.abs(angle) > 91 then return nil end
		if mode == "Quickening Symphony" then return angle <= -25 and "left" or nil end
		if mode == "Fortuitous Harmony" then return angle >= 25 and "right" or nil end
		if mode ~= "Strengthening Melody" and math.abs(angle) >= 80 then
			return angle < 0 and "left" or "right"
		end
		if (mode == "Resistant Composition" or mode == "Strengthening Melody") and math.abs(angle) <= 5 then
			return "center"
		end
		return nil
	end

	local function tap(bar)
		if confirming or drag or sliderInput or GuiService.MenuIsOpen or Input:GetFocusedTextBox()
			or Input:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return false end
		local size, pos = bar.AbsoluteSize, bar.AbsolutePosition
		if size.X <= 0 or size.Y <= 0 then return false end
		local inset = GuiService:GetGuiInset()
		local y = math.round(pos.Y + size.Y / 2)
		for _, fraction in ipairs({0.5, 0.25, 0.75}) do
			local x = math.round(pos.X + size.X * fraction)
			local blocked = false
			for _, item in ipairs(playerGui:GetGuiObjectsAtPosition(x, y)) do
				if item:IsA("GuiButton") or item:IsA("TextBox") or item:IsA("ScrollingFrame") then
					blocked = true
					break
				end
			end
			if not blocked then
				sendClick(x + inset.X, y + inset.Y)
				return true
			end
		end
		return false
	end

	local function stop()
		if connection then connection:Disconnect(); connection = nil end
		reset(nil)
	end
	local function update()
		if disposed or not config.AutoLullaby then stop(); return end
		local character = player.Character
		local reel = playerGui:FindFirstChild("reel")
		local bar = reel and reel:IsA("ScreenGui") and reel.Enabled and reel:FindFirstChild("bar")
		local details = bar and bar:FindFirstChild("Details")
		local current = details and details:FindFirstChild("Metronome")
		local tool = current and character and character:FindFirstChildOfClass("Tool")
		if not tool or not tool.Name:lower():find("lullaby", 1, true) or not visible(current)
			or _G.__ArvaneFishingMode == "tools" then
			if meter then reset(nil) end
			display("Waiting for the Lullaby metronome.")
			return
		end
		if current ~= meter or reelTick ~= _G.ReelStartTick then reset(current) end
		local limit = config.LullabyMode == "Legit" and 1
			or (config.LullabyMode == "Custom Hits" and config.LullabyHitCount or 100)
		if attempts >= limit then
			display(string.format("Tap limit reached. Sent %d this reel.", attempts))
			return
		end
		needle = movingArm()
		if not needle then display("Waiting for a moving metronome arm."); return end
		local target = beat(needle.Rotation)
		if target == zone then return end
		zone = target
		if not target then return end
		if skipped < config.LullabySkipCount then
			skipped += 1
			display(string.format("Skipped %d of %d beats.", skipped, config.LullabySkipCount))
			return
		end
		local ok, sent = pcall(tap, bar)
		if not ok then
			stop()
			config.AutoLullaby = false
			renderLullaby()
			saveConfig()
			display("Mouse input unavailable. Auto Lullaby turned off.")
			notifyError("Auto Lullaby", status.Text)
			warn("[Arvane] Auto Lullaby input failed", sent)
		elseif sent then
			attempts += 1
			display(string.format("%d of %d taps sent this reel.", attempts, limit))
		else
			display("Input busy or reel bar covered. Waiting for the next beat.")
		end
	end
	gui.Destroying:Connect(stop)
	local function sync()
		stop()
		if config.AutoLullaby and not disposed then
			display("Waiting for the Lullaby metronome.")
			connection = RunService.RenderStepped:Connect(update)
		else
			display("Auto Lullaby is off. Enable it in Main > Fishing.")
		end
	end
	table.insert(syncRefreshers, sync)
	sync()
	return sync
end

do
	local title = sectionTitle(fishSettings, "Auto Lullaby")
	title.Position = px(3, 408)
	local hint = label(fishSettings, "Match Rod Mode to the pattern on your Lullaby rod. Each reel has its own tap limit.",
		px(4, 441), dim(1, -12, 0, 40), 12, C.muted)
	hint.TextWrapped = true
	local status = label(fishSettings, "", px(4, 0), dim(1, -12, 0, 38), 12, C.muted)
	status.Name, status.TextWrapped = "Lullaby Status", true
	local hits = makeMiniSlider(fishSettings, "Lullaby Hit Count", 0, 1, 100, 1, "",
		function() return config.LullabyHitCount end,
		function(v) config.LullabyHitCount = v end)
	local skip = makeMiniSlider(fishSettings, "Skip First Beats", 0, 0, 10, 1, "",
		function() return config.LullabySkipCount end,
		function(v) config.LullabySkipCount = v end)
	local placeMode, placeRod
	local function layout()
		local y = placeRod(placeMode(488))
		hits.Visible = config.LullabyMode == "Custom Hits"
		hits.Position = px(2, y)
		if hits.Visible then y += 70 end
		skip.Position = px(2, y)
		status.Position = px(4, y + 65)
		cfgRow.Position = px(2, y + 110)
		help.Position = px(4, y + 154)
	end
	placeMode = modePicker(fishSettings, "Lullaby Mode", "Lullaby Choices", LULLABY_MODES,
		function() return config.LullabyMode end, function(mode) config.LullabyMode = mode end, layout)
	placeRod = modePicker(fishSettings, "Rod Mode", "Rod Choices", LULLABY_RODS,
		function() return config.LullabyRodMode end, function(mode) config.LullabyRodMode = mode end, layout)
	layout()
	syncLullaby = setupLullaby(status)
end

-- About
local creditCard = makeBanner(pages.About, "CreditBanner", dim(0, 2, 0.5, 0))
creditCard.AnchorPoint = Vector2.new(0, 0.5)
do
	configure(Instance.new("UIListLayout"), creditCard, {
		FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, 16),
	})
	local portrait = configure(Instance.new("ImageLabel"), creditCard, {
		Name = "CreatorAvatar", LayoutOrder = 1, Size = px(72, 72),
		BackgroundColor3 = C.hover, BorderSizePixel = 0,
		Image = "rbxthumb://type=AvatarHeadShot&id=4136608730&w=150&h=150",
	})
	round(portrait, 36)
	outline(portrait, accent, 0, 2)
	local credit = label(creditCard, "Made by Pithh", px(0, 0), px(0, 32), 22, C.text, bold)
	credit.Name, credit.LayoutOrder = "Credit", 2
	credit.AutomaticSize, credit.TextTruncate = Enum.AutomaticSize.X, Enum.TextTruncate.None
end

-- Restore & Confirm
local restore = button(area, "Restore", dim(0, 35, 0.5, 0), px(48, 48), rgb(8, 26, 56), 14)
restore.AnchorPoint, restore.Visible = center, false
outline(restore, accent, 0, 2)
hover(restore, restore.BackgroundColor3, rgb(16, 43, 80))

local function mountLogos()
	-- ArvaneLogo.png, packed as a 120x120 RGBA texture so the script works without an asset upload.
	local function logoPixels(): buffer
		local encoded = [[
KLUv/WAA4M22ADorsUg+EBhLTwciSdluIkIwEvAtLyFsQ2L9Xgvkg/BbfFi8CgurjOhA4YGPgwGw2SugteLb4595b68xuvG+OkHB03aFBG4EaARWD+xIVFDO
xwLJ+JhUpnyWKpC/WTn5npdWPjTT8kk3MzknJxcPuWhamexCGorKJdTTCxzKGaPsgA62xhLKhrAJZS9AnrK5ahq2Fl7DXrxz2EPUKmwteYEXSPACMp0TgZnU
zqmZJdcHEgStcjXQaZ2B8whOHf38TyxWHhTzyotqufzSTi1/Ctr5qKOgn8qKmhpGPe2sqVy6rVxKX9zQWUELVq8o1BhisC+UNtllrQrYgGgHbLlzDNuqfIDd
YUwFM0F1hYyDUioFGj6nbsyTB+zwQhI+WitSPQqAQTW5aqnon35y/mlo53cZDX1VVdewGMwaJofBpWZWMA+XysYFrzYoeG8ypCP0lhADKhxsBlRH2DVWo+wv
cQlbA+mT/ZNpwmaQGWXjgFbZNKdS9lZSSohzoYbEUaKGFmhONbDhwqajpb+6hfTBXExf3IXLt652CYvfPGb9fzUUuPNy26R0k0VQ5UVCPHDW4rHtpCwd7CXQ
D3YI0ybbJ3KDraCPgx3zVXrZNkaJMuJ5UEZ8XRMTvt0uJJm1y+mzqqL+GKz6ZDH4y62taLL5XD4bm4LWvAKBuqDeapjjNBpwjokjUV3jhoNZrALNKRYQdm3f
4BVgE30/2DODRzb2ZW3brFFKANCZPFH4klKCgh2BlJJyTA6nvmt49cms4Te3iv88biVTKYNTZTK53AWrNqYkmLow2jBm4TNlvuqZgf4aMsJ9JFFyOBHoLvn1
nWdy7pnkk8+lsEu3Mdk4jxkl4PqADQgxAjAZUk/EOKDipOBlS9MFsu9CBDD0JU8VVPQ9TbAVMMW05GXWcD+PWTvalVx+dWradQwBddNyncP69cACOcYQlfkF
T5Nb+zO+m0B9v1HT9yQOb1rHUIsxi5wBVFPQ+Fw61cx0krBftmQpKDL0vRIWsLgkkGysbdtwXT45Ozpddr3vczkF+FMLzHrbRCQeU9qRzu6oeSTa3529maAK
VkEmswoJu45EVCBDD0whgB2glAVbARUqfZLiU9L+N/oMBx71fFlvt1URWrNHoTfbk4mxix0ZWKwI4IwNaDgLokiScAbAArtI00sodk1F7ejO0+evGZyqoJRK
n03mFhKgmizDj6gVz2IWGSD4FSsOU7pSF3C4Tzp20OPVkwxOb+GdJo87R5//TqPDaFfWCVssJxGsq2wzMwygBF6rBzubWEqTolxPt+iWU5UpVUlHfRx4tnYA
fSKEnP6gjDhEIVFBR7CBJSCnm5l/n82vNpdhlGJSrmhdUfOy3s4MkjjKwQUsKhwmM2E21TrJUbJIYvLrkBPzxVLCrrFr27bhNvFsoFty4IAeCCEWeEs/KO6W
hITwmo5mBgffFFVFPe3CpaLY9XrNVGoCBovzrTJyAR6D6nPlMXUKLjuRGvrFJAWUq4Ob5pVSDcsGMMCgpLLg4rsCKUuSCkls8YAJPQSjiG5EEfHAxhMRRDG4
TkQanDQNxcQpKfF0NjYu0HwEROokIfOyte2ezxRGSVuyTCNSv0BIqXo1SY3G6CDi0yppACwqKgQ9Pg3BeJt+vE00CLhVdjJjnesGSOkui1CE3lJg8LrlELOO
U3qJK2QDeyQ3uP7HF4xP43pRpkOrxe+YYXWa+Mf3I7jESI0hlI+eXtOQAHkeeNY2Apk1t0rBax/VT1mQ7WctGObgta8FiFciTGWdLIhKHzJD7nsv6Oe+lHa1
GSv3VxCl+u4FFDlI1E+ZjQCbtZGmBKLbphSAaVqel2bj28Jm/BoNrE/zivFnXVfPg+vqzbZe/FkWxt1ESZER38NAHMQnozc9EEFFfBt8sFXbAnrI2w5GaLUl
DK9sGzy8rglg1cmG7NZsOqQdDybNC19a+5EZzvuGjiS6TWrLGUpZLzvWdfGiHSCqoVyVAzscLVL9hpy9kR013o3s64OIZZ8trOt/hG39jxpbvwa29XBoOdoq
vYc/OPSWgHSOLBHNdGaPgMo4KmAgh0GA4jcgNNDFgMo6WA7e16DR7HYJ0vwx59y7OZsdyM0XbaOC53nv60xORPJhL96XDtL9JqDcX/FT0jEDmbzQlHIHGHhk
7e+EpL3cWtkjScPxcGdjRczEnsgOsX4ETUclpWJhlkKfh6AYTUAA1aDW8PlJ3eLJUO7iSZH26tlxZ3P2+Ayaya4Vc9rTeM78EMP9nx5WOZ8Ebt/R86KLBc2d
pahxcmX3txgu+c5u3Vv+zX1kn9xP2Yv7xbwkc2NLwz8LjntGvAjl3H4wb+77kLh9HhG2v3tb8/F2Qnw8Eze1XgcETQw5CCiB0U+PgC7TzwYnSz62XaoVClq9
asDkupWThc6yoeNZMpl8BoLxfRZz392pm4euobkWLVSuZIBE9YwEMLp2J4P6TAJQWQiIn/KSrSpize9T/tX9Y9/ce/nkXnFP7hH15v5wj+4Tm9j9opO776V3
UIa73VYoXEKE7BilySNy835Qr+67d3J2SR5wCRLuGPjHgBbJxqPCJiGfRKeerW33fLKouUDWqrlCa9Hw3TFgSPkWVs3nHvS+efbdldv594rc124EO1fMVve6
SVKPBfmQb1ywSd0iUVitojj+pHT8RD66R+Sr+0O+JY/Yd/eKfnmOUv7eitdwrRKx+/ZGeUWR8L/ew4c0DITyjIF+fu+N4uQXAfv6o+DfXCiWL3YIc0WQ0MvW
JrPKPkqFMUNlzpJx4zIQaHKvmDR3ItV5aRvvn2bpHiUplZshYOxdMWefXSCVBvOJgA4bugFnj2LWVahZvv0K4+EvPtl7L5Qmz9go5clDFnZfMnHw5qyMNMEI
pUmQx66T72eZfPxLy0evlSmJ/2VEPMxiuolZY3l3l7RFARzsmoXtANzC5jC2snOkHXih5DwQmO8oRP1+XNG53gCsnAfMZs++/PWtGK+7a4EItFcDCumvoB1X
sAkzr9mjNZLTTcz/LhZ+5KHgTyYSPqUX8SsbFR+LltPQy6/Qn5K3EYF1R+7Rz8tKT8vvd1pSmrmAdnYQnWQcEVZBg10roEJlA42msKFaqew3tQybsxOxxzyJ
3dp9IOh3FpajH7Az0y5euG4tBSXSXQuSytmdIvSXD1EC0XxHhHTBycTBF5GFXXvDvQWzvbVeKDsQbLr32a6cyctjz6FA7bU9LdRbDGnhNgUqXQmH3GksUtzO
mpEKXtuofMp+UUeacB+GJicRB1/IDRpvhMfYz7Gd/R5cmxwXM3LKe1pSkk09NwUwzFuyXuMcobUzVWosBHycDHv6cLa672E9e4+XIXyLZipNVjS1ut2QBLxH
ZjpWpPsyJeCPv4WQZtEsM69v2QMcSQz1JU8TagwhoAe7tou8S5Ck2gnp0b1T8pKYko6lnFpKoVhZNAS0Uuk1jHIJ6RXMMukoRVOykVCziuPhZpXHxM4vFUXQ
SiqMoF/Hxk5IQyqgVAzNHoSiGWBUIX2jwRMPmzF7LmyVXgRrfidY164Em9hzwIClsXSaxDcuxABVoxJM9fORDh/Kfaq3yW9J5PvSRSfhVcxJoy6Ofl3CExM+
lYAgwolT0rFRXEks5JCEenSTioV/Gdmoajr64xtt7mr1/Y8uk/82u77aVYyaRgX9gQb9bhg7IauQJtKUAD8zYlu80WDE/Q/L+yR29ele7u6wmRRmLVBTpw0N
QEjltKSme2df2j3ynH9wn+mH5K1wkTzl31zndCRcscXysYDEKCE0X5QEBOo89GB7fFJCGr4VxsMtnpqj37qaar7Vz/vZdfFOHW2h1uJYtOb7guJyKXxwHhQc
1WU4Y+73gXfPAm5+udPZ4WLc+IwEJAxL6cDuUD20x8xje0k6tWdU4uMT49TeMI7tCZUE+UW8I3Oml1UaB01QmKtb+plyquXyOysnPzTzyp9+bqrT37/3/p2r
VftYNcinhmZQVwYSrblYUK9FnIj82VGoGskFdbdk4901MH1HSmnpbEVJ1Fw0JcpiP0WsWwpAlDhAfD/lxB6yCNkbuo19FCBjz/0x9ntrZI/ng+zv1nA8nxsa
Fs1JRxuvke3XYYkiSjwDiBgIYflT0iU82vmooZ0PPi39MTj1z2PWV6Of3/efHTnY1EodSpmzhrLtef1j8eEWoiTkt0SiHC/p7qRinYfx+J3IYpWj5cDxbM0I
tJiQUetWwk1ntoAelEC4XtHNxvOZdX2djq5HQsb1RMa2up4ImdcXwfGFRuTiFXAlMTAJUcSDUL0QQjdRrVem3OXxapc3j8XP0+m7d85RO1ncZkE96WTBK6CN
CK92KBh4RUNqwnss6MK7Ce5eCkHdvQ/AnAhRYg9L4IN76aBI23hAYawjgBzWbYYPhmVWailr2o8by/oh2hjP9nX1atmr95GF8T7WtFn9C9Mx8UewiWcSr8mB
BiYE3KzLzp+Xjya39ttM7l2NVvd0+fDFWxjon5I4a8S1nbUeA0mvbx12dG2PIyciQ37BxRfSh0Mwxe29aGCoxXw2mMskPDijJeGI15RkMrdINtytqk3EtrAv
Eibj2byuHm3L6s3MZrTgseVihpSv13B7M1gAg8A7EA46zHnQ2W699+nn6ZPBQThqJ4XXRzyadXcL9IqXQur1zEIdT8sxfSYw/BFfyvwIdkoXC0s4BFRK/VSF
PoCURcVS2oLBmNrAN5reWndEuYnPSvQIn0mBhXlIUZnSaJKQJQEHti2zRbKHpmiwc5ZkeJAHJMcPW9gWAi6Xa+Nt4oEqjALK0TgFgUkVFEdOLldU2PO0yvDG
hcvDWTjrQctKg0OWPGaAlrwDCs1sdgIvvTYlmWZDcU4Tibvi6SEPgIpzkPihqsMEUWaVEQd7ghYR9gpSEXaJTSZ7x7uB05LyXB63lsNdTkO7lIo6mn524pFy
aknb/FaRccVbCBVFbkiEJGFZBW1t2g9+IYDKAkUE/Th8CipTHCE09XhiqChyhE8NKgufEeWvDnnoG07lMo4RPFXrdB71CtH2qdUBiOYrZedcQcB2wHnCDiE6
ws4hXvGy1orCVoFqImwLZ5bz+ZS0j2ZeQWNpPBTNa3ySFxMXh2UzNemwA+bH1CMWGMIHSooT0AJADw0mpLkwQEmVkdQ1XWToWB4IAJLzBQA4QmAHFAQQbsAe
0arCznG2srvoL5uLxrKrVKmctoDgNLn1x2BT0efyqfmimFZ+8/KrOPiRhIAvOfhEh5drJwDXAw+LvqWeq74PPkh9Sz/YNYYgM9cQXStWhD7aQFAXVYFz6cpi
pu62wkZyNHsL52H7qWvYJcIobJ/LA2wdR0E9TzGXLY8KuvmjmZWvWeXxLRsTX/Kwy33EPiY/2KWDQ0/502vqxr3tdJuARgSC4EngyQceI7+lHpv1FkkoALVW
iATX8oDdXAvwWtVZCJ6b2XR+d0PucS98d9aeGi9gF4muSOqsAknmEmkY5RkBmwDSwX3fkbbXe+vxdkHQRhOb1DGQ22oBEGT6AQGFCSjD3wce7BpnPWa0dHvx
dHWvnLvnkrnsXmo26jRgCq6GpLo7kwodnQXTurqADAdRFTA5ogjM+LR0VPzCvTo9Ij/OPq5HDiNwdWw8/BT77BIssXowVBgVASnRiYimKwXU4InTYBDWuWgW
uxYMuHNDp+9cinTuycN8G6nAqMaSqTtfKeibVDkccornxBQRO3adVqo8lLkiT/fD7I8MwaF9IG5FdhgJ8pXIV5cl8VrDx4FZy4DDnWXgdW/VEN5ZMWC+teG8
UUbvrE961xxz5XI9j50LwTaNZcNhrNVTJGqFwxqZgogDlnjQ9eQJwg3e21bT0nHxjZSFPZuPNC+s96HVerUwrg8y9vVvOsI+SRqO8uLfnpKgnZwP2atmgDIX
zZU6S/PXs2BQbzcM9z1po9+aaWn+1yTmWxjLvgWjxmfU7Bh1mdFjA7l4wJHYXQikxj48sWEPLxlvxkVDq6vZyGrfyBlZp+tLMiQ0Z4nbVmZdZTNo1d5YcKHe
iun2LhpVnpfE+RUFbl4YIszTeC551kzcd91o3TR6PpxpEEVAZ4cYlMIQMiQ0IeGmMyBCCyUfilZYLhb2OiFq2Ri9RxAyGn2ODa3vGWnrgkziHpIQMM/S0fuq
tXsyqLtitm4ZL4V/9hJ+QEadLfxIDmSncdPHwX7uzDcuKIrpvp7IbCeEzGIBWAEsIUEtZ8DRBSAYdOwhV7yGX4QH2fegofVAxLzkAoHHqFGhUcgYGREZERlJ
mrQBkRhGCCHEMqjyBkLilEIIIQIjIIQICCFCYgREYAREgASECAkhIkSCJ40BzhNaQnKSaw+LH/QeTtq9XxDNxgdRDTtOsTyLmgX0Lf+nhPs1gqpvoGzlhPrd
Tp7PNXzOGU22burcUNBSeiNis70CphvXmQNlYIBoE4pGx8MXLTAYJk13e+cVlYyx99zQ1u12G4Z/KpMd3vMM4b0FidNKEUltVS+ZHmwc780gv/O8vo/1gF/L
7k9s2P672ZuMXBD0r6H318H2a3Qcb/LBRwPNpjSuwwKegqS6hPHth4t1+0v5WejzR/Kb1HCpBWK8g29H8kRoD+puZZ+xRnJqzd7Wpl2iuzUnh63Elk3OZYDf
H/UCd22/HuSZPHaOBOD21xb9e3eKQtxDXo8VDPOpyfst6E22Oc71t4SGs/QywrS37yey1x0Oq7Ssnfh8Wp/HSyMBLpbSSUOftAnf0N71Zqrc46fd+XtwAG7U
Ll4W/F3sdKBzgCohz3AfeUNZbBNL3Jz8NIympmLgOtD34/I90HOhw69expkvfl7nQ+Bd4q1tap3Oku/tnu8bwBLrutmqcfPgwV22pq/41W1zLng7Kczasm7z
IrjFrdLvfm/3ZCY/+cpjvXd9ve2bRUO9IYutR8sV/+CgIHjGRd+PWvFbl6Ez/13DF7qw7WIQ1KrNpkGAtNctUM7NhjPv/szfdOgkpcb7O4xQr0Z84LMyVQMg
iHf28tcWcRfdf6BY/g1nwWFrrm1txsSeom+sjBPxeNyKN1tc67bShpNS73Q8CRScERP03d51e2q9OviZzdAOuErZkXpk921Im+Af4FPeCL4ezypNe/M+j+F2
ZXqWy0MhkN3r5+DcuuQ1aUiPg9eiXkbuVN9JIEnFLt7Gp35V4SZKiYEKZLnpBnxdOFwYkJ8Mg+Uf8dpL8F0z+sYUKVTrG1amE+s4fq1rocd/kwoX5VL2jfGv
5KmNue19R9lmNm+8qYUMnKQgrfwWLfn90nFMUA+PZTVdQA5GOufS3Czcnov1bGlXMC195UtHuoh58W5hAKzUyw3/Bwzb9+k6jGd19Z6F2yl9Dnx3CBgfbCPW
H0GuaKMMjjWfh+M9zn0cl70Y/op6luKj/swmHLCHKFuR46r12c9LD8YPEt7XCNfjftrz0Oe4wwpwTIYowJ3uEzxWXY+33YDKw2ke0kPK66CW6V99dLxd3K6v
tW0RFuXHQbiYc0ptlEDuujz74/xli20KNFzv8jiObabGK/YU0Nk0CR2nzOUi2aPD1vmbfrYxnUznyfJ8b9aikul36rqCnjFeBSKy2ctuWzC0XfVc4w1jdcAD
7dM+Fn+wbtZ2s2Tor+zL1qvgBREuPjZ8u3m4gJe5+rab08bNWDlwd7cZ+LozL3pJlHy0gSwfDAEWfXu4uTgGqJpLKCIqyPsbeCvF5bpOabGUd+j/n4aJTsyv
Rtm38LANjU1Z9B4FfiFDHTlei2zn4vgw/I5LCcJts4AEdBHSOG5/hv0z2L6KoRg+sGig9X5mTEoZJ0hmLD/mi+LDgvVY5QZNFiakY1AYBAW1oulFCV+DStLQ
	zXb0CavQt1Yu
	]]
		local encoding = game:GetService("EncodingService")
		local packed = encoding:Base64Decode(buffer.fromstring((encoded:gsub("%s", ""))))
		return encoding:DecompressBuffer(packed, Enum.CompressionAlgorithm.Zstd)
	end

	-- Render the same transparent logo with static UI gradients when EditableImage is unavailable.
	local function drawLogoStrips(parent, pixels: buffer, size)
		local resolution = if size > 40 then 48 else 32
		local step = 96 / resolution
		local function sample(x, y)
			local r, g, b, alpha = 0, 0, 0, 0
			for dy = 0, step - 1 do
				local index = ((9 + y * step + dy) * 120 + 12 + x * step) * 4
				for _ = 1, step do
					local a = buffer.readu8(pixels, index + 3)
					r += buffer.readu8(pixels, index) * a
					g += buffer.readu8(pixels, index + 1) * a
					b += buffer.readu8(pixels, index + 2) * a
					alpha += a
					index += 4
				end
			end
			-- Weight edge colors by coverage so the transparent margin never adds a black fringe.
			local divisor = math.max(1, alpha) * 255
			return Color3.new(r / divisor, g / divisor, b / divisor), 1 - alpha / (step * step * 255)
		end
		for y = 0, resolution - 1 do
			for x = 0, resolution - 1, 16 do
				local colors, transparency, visible = {}, {}, false
				for i = 0, 15 do
					local color, fade = sample(x + i, y)
					if fade < 1 then visible = true end
					colors[i + 1] = ColorSequenceKeypoint.new(i / 15, color)
					transparency[i + 1] = NumberSequenceKeypoint.new(i / 15, fade)
				end
				if visible then
					local strip = rect(parent, "Pixels", UDim2.fromScale(x / resolution, y / resolution),
						UDim2.fromScale(16 / resolution, 1 / resolution), Color3.new(1, 1, 1))
					configure(Instance.new("UIGradient"), strip, {
						Color = ColorSequence.new(colors), Transparency = NumberSequence.new(transparency),
					})
				end
			end
		end
	end

	local decoded, pixels = pcall(logoPixels)
	local ready, content = pcall(function()
		if not decoded then return nil end
		local size = Vector2.new(120, 120)
		local image = game:GetService("AssetService"):CreateEditableImage({Size = size})
		if not image then return nil end
		gui.Destroying:Connect(function() image:Destroy() end)
		image:WritePixelsBuffer(Vector2.zero, size, pixels)
		return Content.fromObject(image)
	end)
	local function place(parent, pos, size)
		if not decoded then
			icon(parent, "Arvane", pos)
		elseif ready and content then
			configure(Instance.new("ImageLabel"), parent, {
				Name = "ArvaneLogo", AnchorPoint = center, Position = pos, Size = px(size, size),
				BackgroundTransparency = 1, ImageContent = content, Active = false,
				ImageRectOffset = Vector2.new(12, 9), ImageRectSize = Vector2.new(96, 96),
			})
		else
			local tile = rect(parent, "ArvaneLogo", pos, px(size, size))
			tile.AnchorPoint = center
			drawLogoStrips(tile, pixels, size)
		end
	end
	place(handle, px(23, 24), 40)
	place(restore, px(24, 24), 44)
end
mountLogos()

local function setMinimized(value)
	if disposed or confirming or minimized == value then return end
	minimized, sliderInput, drag = value, nil, nil
	syncOrbit()
	restore.Visible, window.Visible = value, not value
	if value then
		if GuiService.SelectedObject and GuiService.SelectedObject:IsDescendantOf(window) then GuiService.SelectedObject = restore end
	else
		zoom.Scale = 0.95; animate(zoom, {Scale = 1}, 0.19)
		if GuiService.SelectedObject == restore then GuiService.SelectedObject = hideBtn end
	end
end
hideBtn.Activated:Connect(function() setMinimized(true) end)

local modal = button(window, "Confirm", px(0, 0), full, rgb(3, 5, 10), 16)
modal.Visible, modal.ZIndex, modal.BackgroundTransparency, modal.Selectable = false, 10, 0.22, false
local dialog = rect(modal, "Dialog", UDim2.fromScale(0.5, 0.5), px(286, 163), C.card, 14)
dialog.AnchorPoint, dialog.Active = center, true; outline(dialog, C.line)
local dialogScale = configure(Instance.new("UIScale"), dialog, {Scale = 1})
label(dialog, "Close Arvane?", px(18, 15), px(250, 27), 18, C.text, bold)
local hint = label(dialog, "Rejoin the game to reopen the panel after closing it.", px(18, 45), px(250, 45), 13, C.muted, regular)
hint.TextWrapped = true
local function dialogButton(text, x, bg, fg, over)
	local b = button(dialog, text, px(x, 105), px(120, 42), bg, 9)
	label(b, text, px(0, 0), full, 14, fg, bold).TextXAlignment = Enum.TextXAlignment.Center
	hover(b, bg, over); return b
end
local cancel = dialogButton("Cancel", 18, C.hover, C.text, C.line)
local confirm = dialogButton("Close", 148, C.red, C.dark, rgb(255, 157, 166))
local function setConfirm(open)
	if disposed or minimized or confirming == open then return end
	confirming, modal.Visible, sliderInput, drag = open, open, nil, nil
	syncOrbit(); panel.Interactable = not open
	if GuiService.SelectedObject then GuiService.SelectedObject = open and cancel or closeBtn end
	if open then dialogScale.Scale = 0.94; animate(dialogScale, {Scale = 1}, 0.16) end
end
closeBtn.Activated:Connect(function() setConfirm(true) end)
cancel.Activated:Connect(function() setConfirm(false) end)
confirm.Activated:Connect(function() if confirming then gui:Destroy() end end)

-- Drag & Reflow
local manualSize
local function bounded(target, point)
	local size = area.AbsoluteSize
	local halfX = target == anchor and anchor.Size.X.Offset * fit.Scale / 2 or 24
	local halfY = target == anchor and anchor.Size.Y.Offset * fit.Scale / 2 or 24
	local marginX = math.min(halfX + 8, size.X / 2)
	local marginY = math.min(halfY + 8, size.Y / 2)
	target.Position = px(math.clamp(point.X, marginX, size.X - marginX), math.clamp(point.Y, marginY, size.Y - marginY))
end

local compact = false
local function sidebarWidth(w) return w < 630 and 152 or 163 end

layoutNavigation = function()
	local w, h = anchor.Size.X.Offset, anchor.Size.Y.Offset
	local menu = submenus[currentPage]
	local parentIndex = menu and table.find(names, currentPage)
	local tabCount, subCount = #names, menu and #menu.names or 0
	subnav.Visible = menu ~= nil
	for name, group in pairs(submenus) do
		group.arrow.Visible = not compact
		group.arrow.Rotation = name == currentPage and 90 or 0
	end
	local topGap = 12
	local step = math.min(48, math.floor((h - 48 - 2 * topGap) / tabCount))
	local subStep = 0
	if compact then
		local extra = menu and 41 or 0
		nav.Position, nav.Size = dim(0, 8, 1, -65 - extra), dim(1, -16, 0, 61 + extra)
		rule.Position, rule.Size = px(0, 0), dim(1, 0, 0, 1)
		content.Position, content.Size = px(10, 59), dim(1, -20, 1, -132 - extra)
		subnav.Position, subnav.Size = px(0, 61), dim(1, 0, 0, 38)
	else
		local side = sidebarWidth(w)
		nav.Position, nav.Size = px(0, 48), dim(0, side, 1, -48)
		rule.Position, rule.Size = dim(1, -1, 0, 10), dim(0, 1, 1, -20)
		content.Position, content.Size = px(side + 12, 60), dim(1, -side - 24, 1, -72)
		if menu then
			step = math.min(46, math.floor((h - 48 - 2 * topGap) / (tabCount + 0.8 * subCount)))
			subStep = math.floor(step * 0.8)
			topGap = math.min(24, math.floor((h - 48 - tabCount * step - subCount * subStep) / 2))
			subnav.Position = px(19, topGap + parentIndex * step)
			subnav.Size = dim(1, -27, 0, subCount * subStep)
		end
	end
	for i, name in ipairs(names) do
		local item = tabs[name]; local b, title = item.button, item.title
		if compact then
			b.Position, b.Size = dim((i - 1) / tabCount, 1, 0, 6), dim(1 / tabCount, -2, 0, 51)
			item.icon.Position = dim(0.5, 0, 0, 16)
			item.marker.Position, item.marker.Size = dim(0.5, -9, 0, 0), px(18, 3)
			title.Position, title.Size, title.TextSize = px(0, 29), dim(1, 0, 0, 18), 11
			title.TextXAlignment = Enum.TextXAlignment.Center
			title.Text = name
		else
			local offset = menu and i > parentIndex and subCount * subStep or 0
			b.Position, b.Size = px(9, topGap + (i - 1) * step + offset), dim(1, -18, 0, step - 3)
			item.icon.Position = dim(0, 21, 0.5, 0)
			item.marker.Position, item.marker.Size = dim(0, 0, 0.5, -9), px(3, 18)
			title.Position, title.Size, title.TextSize = px(40, 0), dim(1, -43, 1, 0), 13
			title.TextXAlignment, title.Text = Enum.TextXAlignment.Left, name
		end
	end
	if not menu then return end
	for i, name in ipairs(menu.names) do
		local item = menu.tabs[name]
		local b, title = item.button, item.title
		item.dot.Visible = not compact
		if compact then
			b.Position, b.Size = dim((i - 1) / subCount, 1, 0, 0), dim(1 / subCount, -2, 1, 0)
			title.Position, title.Size = px(0, 0), full
			title.TextSize, title.TextXAlignment = 11, Enum.TextXAlignment.Center
		else
			b.Position, b.Size = px(0, (i - 1) * subStep), dim(1, 0, 0, subStep - 2)
			title.Position, title.Size = px(17, 0), dim(1, -18, 1, 0)
			title.TextSize, title.TextXAlignment = 12, Enum.TextXAlignment.Left
		end
	end
end

local function layoutPanel(w, h, scale)
	compact = w < 560
	fit.Scale = scale
	anchor.Size = px(w, h)
	identity.Visible = not compact
	local titleEnd = pageTitle.Position.X.Offset + pageTitle.Size.X.Offset
	local handleWidth = w + handle.Size.X.Offset
	pageTitle.Visible = handleWidth >= titleEnd + 8
	titleDivider.Visible = pageTitle.Visible
	if identity.Visible then
		local nameRight = handleWidth + identity.Position.X.Offset + userName.Position.X.Offset
		userName.Size = px(math.min(131, nameRight - titleEnd - 8), 48)
	end
	local side = sidebarWidth(w)
	layoutNavigation()
	-- Home can scroll when a very short panel uses bottom navigation.
	local bodyHeight = math.max(238, h - (compact and 132 or 72))
	local bodyWidth = w - (compact and 20 or side + 24)
	local heroH = math.floor(bodyHeight * 0.53)
	banner.Size = dim(1, -5, 0, heroH)
	creditCard.Size = banner.Size
	artScale.Scale = math.min(1.6, heroH / 165, bodyWidth / 455)
	system.Position = dim(1, -111 * artScale.Scale, 0.5, 0)
	local textWidth = bodyWidth - 5 - 215 * artScale.Scale
	greeting.Size = px(textWidth - 17, 38)
	population.Size = px(textWidth - 33, 22)
	greeting.TextSize = math.clamp(math.floor(bodyWidth / 17), 19, 27)
	quickTitle.Position = px(3, heroH + 13)
	local shortcutH = bodyHeight - heroH - 46
	for kind, b in pairs(shortcuts) do
		b.Position = dim(b.Position.X.Scale, b.Position.X.Offset, 0, heroH + 42)
		b.Size = dim(0.5, -8, 0, shortcutH)
		local tile = shortcutIcons[kind]; local small = shortcutH < 87
		tile.Position = small and px(9, 9) or px(12, 12); tile.Size = small and px(27, 27) or px(38, 38)
		tile.BackgroundTransparency = small and 1 or 0.87
	end
end

-- Input deltas are in screen pixels. Scale down only below the usable layout size.
local function applyManualSize(width, height)
	local scale = math.min(1, width / 320, height / 315)
	layoutPanel(math.round(width / scale), math.round(height / scale), scale)
end

local function reflow()
	local size = area.AbsoluteSize
	if size.X < 1 or size.Y < 1 then return end
	drag, sliderInput = nil, nil
	local availableW, availableH = math.max(1, size.X - 16), math.max(1, size.Y - 16)
	if manualSize then
		applyManualSize(math.min(manualSize.X, availableW), math.min(manualSize.Y, availableH))
		bounded(anchor, Vector2.new(anchor.Position.X.Offset, anchor.Position.Y.Offset))
	else
		local w, h
		if availableW < 550 and availableH > availableW * 0.82 then
			w = math.clamp(availableW, 320, 470)
			h = math.clamp(availableH, 370, 518)
		else
			w = math.clamp(math.floor(math.min(availableW * 0.86, availableH * 1.5)), 560, 720)
			h = math.floor(w * 9 / 16 + 0.5)
		end
		layoutPanel(w, h, math.min(1, availableW / w, availableH / h))
		bounded(anchor, size / 2)
	end
	bounded(restore, Vector2.new(35, size.Y / 2))
end
area:GetPropertyChangedSignal("AbsoluteSize"):Connect(reflow)

local function beginDrag(surface, target, xDir, yDir)
	surface.InputBegan:Connect(function(input)
		local touch = input.UserInputType == Enum.UserInputType.Touch
		if disposed or drag or sliderInput or confirming or minimized ~= (target == restore) then return end
		if not touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
		local pos = target.Position
		drag = {
			input = input, touch = touch, start = input.Position, target = target, moved = false,
			origin = Vector2.new(pos.X.Offset, pos.Y.Offset), xDir = xDir, yDir = yDir,
			width = anchor.Size.X.Offset * fit.Scale, height = anchor.Size.Y.Offset * fit.Scale,
		}
	end)
end

-- The title drag area starts inside the grips, away from the window controls.
do
	local moveHandle = button(handle, "MoveWindow", px(15, 7), dim(1, -15, 1, -7))
	moveHandle.Selectable = false
	beginDrag(moveHandle, anchor)
	beginDrag(restore, restore)

	local function grip(name, xDir, yDir)
		local corner = xDir ~= 0 and yDir ~= 0
		local size = if corner then px(28, 28) elseif xDir == 0 then dim(1, -28, 0, 14) else dim(0, 14, 1, -28)
		local pos = UDim2.fromScale((xDir + 1) / 2, (yDir + 1) / 2)
		local hit = button(window, "Resize" .. name, pos, size)
		hit.AnchorPoint, hit.ZIndex, hit.Selectable = center, 6, false
		local markSize = if corner then px(11, 2) elseif xDir == 0 then px(30, 2) else px(2, 30)
		local inset = corner and 8 or 1
		local mark = rect(hit, "Grip", dim(0.5, -inset * xDir, 0.5, -inset * yDir), markSize, accent, 2)
		mark.AnchorPoint, mark.Rotation = center, -45 * xDir * yDir
		local idle = name == "BottomRight" and 0.35 or 1
		mark.BackgroundTransparency = idle
		hit.MouseEnter:Connect(function() mark.BackgroundTransparency = 0 end)
		hit.MouseLeave:Connect(function() mark.BackgroundTransparency = idle end)
		beginDrag(hit, anchor, xDir, yDir)
	end
	grip("Left", -1, 0)
	grip("Right", 1, 0)
	grip("Top", 0, -1)
	grip("Bottom", 0, 1)
	grip("TopLeft", -1, -1)
	grip("TopRight", 1, -1)
	grip("BottomLeft", -1, 1)
	grip("BottomRight", 1, 1)
end

-- Measure from the original opposite edge so hitting a limit never shifts it.
local function resizeAxis(origin: number, length: number, delta: number, direction: number, limit: number, minimum: number)
	if direction == 0 then return origin, length end
	local fixed = origin - direction * length / 2
	local maximum = math.max(1, if direction > 0 then limit - 8 - fixed else fixed - 8)
	local nextLength = math.clamp(length + direction * delta, math.min(length, minimum, maximum), maximum)
	return fixed + direction * nextLength / 2, nextLength
end

listen(Input.InputChanged, function(input)
	if not drag or confirming then return end
	if drag.touch then if input ~= drag.input then return end elseif input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
	local delta = input.Position - drag.start
	if drag.xDir ~= nil then
		local viewport = area.AbsoluteSize
		local x, width = resizeAxis(drag.origin.X, drag.width, delta.X, drag.xDir, viewport.X, 256)
		local y, height = resizeAxis(drag.origin.Y, drag.height, delta.Y, drag.yDir, viewport.Y, 240)
		if not drag.moved and width == drag.width and height == drag.height then return end
		if drag.moved and manualSize.X == width and manualSize.Y == height then return end
		drag.moved = true
		manualSize = Vector2.new(width, height)
		applyManualSize(width, height)
		bounded(anchor, Vector2.new(x, y))
	else
		if not drag.moved and delta.Magnitude < 6 then return end
		drag.moved = true
		bounded(drag.target, drag.origin + Vector2.new(delta.X, delta.Y))
	end
end)
listen(Input.InputEnded, function(input)
	if not drag then return end
	if drag.touch and input ~= drag.input then return end
	if not drag.touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
	local tap = drag.target == restore and not drag.moved; drag = nil
	if tap and input.UserInputState ~= Enum.UserInputState.Cancel then setMinimized(false) end
end)
listen(Input.WindowFocusReleased, function() drag, sliderInput = nil, nil end)
restore.Activated:Connect(function(input) if input and input.KeyCode == Enum.KeyCode.ButtonA then setMinimized(false) end end)

reflow()
showPage("Home")

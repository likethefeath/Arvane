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
local DEFAULTS = {
	isEquipRpd = false,
	AutoCast = false,
	AutoReel = false,
	InstantReel = false,
	AutoShake = false,
	AutoPerfectCatch = false,
	InstantCast = false,
	AutoMinigame = false,
	AutoSell = false,
	AutoSellInterval = 15,
	AutoBuyRod = false,
	Automation = {},
	perfectCastEnabled = 0,
	PerfectCatchChance = 100,
	barSize = 1,
	BreakStreakEnabled = false,
	BreakStreakCount = 10,
	ReelMode = "Instant",
}

if not _G.Config then _G.Config = {} end
for k, v in pairs(DEFAULTS) do
	if _G.Config[k] == nil then _G.Config[k] = type(v) == "table" and table.clone(v) or v end
end
if not _G.__var then
	_G.__var = { AutoSnapEnabled = false, barSize = _G.Config.barSize or 1 }
end

local function sellInterval()
	local seconds = tonumber(_G.Config.AutoSellInterval)
	if not seconds or seconds ~= seconds then return DEFAULTS.AutoSellInterval end
	return math.clamp(math.round(seconds), 1, 120)
end

local function saveConfig()
	pcall(function()
		if writefile then
			writefile(CONFIG_FILE, HttpService:JSONEncode(_G.Config))
		end
	end)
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
	_G.Config.AutoSellInterval = sellInterval()
	_G.__var.barSize = tonumber(_G.Config.barSize) or 1
	return ok
end

local function resetConfig()
	for k, v in pairs(DEFAULTS) do _G.Config[k] = type(v) == "table" and table.clone(v) or v end
	_G.__var.barSize = 1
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
end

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
			if not hrp then hrp = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart") end
			if not hrp then return nil end
			local hrpPos = hrp.Position
			local carrotSecretFolder = workspace:FindFirstChild("world")
				and workspace.world:FindFirstChild("map")
				and workspace.world.map:FindFirstChild("Carrot Secret")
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
			local humanoidRootPart = hrp or (LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart"))
			local finalCF = targetCF or GetTargetPosition(humanoidRootPart)
			if not finalCF then return targetCF end
			pcall(function() bobber:PivotTo(finalCF) end)
			return finalCF
		end
		_G.InstantTeleportBobber = InstantTeleportBobber
		_G.GetTargetPosition = GetTargetPosition

		local function getCastRemote()
			if castRemote and castRemote.Parent then return castRemote end
			pcall(function()
				local pkg = ReplicatedStorage:FindFirstChild("packages")
				local net = pkg and pkg:FindFirstChild("Net")
				if net then castRemote = net:FindFirstChild("RF/FishingRod/Cast") end
				if not castRemote then
					castRemote = ReplicatedStorage:WaitForChild("packages", 5)
						:WaitForChild("Net", 5)
						:WaitForChild("RF/FishingRod/Cast", 5)
				end
			end)
			return castRemote
		end

		local function getRod(char)
			if not char then return nil end
			local rodName = selectedRodName()
			if rodName then
				local rod = char:FindFirstChild(rodName)
				if rod then return rod end
			end
			if _G.Config.isEquipRpd then return nil end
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
				if not (_G.Config and _G.Config.AutoCast) or _G.IsReeling then continue end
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
			if not (_G.Config and _G.Config.AutoCast) then return end
			local char = LocalPlayer.Character
			if not char or _G.IsReeling then return end
			if char:GetAttribute("Reeling") then
				local pg = LocalPlayer:FindFirstChild("PlayerGui")
				local reelGui = pg and pg:FindFirstChild("reel")
				local shakeui = pg and pg:FindFirstChild("shakeui")
				if (reelGui and reelGui.Enabled) or (shakeui and shakeui.Enabled) then return end
				pcall(function() char:SetAttribute("Reeling", nil) end)
			end
			local hrp = char:FindFirstChild("HumanoidRootPart")
			if not hrp then return end
			local rod = getRod(char)
			if not rod then resetState(); return end

			if state == S_CAST then
				doCast()
			elseif state == S_WAIT then
				local b = rod:FindFirstChild("bobber") or rod:FindFirstChild("Bobber")
				if b and b.Parent then
					if _G.Config.InstantCast then lockedCF = InstantTeleportBobber(b, nil, hrp) end
					bobberRef = b
					state = S_LOCK
					lockStartTick = tick()
				elseif now - lastCastTick > 0.85 then
					state = S_CAST
				end
			elseif state == S_LOCK then
				if _G.Config.InstantCast and lockedCF and bobberRef and bobberRef.Parent then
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
			local ok, controller = pcall(require, ReplicatedStorage.client.legacyControllers.ReelController)
			if not ok or not controller then return end
			local origStart = controller.StartReel
			hooked = true

			if controller.Update then
				local oldUpdate = controller.Update
				controller.Update = function(self, dt)
					local barMult = (_G.__var and _G.__var.barSize) or (_G.Config and _G.Config.barSize) or 1
					if barMult > 1 and self.barScale then self.barScale = math.clamp(self.barScale * barMult, 0.05, 1) end
					oldUpdate(self, dt)
					if _G.Config and _G.Config.AutoReel and _G.Config.ReelMode == "Legit" then
						self.fishPosition = self.barPosition
					end
				end
			end

			controller.StartReel = function(data)
				if not data or not _G.Config then return origStart(data) end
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

				local okInst, inst = pcall(origStart, data)
				if not okInst or not inst then
					if _G.ReelStartTick == myTick then _G.IsReeling = false end
					return inst
				end

				local barMult = (_G.__var and _G.__var.barSize) or (_G.Config and _G.Config.barSize) or 1
				if barMult > 1 then
					pcall(function()
						if inst.barScale then inst.barScale = math.clamp(inst.barScale * barMult, 0.05, 1) end
					end)
				end
				_G.LastCatchTick = tick()

				if _G.Config.InstantReel or _G.Config.AutoPerfectCatch then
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
						if _G.Config.InstantReel then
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

	-- AutoShake
	do
		task.spawn(function()
			while task.wait(0.01) do
				if _G.Config and _G.Config.AutoShake then
					local pg = player:FindFirstChild("PlayerGui")
					local shakeui = pg and pg:FindFirstChild("shakeui")
					local safezone = shakeui and shakeui:FindFirstChild("safezone")
					if safezone then
						for _, btn in ipairs(safezone:GetChildren()) do
							if (btn:IsA("ImageButton") or btn:IsA("TextButton")) and btn.Visible then
								pcall(function()
									if getconnections then
										for _, conn in ipairs(getconnections(btn.MouseButton1Click)) do conn:Fire() end
										for _, conn in ipairs(getconnections(btn.Activated)) do conn:Fire() end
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
					for _, c in pairs(getconnections(btn.Activated)) do pcall(function() c:Fire(mockInput) end) end
					for _, c in pairs(getconnections(btn.MouseButton1Click)) do pcall(function() c:Fire() end) end
				end
			end)
		end
		task.spawn(function()
			while true do
				task.wait(1)
				if AutoNukeEnabled and getgc and debug and debug.info and debug.setupvalue then
					pcall(function()
						for _, v in pairs(getgc(true)) do
							if type(v) == "function" and debug.info(v, "n") == "LoopMinigame" then
								while AutoNukeEnabled do
									if not pcall(function() debug.setupvalue(v, 13, workspace:GetServerTimeNow() - 10) end) then break end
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
						local hrp = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
						if hrp then
							for _, p in ipairs(workspace:GetDescendants()) do
								if p:IsA("ProximityPrompt") and (p.ActionText:lower():find("rod") or p.ActionText:lower():find("buy")) then
									local part = p.Parent:IsA("BasePart") and p.Parent or p.Parent:FindFirstChildWhichIsA("BasePart")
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
	text = rgb(241, 245, 255), dark = rgb(9, 15, 28), red = rgb(255, 128, 139),
	green = rgb(86, 224, 175),
}
local accent = rgb(107, 170, 255)
local settings = {Notifikasi = true, Suara = false, Animasi = true}
local connections, syncRefreshers = {}, {}
local currentPage, minimized, confirming, disposed = nil, false, false, false

local function new(class, parent, props)
	local obj = Instance.new(class)
	for key, value in pairs(props) do obj[key] = value end
	obj.Parent = parent
	return obj
end

local gui = new("ScreenGui", playerGui, {
	Name = "ArvaneUI", ResetOnSpawn = false, ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
})

local uiAction = new("BindableEvent", gui, {Name = "Action"})

local function listen(signal, handler)
	table.insert(connections, signal:Connect(handler))
end
gui.Destroying:Connect(function()
	disposed = true
	for _, conn in ipairs(connections) do conn:Disconnect() end
end)

local function animate(obj, props, duration)
	if not settings.Animasi then
		for key, value in pairs(props) do obj[key] = value end
		return
	end
	Tweens:Create(obj, TweenInfo.new(duration or 0.15, Enum.EasingStyle.Quart), props):Play()
end

local function round(obj, radius) new("UICorner", obj, {CornerRadius = UDim.new(0, radius)}) end
local function outline(obj, color, transparency, thickness)
	return new("UIStroke", obj, {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = thickness or 1,
		Color = color or C.line, Transparency = transparency or 0,
	})
end
local function rect(parent, name, pos, size, color, radius)
	local f = new("Frame", parent, {
		Name = name, Position = pos, Size = size, BorderSizePixel = 0,
		BackgroundTransparency = color and 0 or 1, BackgroundColor3 = color or C.text,
	})
	if radius then round(f, radius) end
	return f
end
local function label(parent, text, pos, size, fontSize, color, font)
	return new("TextLabel", parent, {
		Name = "Label", Position = pos, Size = size, BackgroundTransparency = 1,
		Text = text, TextSize = fontSize, TextColor3 = color or C.text, Font = font or medium,
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
	})
end
local function button(parent, name, pos, size, color, radius)
	local b = new("TextButton", parent, {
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

local area = rect(gui, "SafeArea", px(0, 0), full)
local anchor = rect(area, "Anchor", UDim2.fromScale(0.5, 0.5), px(720, 405))
anchor.AnchorPoint = center
local fit = new("UIScale", anchor, {Scale = 1})
local window = rect(anchor, "Window", UDim2.fromScale(0.5, 0.5), full, C.base, 16)
window.AnchorPoint, window.Active = center, true
local zoom = new("UIScale", window, {Scale = 1})
outline(window, rgb(62, 71, 92))
local panel = rect(window, "Panel", px(0, 0), full)
local top = rect(panel, "Titlebar", px(0, 0), dim(1, 0, 0, 48), C.bar, 16)
rect(top, "Fill", px(0, 22), dim(1, 0, 0, 26), C.bar)
rect(top, "Line", px(0, 47), dim(1, 0, 0, 1), C.line)
local handle = rect(top, "Drag", px(0, 0), dim(1, -94, 1, -1))
handle.Active = true
icon(handle, "Arvane", px(26, 24))
label(handle, "ARVANE", px(46, 0), px(85, 48), 16, C.text, bold)
rect(handle, "Divider", px(128, 15), px(1, 18), C.line)
local pageTitle = label(handle, "", px(140, 0), dim(1, -140, 1, 0), 13, C.muted)
local identity = rect(handle, "Profile", dim(1, -169, 0, 0), px(169, 48))
local userName = label(identity, "@" .. player.Name, px(0, 0), px(131, 48), 12, C.muted)
userName.TextXAlignment = Enum.TextXAlignment.Right
local avatar = new("ImageLabel", identity, {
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
local tabs, pages = {}, {}
local submenus = {
	Main = {names = {"Fishing", "Fishing Settings", "Automation"}},
	Teleport = {names = {"Player", "Area", "Island", "NPC"}},
}
local subnav = rect(nav, "Submenu", px(0, 0), px(0, 0))
subnav.Visible = false
local layoutNavigation, orbitTween, sliderInput, teleportSearch

local function scrollPage(parent, name)
	local page = new("ScrollingFrame", parent, {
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
	active.CanvasPosition = Vector2.zero
	layoutNavigation()
	syncOrbit()
end

for i, name in ipairs(names) do
	if submenus[name] then
		pages[name] = rect(content, name, px(0, 0), full)
		pages[name].Visible = false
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
	menu.selected = menu.names[1]
	menu.tabs = {}
	menu.arrow = icon(tabs[parent].button, "Chevron", dim(1, -17, 0.5, 0), C.muted)
	new("UIScale", menu.arrow, {Scale = 0.74})
	for _, name in ipairs(menu.names) do
		addSubTab(parent, menu, name)
	end
end

-- Home
local home = pages.Home
local banner = rect(home, "Welcome", px(2, 2), dim(1, -5, 0, 150), Color3.new(1, 1, 1), 13)
banner.ClipsDescendants = true
local sky = new("UIGradient", banner, {Rotation = 12})
local rim = outline(banner)
local system = rect(banner, "Orbit", dim(1, -102, 0.5, 0), px(180, 180))
system.AnchorPoint = center
local artScale = new("UIScale", system, {Scale = 1})

local function disk(x, y, diameter, color, parent)
	local d = rect(parent or system, "Disk", px(x, y), px(diameter, diameter), color, diameter)
	d.AnchorPoint = center
	return d
end
for i, diameter in ipairs({114, 156, 208}) do outline(disk(90, 90, diameter), C.text, 0.77 + i * 0.05) end
local planet = disk(90, 90, 84, Color3.new(1, 1, 1))
local surface = new("UIGradient", planet, {Rotation = 57}); outline(planet, C.text, 0.74)
local orbit = rect(system, "MoonOrbit", px(0, 0), full)
local moon = disk(32, 142, 16, Color3.new(1, 1, 1), orbit)
local moonSurface = new("UIGradient", moon, {Rotation = 74})
orbitTween = Tweens:Create(orbit, TweenInfo.new(42, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1), {Rotation = 360})
gui.Destroying:Connect(function() orbitTween:Cancel() end)
disk(142, 67, 6, C.text); disk(66, 16, 4, C.text, orbit)
for _, p in ipairs({{8, 63}, {145, 121}, {26, 104}, {166, 78}, {-21, 132}, {43, 42}}) do disk(p[1], p[2], 2, C.text).BackgroundTransparency = 0.3 end
for _, p in ipairs({{4, 91}, {132, 29}, {164, 141}}) do for _, size in ipairs({px(2, 12), px(10, 2)}) do rect(system, "Star", px(p[1], p[2]), size, C.text, 2).AnchorPoint = center end end
local deep = rgb(43, 76, 201)
sky.Color = ColorSequence.new({
	ColorSequenceKeypoint.new(0, C.bar:Lerp(deep, 0.14)),
	ColorSequenceKeypoint.new(0.78, C.base:Lerp(deep, 0.58)),
	ColorSequenceKeypoint.new(1, C.bar:Lerp(deep, 0.31)),
})
surface.Color = ColorSequence.new({
	ColorSequenceKeypoint.new(0, C.text),
	ColorSequenceKeypoint.new(0.28, accent),
	ColorSequenceKeypoint.new(0.56, deep),
	ColorSequenceKeypoint.new(0.92, C.base:Lerp(deep, 0.2)),
	ColorSequenceKeypoint.new(1, deep),
})
moonSurface.Color = ColorSequence.new(C.text, accent)
rim.Color = C.base:Lerp(accent, 0.37)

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
teleportSearch = new("TextBox", searchBar, {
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
	output.Text = good and not settings.Notifikasi and "" or message
	output.TextColor3 = good and accent or C.muted
	if output ~= coordStatus then output.Parent.CanvasPosition = Vector2.zero end
end

local function selectPlayer(target)
	if target.Parent ~= Players then
		setStatus(playerStatus, "That player left the server.", false)
		return
	end
	local hrp = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
	local myHRP = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if not hrp or not myHRP then
		setStatus(playerStatus, "Character not ready.", false)
		return
	end
	myHRP.AssemblyLinearVelocity = Vector3.zero
	myHRP.CFrame = CFrame.new(hrp.Position + Vector3.new(0, 3, 0))
	setStatus(playerStatus, "Teleported to @" .. target.Name, true)
	uiAction:Fire("TeleportPlayer", target)
end

local function teleportRow(parent, name, text, y, onSelect, showCategory)
	local b = button(parent, name, px(0, y), dim(1, 0, 0, 44), C.card, 9)
	hover(b, C.card, C.hover)
	local title = label(b, text, px(12, 0), dim(1, showCategory and -88 or -46, 1, 0), 13)
	local category
	if showCategory then
		category = label(b, "", dim(1, -80, 0, 0), px(48, 44), 12, accent)
		category.TextXAlignment = Enum.TextXAlignment.Right
	end
	icon(b, "Chevron", dim(1, -18, 0.5, 0), C.muted)
	b.Activated:Connect(onSelect)
	return b, title, category
end

-- Reuse a small set of rows for the long NPC list and global search results.
local function scrollingChoices(page, offset, showCategory)
	page.AutomaticCanvasSize = Enum.AutomaticSize.None
	local body = rect(page, "Destinations", px(3, offset), dim(1, -10, 0, 0))
	local items, pool, stride, first = {}, {}, 50, 0
	local function createRow()
		local row = {}
		row.button, row.title, row.tag = teleportRow(body, "", "", 0, function()
			local choice = row.choice
			if not choice then return end
			if showCategory then showPage("Teleport", choice.category) end
			choice.onSelect()
		end, showCategory)
		row.location = label(row.button, "", px(12, 23), dim(1, -44, 0, 17), 12, C.text)
		row.gps = label(row.button, "", px(12, 40), dim(1, -44, 0, 16), 11, C.muted)
		return row
	end
	local function refresh()
		-- Both positions are screen pixels. Convert their difference back to unscaled UI units.
		local scroll = (page.AbsolutePosition.Y - body.AbsolutePosition.Y) / fit.Scale
		local start = math.max(1, math.floor(scroll / stride))
		if start == first then return end
		first = start
		-- At most seven rows fit at the largest panel height, plus a buffer on each side.
		for slot = 1, 10 do
			local index = first + slot - 1
			local choice, row = items[index], pool[slot]
			if choice then
				if not row then row = createRow(); pool[slot] = row end
				row.choice = choice
				local detailed = choice.location ~= nil
				local height = stride - 6
				row.button.Name, row.button.Visible = choice.name, true
				row.button.Position, row.button.Size = px(0, (index - 1) * stride), dim(1, 0, 0, height)
				row.title.Text = choice.text
				row.title.Size = dim(1, showCategory and -88 or -46, 0, detailed and 26 or height)
				if row.tag then
					row.tag.Text, row.tag.Size = choice.category, px(48, detailed and 26 or height)
				end
				row.location.Visible, row.gps.Visible = detailed, detailed
				if detailed then
					row.location.Text, row.gps.Text = choice.location, choice.gps
					row.gps.TextColor3 = choice.checkGPS and rgb(255, 195, 104) or C.muted
				end
			elseif row then
				row.choice, row.button.Visible = nil, false
			end
		end
	end
	page:GetPropertyChangedSignal("CanvasPosition"):Connect(refresh)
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
local showMatches = scrollingChoices(searchResults, 0, true)

local function searchKey(text)
	return (text:lower():gsub("[%s'%-]", ""))
end

local choices = {}
local function addTeleportChoice(category, parent, name, text, y, onSelect)
	local row = teleportRow(parent, name, text, y, onSelect)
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
	setStatus(playerStatus, "Player list updated.", false)
end)
listen(Players.PlayerAdded, function() refreshPlayers() end)
listen(Players.PlayerRemoving, refreshPlayers)
refreshPlayers()

local function teleportToCoordinates(x, y, z, output, message)
	local hrp = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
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
			category = "NPC", index = i, name = name, text = name, location = location,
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
	local showNPCs = scrollingChoices(page, 63, false)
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
	local box = new("TextBox", field, {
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
local function toggle(parent, text, state, key, y, height, onChange)
	local b = button(parent, text, px(2, y), dim(1, -8, 0, height), C.card, 10)
	outline(b); hover(b, C.card, C.hover)
	label(b, text, px(14, 0), dim(1, -82, 1, 0), 14)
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
	{"Notifications", "Notifikasi"},
	{"Sound", "Suara"},
	{"Animations", "Animasi", syncOrbit},
}) do
	toggle(pages.Misc, option[1], settings, option[2], 2 + (i - 1) * 66, 56, option[3])
end

local config = _G.Config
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
	if disposed or not config.isEquipRpd then return end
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
		local action = parent:FindFirstChild(name)
		if action and (action:IsA("RemoteEvent") or action:IsA("RemoteFunction")) then
			return action
		end
	end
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
	if disposed or not config.AutoSell or _G.__ArvaneSalePending then return end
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
	displaySellStatus()
end)

local options = {
	{"Auto Equip Rod", "isEquipRpd", saveConfig},
	{"Auto Cast", "AutoCast", function(on)
		if not on and _G.ResetAutoCastState then pcall(_G.ResetAutoCastState) end
		saveConfig()
	end},
	{"Auto Shake", "AutoShake", function() saveConfig() end},
	{"Instant Bobber", "InstantCast", function() saveConfig() end},
	{"Auto Reel", "AutoReel", function(on)
		config.InstantReel = on
		saveConfig()
	end},
	{"Auto Perfect Catch", "AutoPerfectCatch", function() saveConfig() end},
	{"Auto Minigame", "AutoMinigame", function(on)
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
for i, option in ipairs(options) do
	toggle(fishing, option[1], config, option[2], 44 + (i - 1) * 48, 41, option[3])
end
if config.AutoMinigame and _G.SetNukeEnabled then pcall(_G.SetNukeEnabled, true) end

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
		if confirming or minimized or sliderInput then return end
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
end

makeMiniSlider(fishSettings, "Bar Size", 162, 1, 3, 0.1, "x",
	function() return config.barSize end,
	function(v) config.barSize = v; _G.__var.barSize = v end
)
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
	for _, fn in ipairs(syncRefreshers) do pcall(fn) end
end)

local help = label(fishSettings, "Drag the slider or use + and − to adjust the percentage.", px(4, 452), dim(1, -12, 0, 36), 13, C.muted, regular)
help.TextWrapped, help.TextYAlignment = true, Enum.TextYAlignment.Top

-- Bar GUI Scale loop
listen(RunService.RenderStepped, function()
	if not (config.AutoReel) then return end
	local barMult = tonumber((_G.__var and _G.__var.barSize) or config.barSize) or 1
	if barMult <= 1 then return end
	local rGui = playerGui:FindFirstChild("reel") or playerGui:FindFirstChild("Reel")
	if not (rGui and rGui:IsA("ScreenGui") and rGui.Enabled) then return end
	pcall(function()
		for _, obj in ipairs(rGui:GetDescendants()) do
			if obj:IsA("GuiObject") then
				local n = obj.Name:lower()
				if (n == "playerbar" or n == "player_bar" or n == "whitebar" or n == "catchbar") and not obj:FindFirstChild("fish") then
					local base = obj:GetAttribute("BaseSizeXScale")
					if not base and obj.Size.X.Scale > 0 then
						base = obj.Size.X.Scale
						obj:SetAttribute("BaseSizeXScale", base)
					end
					if base then
						obj.Size = UDim2.new(math.clamp(base * barMult, 0.02, 1), obj.Size.X.Offset, obj.Size.Y.Scale, obj.Size.Y.Offset)
					end
				end
			end
		end
	end)
end)

-- About
local about = pages.About
icon(about, "Arvane", px(14, 20))
label(about, "ARVANE", px(35, 2), dim(1, -38, 0, 36), 18, C.text, bold)
for i, tip in ipairs({
	{"Move the panel", "Drag the title bar to move the panel."},
	{"Minimize the panel", "Press the minus button, then tap the Arvane logo to restore the panel."},
	{"Close the panel", "Rejoin the game to reopen Arvane after closing it."},
}) do
	local y = 52 + (i - 1) * 76
	label(about, tip[1], px(4, y), dim(1, -10, 0, 20), 14, C.text, bold)
	local desc = label(about, tip[2], px(4, y + 23), dim(1, -12, 0, 49), 13, C.muted, regular)
	desc.TextWrapped, desc.TextYAlignment = true, Enum.TextYAlignment.Top
end

-- Restore & Confirm
local restore = button(area, "Restore", dim(0, 35, 0.5, 0), px(48, 48), C.bar, 14)
restore.AnchorPoint, restore.Visible = center, false
outline(restore, accent, 0.14, 1.4)
icon(restore, "Arvane", px(24, 24)); hover(restore, C.bar, C.hover)
local function setMinimized(value)
	if disposed or confirming or minimized == value then return end
	minimized, sliderInput = value, nil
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
local dialogScale = new("UIScale", dialog, {Scale = 1})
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
	confirming, modal.Visible, sliderInput = open, open, nil
	syncOrbit(); panel.Interactable = not open
	if GuiService.SelectedObject then GuiService.SelectedObject = open and cancel or closeBtn end
	if open then dialogScale.Scale = 0.94; animate(dialogScale, {Scale = 1}, 0.16) end
end
closeBtn.Activated:Connect(function() setConfirm(true) end)
cancel.Activated:Connect(function() setConfirm(false) end)
confirm.Activated:Connect(function() if confirming then gui:Destroy() end end)

-- Drag & Reflow
local drag
local function bounded(target, point)
	local size = area.AbsoluteSize
	local halfX = target == anchor and anchor.Size.X.Offset * fit.Scale / 2 or 24
	local halfY = target == anchor and anchor.Size.Y.Offset * fit.Scale / 2 or 24
	local marginX = math.min(halfX + 5, size.X / 2)
	local marginY = math.min(halfY + 5, size.Y / 2)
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
			topGap = math.floor((h - 48 - tabCount * step - subCount * subStep) / 2)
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

local function reflow()
	local size = area.AbsoluteSize
	if size.X < 1 or size.Y < 1 then return end
	drag, sliderInput = nil, nil
	local availableW, availableH = math.max(1, size.X - 16), math.max(1, size.Y - 16)
	compact = availableW < 550 and availableH > availableW * 0.82
	local w, h
	if compact then
		w = math.clamp(availableW, 320, 470); h = math.clamp(availableH, 370, 518)
	else
		w = math.clamp(math.floor(math.min(availableW * 0.86, availableH * 1.5)), 560, 720)
		h = math.floor(w * 9 / 16 + 0.5)
	end
	fit.Scale = math.min(1, availableW / w, availableH / h)
	anchor.Size = px(w, h)
	bounded(anchor, size / 2); bounded(restore, Vector2.new(35, size.Y / 2))
	identity.Visible = not compact
	local side = sidebarWidth(w)
	layoutNavigation()
	local bodyHeight = h - (compact and 132 or 72)
	local bodyWidth = w - (compact and 20 or side + 24)
	local heroH = math.floor(bodyHeight * 0.53)
	banner.Size = dim(1, -5, 0, heroH)
	artScale.Scale = math.min(1.18, heroH / 165, bodyWidth / 463)
	system.Position = dim(1, -100 * artScale.Scale, 0.5, 0)
	greeting.Size = dim(1, -24 - 172 * artScale.Scale, 0, 38)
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
area:GetPropertyChangedSignal("AbsoluteSize"):Connect(reflow)

local function beginDrag(surface, target)
	surface.InputBegan:Connect(function(input)
		local touch = input.UserInputType == Enum.UserInputType.Touch
		if drag or sliderInput or confirming or (not touch and input.UserInputType ~= Enum.UserInputType.MouseButton1) then return end
		local pos = target.Position
		drag = {input = input, touch = touch, start = input.Position, target = target, origin = Vector2.new(pos.X.Offset, pos.Y.Offset), moved = false}
	end)
end
beginDrag(handle, anchor); beginDrag(restore, restore)
listen(Input.InputChanged, function(input)
	if not drag or confirming then return end
	if drag.touch then if input ~= drag.input then return end elseif input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
	local delta = input.Position - drag.start
	if not drag.moved and delta.Magnitude < 6 then return end
	drag.moved = true; bounded(drag.target, drag.origin + Vector2.new(delta.X, delta.Y))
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

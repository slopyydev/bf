-- Player-Only Aim + Safe Move Redirection + FOV-Only Tracers (Mobile + Minimize)

local gameRef = game
local workspaceRef = workspace
local Players = gameRef:GetService("Players")
local RunService = gameRef:GetService("RunService")
local UserInputService = gameRef:GetService("UserInputService")
local CoreGui = gameRef:GetService("CoreGui")

local localPlayer = Players.LocalPlayer
local mouse = localPlayer:GetMouse()
local currentCamera = workspaceRef.CurrentCamera

local drawingLib = Drawing or drawing
local checkCaller = checkcaller or function() return false end
local isTouchDevice = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

-- -------------------------------------------------------------------------
-- Single-Instance Guard & Connection Tracker
-- -------------------------------------------------------------------------
local uid = tostring(os.clock()) .. "_" .. tostring(math.random(100000, 999999))
if shared.plrAimOnly and shared.plrAimOnly.close and shared.plrAimOnly.uid ~= uid then
	pcall(function() shared.plrAimOnly:close() end)
end

local connections = {}
local function trackConn(signal, fn)
	local conn = signal:Connect(fn)
	table.insert(connections, conn)
	return conn
end

trackConn(workspaceRef:GetPropertyChangedSignal("CurrentCamera"), function()
	currentCamera = workspaceRef.CurrentCamera
end)

-- -------------------------------------------------------------------------
-- Config (Safe Defaults + FOV-Only Tracers)
-- -------------------------------------------------------------------------
local Config = {
	enabled = true,
	silentAim = true,
	redirectMoves = true,
	strictMoveWindow = true,
	moveWindowSec = 0.65,
	ignoreTeam = true,
	hookLegacyRays = false,
	hookMouse = true,
	hookRemotes = false,
	hookRaycastFn = false,
	ignoreWalls = true,
	maxRange = 1500,
	fovEnabled = true,
	fovRadius = isTouchDevice and 210 or 260,
	fovSides = 36,
	fovFromMouse = false,
	prediction = true,
	leadTime = 0.14,
	tracersEnabled = true,
	tracersFovOnly = true,
	tracerThickness = 1.5,
	tracerTransparency = 0.25,
	toggleKey = Enum.KeyCode.RightAlt,
}

local MOVE_KEYS = {
	[Enum.KeyCode.Z] = true,
	[Enum.KeyCode.X] = true,
	[Enum.KeyCode.C] = true,
	[Enum.KeyCode.V] = true,
	[Enum.KeyCode.F] = true,
}

-- -------------------------------------------------------------------------
-- World & Player Helpers (No NPCs)
-- -------------------------------------------------------------------------
local myChar, myRoot
local function refreshSelf()
	myChar = localPlayer.Character
	if myChar and myChar.Parent then
		myRoot = myChar:FindFirstChild("HumanoidRootPart")
			or myChar:FindFirstChild("UpperTorso")
			or myChar:FindFirstChild("Torso")
			or myChar.PrimaryPart
	else
		myRoot = nil
	end
end
refreshSelf()
trackConn(localPlayer.CharacterAdded, function() task.wait(0.15); refreshSelf() end)
trackConn(localPlayer.CharacterRemoving, function() myChar, myRoot = nil, nil end)

local function isSameTeam(plr)
	if not plr or plr == localPlayer then return true end
	if localPlayer.Team ~= nil and plr.Team == localPlayer.Team and plr.Neutral == false then
		return true
	end
	if localPlayer.TeamColor and plr.TeamColor == localPlayer.TeamColor and plr.Neutral == false then
		return true
	end
	local char = plr.Character
	if char and (char:GetAttribute("Ally") == true or char:GetAttribute("Friendly") == true or char:GetAttribute("Teammate") == true) then
		return true
	end
	return false
end

local function getAimPart(model)
	return model:FindFirstChild("Head")
		or model:FindFirstChild("HumanoidRootPart")
		or model:FindFirstChild("UpperTorso")
		or model:FindFirstChild("Torso")
		or model.PrimaryPart
		or model:FindFirstChildWhichIsA("BasePart", true)
end

local function getRootPart(model)
	return model:FindFirstChild("HumanoidRootPart")
		or model:FindFirstChild("UpperTorso")
		or model:FindFirstChild("Torso")
		or model.PrimaryPart
		or getAimPart(model)
end

local function getPlayerTarget(plr)
	if not plr or plr == localPlayer then return nil end
	if Config.ignoreTeam and isSameTeam(plr) then return nil end
	local char = plr.Character
	if not char or not char:IsDescendantOf(workspaceRef) then return nil end
	if char:FindFirstChildOfClass("ForceField") then return nil end

	local hum = char:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 or hum.MaxHealth <= 0 then return nil end
	if hum:GetState() == Enum.HumanoidStateType.Dead then return nil end

	local root = getRootPart(char)
	local part = getAimPart(char)
	if not root or not part or not part:IsDescendantOf(workspaceRef) then return nil end

	return { player = plr, model = char, root = root, part = part, hum = hum }
end

local visParams = RaycastParams.new()
visParams.FilterType = Enum.RaycastFilterType.Exclude

local function isVisible(model, part)
	if Config.ignoreWalls then return true end
	if not currentCamera or not part then return false end
	local origin = currentCamera.CFrame.Position
	local delta = part.Position - origin
	if delta.Magnitude <= 1e-3 then return true end

	local ignore = {}
	if myChar then table.insert(ignore, myChar) end
	table.insert(ignore, currentCamera)
	visParams.FilterDescendantsInstances = ignore

	local res = workspaceRef:Raycast(origin, delta, visParams)
	return (not res) or res.Instance:IsDescendantOf(model)
end

-- -------------------------------------------------------------------------
-- Math & Prediction
-- -------------------------------------------------------------------------
local function isFiniteVec3(v)
	return typeof(v) == "Vector3" and v.X == v.X and v.Y == v.Y and v.Z == v.Z
		and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

local function safeUnitDir(origin, target)
	if not (isFiniteVec3(origin) and isFiniteVec3(target)) then return nil end
	local d = target - origin
	local m = d.Magnitude
	return (m > 1e-4) and (d / m) or nil
end

local function toViewport(pos)
	if not currentCamera or not isFiniteVec3(pos) then return Vector3.zero, false end
	local ok, sp, onScreen = pcall(function()
		return currentCamera:WorldToViewportPoint(pos)
	end)
	if not ok or typeof(sp) ~= "Vector3" then return Vector3.zero, false end
	return sp, onScreen == true
end

local function getFovAnchor(vp)
	if Config.fovFromMouse and not isTouchDevice then
		return Vector2.new(mouse.X, mouse.Y + 36)
	end
	return Vector2.new(vp.X * 0.5, vp.Y * 0.5)
end

local velHist = {}
local function getPredictedPos(target)
	local pos = target.part.Position
	if not Config.prediction then return pos end
	local now = os.clock()
	local prev = velHist[target.player]
	local vel = (target.root and target.root:IsA("BasePart")) and target.root.AssemblyLinearVelocity or Vector3.zero
	if prev and (now - prev.t) > 0.005 and (now - prev.t) < 0.25 then
		local calcVel = (pos - prev.pos) / (now - prev.t)
		if isFiniteVec3(calcVel) and calcVel.Magnitude < 250 then
			vel = vel:Lerp(calcVel, 0.5)
		end
	end
	velHist[target.player] = { pos = pos, t = now }
	local out = pos + Vector3.new(vel.X, vel.Y * 0.65, vel.Z) * Config.leadTime
	return isFiniteVec3(out) and out or pos
end

-- -------------------------------------------------------------------------
-- Input Tracking (Mouse + Touch, Does NOT block or sink inputs)
-- -------------------------------------------------------------------------
local alive = true
local m1Held = false
local lastCombatInput = 0

trackConn(UserInputService.InputBegan, function(input, processed)
	if processed then return end
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		m1Held = true
		lastCombatInput = os.clock()
	elseif MOVE_KEYS[input.KeyCode] then
		lastCombatInput = os.clock()
	end
end)

trackConn(UserInputService.InputEnded, function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		m1Held = false
	end
end)

local function inCombatWindow()
	if not Config.strictMoveWindow then return true end
	if m1Held then return true end
	return (os.clock() - lastCombatInput) <= Config.moveWindowSec
end

-- -------------------------------------------------------------------------
-- Target Lock State
-- -------------------------------------------------------------------------
local lockedPlayer, lockedPart, lockedPos

local function clearLock()
	lockedPlayer, lockedPart, lockedPos = nil, nil, nil
end

local function stepTarget()
	if not Config.enabled or not currentCamera then
		clearLock()
		return
	end

	local vp = currentCamera.ViewportSize
	local anchor = getFovAnchor(vp)
	local originPos = (myRoot and myRoot.Parent and myRoot.Position) or currentCamera.CFrame.Position

	local bestScore = math.huge
	local bestTarget

	for _, plr in ipairs(Players:GetPlayers()) do
		local t = getPlayerTarget(plr)
		if not t then continue end

		local dist = (t.part.Position - originPos).Magnitude
		if dist > Config.maxRange then continue end

		local sp, onScreen = toViewport(t.part.Position)
		if not onScreen or sp.Z <= 0 then continue end
		local fovDist = (Vector2.new(sp.X, sp.Y) - anchor).Magnitude
		if fovDist > Config.fovRadius then continue end
		if not isVisible(t.model, t.part) then continue end

		local score = dist + fovDist * 0.05
		if score < bestScore then
			bestScore = score
			bestTarget = t
		end
	end

	if not bestTarget then
		clearLock()
		return
	end

	lockedPlayer = bestTarget.player
	lockedPart = bestTarget.part
	lockedPos = getPredictedPos(bestTarget)
end

-- -------------------------------------------------------------------------
-- Safe Player Move Redirection Hooks
-- -------------------------------------------------------------------------
local function canRedirect()
	return alive
		and Config.enabled
		and Config.silentAim
		and Config.redirectMoves
		and isFiniteVec3(lockedPos)
		and inCombatWindow()
end

local function redirectRemoteArgs(args, target)
	local changed = false
	for i = 1, #args do
		local v = args[i]
		if isFiniteVec3(v) then
			if not myRoot or (v - myRoot.Position).Magnitude > 14 then
				args[i] = target
				changed = true
			end
		elseif typeof(v) == "CFrame" then
			if not myRoot or (v.Position - myRoot.Position).Magnitude > 14 then
				args[i] = CFrame.lookAt(target, target + v.LookVector)
				changed = true
			end
		end
	end
	return changed
end

local inHook = false
local origNamecall, origIndex, origRaycastFn
if type(hookmetamethod) == "function" and type(getnamecallmethod) == "function" then
	pcall(function()
		origNamecall = hookmetamethod(gameRef, "__namecall", function(self, ...)
			if inHook or checkCaller() or not canRedirect() then
				return origNamecall(self, ...)
			end
			local method = getnamecallmethod()
			local target = lockedPos

			if self == workspaceRef then
				if method == "Raycast" then
					local origin, dir, params = ...
					if isFiniteVec3(origin) and isFiniteVec3(dir) then
						local unit = safeUnitDir(origin, target)
						if unit then
							inHook = true
							local ok, ret = pcall(origNamecall, self, origin, unit * dir.Magnitude, params)
							inHook = false
							if ok then return ret end
						end
					end
				elseif Config.hookLegacyRays and (
					method == "FindPartOnRay"
					or method == "FindPartOnRayWithIgnoreList"
					or method == "FindPartOnRayWithWhitelist"
					or method == "Spherecast"
					or method == "Blockcast"
				) then
					local args = { ... }
					if typeof(args[1]) == "Ray" then
						local r = args[1]
						local unit = safeUnitDir(r.Origin, target)
						if unit then
							args[1] = Ray.new(r.Origin, unit * r.Direction.Magnitude)
							inHook = true
							local ok, ret = pcall(origNamecall, self, unpack(args))
							inHook = false
							if ok then return ret end
						end
					elseif isFiniteVec3(args[1]) and isFiniteVec3(args[2]) then
						local unit = safeUnitDir(args[1], target)
						if unit then
							args[2] = unit * args[2].Magnitude
							inHook = true
							local ok, ret = pcall(origNamecall, self, unpack(args))
							inHook = false
							if ok then return ret end
						end
					end
				end
			elseif Config.hookRemotes and (method == "FireServer" or method == "InvokeServer") then
				local args = { ... }
				if redirectRemoteArgs(args, target) then
					inHook = true
					local ok, ret = pcall(origNamecall, self, unpack(args))
					inHook = false
					if ok then return ret end
				end
			end

			return origNamecall(self, ...)
		end)

		origIndex = hookmetamethod(mouse, "__index", function(self, key)
			if not inHook and not checkCaller() and Config.hookMouse and canRedirect() then
				if key == "Hit" then
					local look = currentCamera and currentCamera.CFrame.LookVector or Vector3.zAxis
					return CFrame.lookAt(lockedPos, lockedPos + look)
				elseif key == "Target" and lockedPart and lockedPart.Parent then
					return lockedPart
				elseif key == "UnitRay" and currentCamera then
					local origin = currentCamera.CFrame.Position
					local unit = safeUnitDir(origin, lockedPos)
					if unit then return Ray.new(origin, unit) end
				end
			end
			return origIndex(self, key)
		end)
	end)

	if Config.hookRaycastFn and hookfunction and type(workspaceRef.Raycast) == "function" then
		pcall(function()
			origRaycastFn = hookfunction(workspaceRef.Raycast, function(ws, origin, dir, params)
				if not inHook and not checkCaller() and canRedirect() and isFiniteVec3(origin) and isFiniteVec3(dir) then
					local unit = safeUnitDir(origin, lockedPos)
					if unit then
						inHook = true
						local ok, ret = pcall(origRaycastFn, ws, origin, unit * dir.Magnitude, params)
						inHook = false
						if ok then return ret end
					end
				end
				return origRaycastFn(ws, origin, dir, params)
			end)
		end)
	end
end

-- -------------------------------------------------------------------------
-- Mobile-Safe GUI Setup + Minimize Button + Dragging
-- -------------------------------------------------------------------------
local function getGuiParent()
	if type(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and h then return h end
	end
	local ok, cg = pcall(function() return CoreGui end)
	if ok and cg then
		local testOk = pcall(function()
			local f = Instance.new("Folder")
			f.Parent = cg
			f:Destroy()
		end)
		if testOk then return cg end
	end
	return localPlayer:WaitForChild("PlayerGui")
end

local gui = Instance.new("ScreenGui")
gui.Name = "PlrTracersOnlyGUI"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = getGuiParent()

local overlayLayer = Instance.new("Frame")
overlayLayer.Name = "OverlayLayer"
overlayLayer.Size = UDim2.fromScale(1, 1)
overlayLayer.BackgroundTransparency = 1
overlayLayer.ZIndex = 1
overlayLayer.Parent = gui

local function enableDrag(handle, target)
	local dragging = false
	local dragInput
	local dragStart
	local startPos

	trackConn(handle.InputBegan, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = target.Position
			dragInput = input

			local endConn
			endConn = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
					if endConn then endConn:Disconnect() end
				end
			end)
		end
	end)

	trackConn(handle.InputChanged, function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			dragInput = input
		end
	end)

	trackConn(UserInputService.InputChanged, function(input)
		if dragging and input == dragInput then
			local delta = input.Position - dragStart
			target.Position = UDim2.fromOffset(startPos.X.Offset + delta.X, startPos.Y.Offset + delta.Y)
		end
	end)
end

-- Main Panel
local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(244, 326)
frame.Position = UDim2.fromOffset(18, 110)
frame.BackgroundColor3 = Color3.fromRGB(12, 12, 12)
frame.BorderSizePixel = 0
frame.Active = true
frame.ZIndex = 10
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)
local stroke = Instance.new("UIStroke", frame)
stroke.Color = Color3.fromRGB(60, 60, 60)

if isTouchDevice then
	local scale = Instance.new("UIScale")
	scale.Scale = 1.08
	scale.Parent = frame
end

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 34)
header.BackgroundTransparency = 1
header.ZIndex = 11
header.Parent = frame

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -48, 1, 0)
title.Position = UDim2.fromOffset(10, 0)
title.BackgroundTransparency = 1
title.Text = "PLAYERS ONLY // FOV"
title.TextColor3 = Color3.fromRGB(255, 255, 255)
title.Font = Enum.Font.GothamBold
title.TextSize = 12
title.TextXAlignment = Enum.TextXAlignment.Left
title.ZIndex = 12
title.Parent = header

local minimizeBtn = Instance.new("TextButton")
minimizeBtn.Name = "MinimizeBtn"
minimizeBtn.Size = UDim2.fromOffset(30, 26)
minimizeBtn.Position = UDim2.new(1, -36, 0, 4)
minimizeBtn.BackgroundColor3 = Color3.fromRGB(28, 28, 28)
minimizeBtn.Text = "-"
minimizeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
minimizeBtn.Font = Enum.Font.GothamBold
minimizeBtn.TextSize = 16
minimizeBtn.AutoButtonColor = true
minimizeBtn.ZIndex = 13
minimizeBtn.Parent = header
Instance.new("UICorner", minimizeBtn).CornerRadius = UDim.new(0, 6)

-- Minimized Floating Pill (Mobile-friendly restore button)
local miniBtn = Instance.new("TextButton")
miniBtn.Name = "MinimizedPill"
miniBtn.Size = UDim2.fromOffset(74, 36)
miniBtn.Position = frame.Position
miniBtn.BackgroundColor3 = Color3.fromRGB(16, 16, 16)
miniBtn.Text = "PLR +"
miniBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
miniBtn.Font = Enum.Font.GothamBold
miniBtn.TextSize = 13
miniBtn.Visible = false
miniBtn.ZIndex = 20
miniBtn.Parent = gui
Instance.new("UICorner", miniBtn).CornerRadius = UDim.new(0, 10)
local miniStroke = Instance.new("UIStroke", miniBtn)
miniStroke.Color = Color3.fromRGB(85, 85, 85)

local function setMinimized(state)
	frame.Visible = not state
	miniBtn.Visible = state
	if state then
		miniBtn.Position = frame.Position
	else
		frame.Position = miniBtn.Position
	end
end

minimizeBtn.MouseButton1Click:Connect(function()
	setMinimized(true)
end)

miniBtn.MouseButton1Click:Connect(function()
	setMinimized(false)
end)

enableDrag(header, frame)
enableDrag(miniBtn, miniBtn)

local function makeToggle(label, y, key)
	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(1, -16, 0, 30)
	btn.Position = UDim2.fromOffset(8, y)
	btn.BackgroundColor3 = Color3.fromRGB(24, 24, 24)
	btn.TextColor3 = Color3.fromRGB(255, 255, 255)
	btn.Font = Enum.Font.GothamMedium
	btn.TextSize = 11
	btn.AutoButtonColor = true
	btn.ZIndex = 12
	btn.Parent = frame
	Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)

	local function refresh()
		btn.Text = string.format("%s: %s", label, Config[key] and "ON" or "OFF")
	end
	refresh()

	btn.MouseButton1Click:Connect(function()
		Config[key] = not Config[key]
		refresh()
	end)
end

makeToggle("Player Aim & Tracers", 40, "enabled")
makeToggle("Ignore Team / Allies", 75, "ignoreTeam")
makeToggle("Redirect Moves", 110, "redirectMoves")
makeToggle("Strict Key Window", 145, "strictMoveWindow")
makeToggle("Hook Mouse.Hit", 180, "hookMouse")
makeToggle("Hook Remotes (Risky)", 215, "hookRemotes")
makeToggle("Player Tracers", 250, "tracersEnabled")
makeToggle("FOV Only Tracers", 285, "tracersFovOnly")

trackConn(UserInputService.InputBegan, function(input, processed)
	if processed then return end
	if input.KeyCode == Config.toggleKey then
		setMinimized(frame.Visible)
	end
end)

-- -------------------------------------------------------------------------
-- Tracers (Drawing API with ScreenGui Fallback for Mobile Executors)
-- -------------------------------------------------------------------------
local useDrawing = type(drawingLib) == "table" and type(drawingLib.new) == "function"

local function makeDrawing(kind, props)
	if useDrawing then
		local ok, obj = pcall(drawingLib.new, kind)
		if ok and obj then
			for k, v in pairs(props) do
				pcall(function() obj[k] = v end)
			end
			return obj
		end
	end

	if kind == "Circle" then
		local f = Instance.new("Frame")
		f.BackgroundTransparency = 1
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.ZIndex = 2
		f.Parent = overlayLayer
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = f
		local st = Instance.new("UIStroke")
		st.Thickness = props.Thickness or 1.5
		st.Color = props.Color or Color3.fromRGB(255, 255, 255)
		st.Parent = f
		return { _ui = f, _stroke = st, _isCircle = true, _filled = props.Filled == true, Visible = false }
	elseif kind == "Line" then
		local bar = Instance.new("Frame")
		bar.AnchorPoint = Vector2.new(0.5, 0.5)
		bar.BorderSizePixel = 0
		bar.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		bar.ZIndex = 2
		bar.Parent = overlayLayer
		return { _ui = bar, _isLine = true, Visible = false }
	end
end

local function removeDrawing(obj)
	if not obj then return end
	if type(obj) == "table" and obj._ui then
		pcall(function() obj._ui:Destroy() end)
	else
		pcall(function() obj:Remove() end)
	end
end

local function syncDrawing(obj, props)
	if not obj then return end
	if type(obj) == "table" and obj._ui then
		local ui = obj._ui
		if props.Visible ~= nil then ui.Visible = props.Visible end
		if obj._isCircle then
			local r = props.Radius or 10
			ui.Size = UDim2.fromOffset(r * 2, r * 2)
			if props.Position then
				ui.Position = UDim2.fromOffset(props.Position.X, props.Position.Y)
			end
			if obj._filled then
				ui.BackgroundTransparency = props.Transparency and (1 - props.Transparency) or 0.1
				ui.BackgroundColor3 = props.Color or Color3.fromRGB(255, 65, 65)
				obj._stroke.Thickness = 0
			else
				ui.BackgroundTransparency = 1
				obj._stroke.Color = props.Color or Color3.fromRGB(255, 255, 255)
				obj._stroke.Thickness = props.Thickness or 1.2
			end
		elseif obj._isLine and props.From and props.To then
			local delta = props.To - props.From
			local len = delta.Magnitude
			local mid = (props.From + props.To) * 0.5
			ui.Size = UDim2.fromOffset(len, math.max(props.Thickness or 1.5, 1))
			ui.Position = UDim2.fromOffset(mid.X, mid.Y)
			ui.Rotation = math.deg(math.atan2(delta.Y, delta.X))
			ui.BackgroundColor3 = props.Color or Color3.fromRGB(255, 255, 255)
			ui.BackgroundTransparency = props.Transparency or 0.25
		end
	else
		for k, v in pairs(props) do
			pcall(function() obj[k] = v end)
		end
	end
end

local fovCircle = makeDrawing("Circle", {
	Filled = false,
	NumSides = Config.fovSides,
	Thickness = 1.2,
	Transparency = 0.85,
	Color = Color3.fromRGB(255, 255, 255),
	Visible = false,
})

local predDot = makeDrawing("Circle", {
	Filled = true,
	Radius = 4,
	NumSides = 16,
	Color = Color3.fromRGB(255, 65, 65),
	Transparency = 0.9,
	Visible = false,
})

local tracerLines = {}

local function clearTracers()
	for plr, line in pairs(tracerLines) do
		removeDrawing(line)
		tracerLines[plr] = nil
	end
end

trackConn(Players.PlayerRemoving, function(plr)
	velHist[plr] = nil
	if lockedPlayer == plr then clearLock() end
	if tracerLines[plr] then
		removeDrawing(tracerLines[plr])
		tracerLines[plr] = nil
	end
end)

local function getTracerOrigin(vp)
	if myRoot and myRoot.Parent then
		local sp, onScreen = toViewport(myRoot.Position)
		if onScreen and sp.Z > 0 then
			return Vector2.new(sp.X, sp.Y)
		end
	end
	return Vector2.new(vp.X * 0.5, vp.Y)
end

local function stepVisuals()
	if not currentCamera then return end
	local vp = currentCamera.ViewportSize
	local anchor = getFovAnchor(vp)

	syncDrawing(fovCircle, {
		Visible = Config.enabled and Config.fovEnabled,
		Position = anchor,
		Radius = Config.fovRadius,
		NumSides = Config.fovSides,
	})

	if Config.enabled and Config.prediction and isFiniteVec3(lockedPos) then
		local pSp, pVis = toViewport(lockedPos)
		local vis = pVis and pSp.Z > 0
		syncDrawing(predDot, {
			Visible = vis,
			Position = vis and Vector2.new(pSp.X, pSp.Y) or nil,
		})
	else
		syncDrawing(predDot, { Visible = false })
	end

	if not Config.enabled or not Config.tracersEnabled then
		clearTracers()
		return
	end

	local origin = getTracerOrigin(vp)
	local active = {}

	for _, plr in ipairs(Players:GetPlayers()) do
		local t = getPlayerTarget(plr)
		if not t then continue end

		local sp, onScreen = toViewport(t.part.Position)
		if not onScreen or sp.Z <= 0 then continue end

		local screenPt = Vector2.new(sp.X, sp.Y)
		if Config.tracersFovOnly and (screenPt - anchor).Magnitude > Config.fovRadius then
			continue
		end

		active[plr] = true
		local line = tracerLines[plr]
		if not line then
			line = makeDrawing("Line", { Visible = false })
			tracerLines[plr] = line
		end

		local isLocked = (lockedPlayer == plr)
		syncDrawing(line, {
			Visible = true,
			From = origin,
			To = screenPt,
			Thickness = isLocked and math.max(Config.tracerThickness, 2.2) or Config.tracerThickness,
			Transparency = 1 - Config.tracerTransparency,
			Color = isLocked and Color3.fromRGB(255, 65, 65) or Color3.fromRGB(255, 255, 255),
		})
	end

	for plr, line in pairs(tracerLines) do
		if not active[plr] then
			removeDrawing(line)
			tracerLines[plr] = nil
		end
	end
end

-- -------------------------------------------------------------------------
-- Loops & Cleanup
-- -------------------------------------------------------------------------
trackConn(RunService.Heartbeat, function()
	if alive then pcall(stepTarget) end
end)

trackConn(RunService.RenderStepped, function()
	if alive then pcall(stepVisuals) end
end)

task.spawn(function()
	while alive do
		refreshSelf()
		task.wait(0.5)
	end
end)

local controller = {
	uid = uid,
	close = function()
		if not alive then return end
		alive = false
		clearLock()
		clearTracers()
		removeDrawing(fovCircle)
		removeDrawing(predDot)
		for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
		table.clear(connections)
		pcall(function() gui:Destroy() end)
		shared.plrAimOnly = nil
	end,
}
shared.plrAimOnly = controller

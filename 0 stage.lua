-- 0 stage: M1 block, side dash M1, consecutive block and shove M1.

-- Put a previous run away before anything else.
if shared.ZeroStage then
	pcall(shared.ZeroStage.detach)
end

-- Services.
local playersService = game:GetService("Players")
local runService = game:GetService("RunService")
local userInputService = game:GetService("UserInputService")
local statsService = game:GetService("Stats")
local httpService = game:GetService("HttpService")
local coreGui = game:GetService("CoreGui")

-- Constants.
local BLOCK_KEY = Enum.KeyCode.F
local M1_MAX_LENGTH = 1.0
local BLOCK_TAIL = 0.15
local LOOSE_COS = 0.15
local CONFIG_FOLDER = "0 stage"
local CONFIG_FILE = CONFIG_FOLDER .. "/config.json"
local OLD_CONFIG_FILE = "Rewrite/config.json"

local DASH_TYPES = {
	["10480793962"] = "SIDE",
	["10480796021"] = "SIDE",
	["10491993682"] = "BACK",
	["10479335397"] = "FRONT",
}

local UPPERCUT_IDS = {
	["10503381238"] = true,
	["13379003796"] = true,
}

-- Seed ids are unverified, the Learn buttons store the real ones.
local SEED_IDS = {
	consec = { ["10466974800"] = true },
	shove = { ["10471336737"] = true },
}

local ACTION_PRIORITIES = {
	[Enum.AnimationPriority.Action] = true,
	[Enum.AnimationPriority.Action2] = true,
	[Enum.AnimationPriority.Action3] = true,
	[Enum.AnimationPriority.Action4] = true,
}

local DEFAULTS = {
	autoBlock = true,
	blockRange = 14,
	blockAim = 50,
	learnedM1Only = false,
	sideM1 = true,
	closeMode = true,
	closeRange = 15,
	closeDelay = 0,
	farMode = true,
	farRange = 40,
	farDelay = 100,
	consecBlock = true,
	consecRange = 20,
	shoveM1 = true,
	shoveRange = 12,
	logging = true,
}

local COLORS = {
	window = Color3.fromRGB(18, 18, 20),
	sidebar = Color3.fromRGB(22, 22, 24),
	panel = Color3.fromRGB(24, 24, 26),
	field = Color3.fromRGB(32, 32, 35),
	tab = Color3.fromRGB(40, 40, 44),
	border = Color3.fromRGB(46, 46, 50),
	borderStrong = Color3.fromRGB(92, 92, 98),
	accent = Color3.fromRGB(150, 96, 118),
	accentDim = Color3.fromRGB(96, 60, 76),
	text = Color3.fromRGB(235, 235, 238),
	dim = Color3.fromRGB(150, 150, 156),
	good = Color3.fromRGB(90, 200, 120),
	bad = Color3.fromRGB(220, 70, 70),
}

-- State.
local localPlayer = playersService.LocalPlayer
local ZeroStage = {}
local connections = {}
local Settings = {}
local Learned = { m1 = {}, consec = {}, shove = {} }
local Config = {}
local Input = { lastM1 = 0 }
local Block = { down = false, untilAt = 0, pausedUntil = 0 }
local Enemies = { map = {} }
local Threats = { active = {}, seen = setmetatable({}, { __mode = "k" }), pollAt = 0 }
local Learn = { mode = nil }
local Gui = {}
local remoteCache = nil
local pingAverage = 60
local pingAt = 0

for key, value in pairs(DEFAULTS) do
	Settings[key] = value
end

---Print a debug line when logging is on.
---@param text string
local function log(text)
	if Settings.logging then
		print("[0 stage] " .. text)
	end
end

---Connect a signal and keep the connection for detach.
---@param signal RBXScriptSignal
---@param callback function
---@return RBXScriptConnection
local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

---Seconds the server is ahead of what we see, used to stretch block holds.
---@return number
local function pingLead()
	return math.clamp(pingAverage / 2000, 0, 0.2)
end

---Our root and humanoid while we are alive.
---@return BasePart?, Humanoid?
local function getMe()
	local character = localPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if humanoid and root and humanoid.Health > 0 then
		return root, humanoid
	end

	return nil, nil
end

---The Communicate remote under our character.
---@return RemoteEvent?
local function getRemote()
	local character = localPlayer.Character
	if remoteCache and remoteCache.Parent and character and remoteCache:IsDescendantOf(character) then
		return remoteCache
	end

	remoteCache = nil
	local found = character and character:FindFirstChild("Communicate", true)
	if found and found:IsA("RemoteEvent") then
		remoteCache = found
	end

	return remoteCache
end

---Numeric id of a track's animation.
---@param track AnimationTrack
---@return string?
local function trackId(track)
	local animation = track.Animation
	return animation and string.match(animation.AnimationId, "%d+") or nil
end

-- Config.

---Read saved settings and learned ids, ignoring anything of the wrong type.
function Config.load()
	if not (isfile and readfile) then
		return
	end

	-- Settings saved under the old name carry over once.
	local path = isfile(CONFIG_FILE) and CONFIG_FILE or (isfile(OLD_CONFIG_FILE) and OLD_CONFIG_FILE or nil)
	if not path then
		return
	end

	local ok, data = pcall(function()
		return httpService:JSONDecode(readfile(path))
	end)
	if not (ok and type(data) == "table") then
		return
	end

	for key, default in pairs(DEFAULTS) do
		if type(data.settings) == "table" and type(data.settings[key]) == type(default) then
			Settings[key] = data.settings[key]
		end
	end

	for kind in pairs(Learned) do
		if type(data.learned) == "table" and type(data.learned[kind]) == "table" then
			Learned[kind] = data.learned[kind]
		end
	end
end

---Write settings and learned ids.
function Config.save()
	if not (writefile and makefolder) then
		return
	end

	pcall(makefolder, CONFIG_FOLDER)
	pcall(function()
		writefile(CONFIG_FILE, httpService:JSONEncode({ settings = Settings, learned = Learned }))
	end)
end

---Save a moment after the last change, so dragging a slider is one write.
function Config.queueSave()
	Config.stamp = os.clock()
	local stamp = Config.stamp
	task.delay(1, function()
		if Config.stamp == stamp then
			Config.save()
		end
	end)
end

-- Block.

---Send the block key down or up.
---@param want boolean
local function sendBlock(want)
	local remote = getRemote()
	if remote then
		remote:FireServer({ Goal = want and "KeyPress" or "KeyRelease", Key = BLOCK_KEY })
	end
end

---Hold block for at least this long; overlapping requests extend it.
---@param duration number
---@return number Deadline of the hold.
function Block.request(duration)
	Block.untilAt = math.max(Block.untilAt, os.clock() + duration)
	Block.update()
	return Block.untilAt
end

---Cut a hold short, only if nothing later extended it.
---@param deadline number?
function Block.cut(deadline)
	if deadline and Block.untilAt == deadline then
		Block.untilAt = 0
		Block.update()
	end
end

---Let go of block for a moment, the hold comes back after the pause if it is still wanted.
---@param seconds number
function Block.pause(seconds)
	Block.pausedUntil = os.clock() + seconds
	Block.update()
end

---Press or release the key so it matches what is wanted right now.
function Block.update()
	local now = os.clock()
	local want = now < Block.untilAt and now >= Block.pausedUntil
	if want ~= Block.down then
		Block.down = want
		sendBlock(want)
	end
end

---Forget every hold and release the key.
function Block.reset()
	Block.untilAt = 0
	Block.pausedUntil = 0
	if Block.down then
		Block.down = false
		sendBlock(false)
	end
end

-- Input.

---Click M1 through the remote.
---@param reason string
---@return boolean
function Input.m1(reason)
	local remote = getRemote()
	if not remote then
		log("M1 failed, no remote (" .. reason .. ")")
		return false
	end

	Input.lastM1 = os.clock()
	remote:FireServer({ Goal = "LeftClick", Mobile = true })
	task.delay(0.06, function()
		local current = getRemote()
		if current then
			current:FireServer({ Goal = "LeftClickRelease", Mobile = true })
		end
	end)

	return true
end

---M1 even while blocking: drop block, swing, and let the hold resume afterwards.
---@param reason string
---@return boolean
function Input.m1Through(reason)
	if os.clock() - Input.lastM1 < 0.15 then
		return false
	end

	if Block.down then
		Block.pause(0.14)
	end

	return Input.m1(reason)
end

-- Geometry.

---Flat distance to us and how directly the enemy points at us, as a dot product.
---@param enemyRoot BasePart
---@param myRoot BasePart
---@return number, number
local function measure(enemyRoot, myRoot)
	local offset = (myRoot.Position - enemyRoot.Position) * Vector3.new(1, 0, 1)
	local distance = offset.Magnitude
	local look = enemyRoot.CFrame.LookVector * Vector3.new(1, 0, 1)
	if distance < 0.1 or look.Magnitude < 0.1 then
		return distance, 1
	end

	return distance, look.Unit:Dot(offset.Unit)
end

---Whether the enemy points at us; point blank counts from any angle.
---@param distance number
---@param dot number
---@param cosLimit number
---@return boolean
local function aimedAt(distance, dot, cosLimit)
	return distance <= 4 or dot >= cosLimit
end

---How fast an enemy closes on us along the flat line between us; negative is moving away.
---@param enemyRoot BasePart
---@param myRoot BasePart
---@return number
local function closingSpeed(enemyRoot, myRoot)
	local offset = (myRoot.Position - enemyRoot.Position) * Vector3.new(1, 0, 1)
	if offset.Magnitude < 0.1 then
		return 0
	end

	local relative = (enemyRoot.AssemblyLinearVelocity - myRoot.AssemblyLinearVelocity) * Vector3.new(1, 0, 1)
	return relative:Dot(offset.Unit)
end

---Whether an enemy's swing is meant for us: nobody else stands closer in front of them.
---@param enemyRoot BasePart
---@param myRoot BasePart
---@param cosLimit number
---@return boolean
local function swingsAtUs(enemyRoot, myRoot, cosLimit)
	local look = enemyRoot.CFrame.LookVector * Vector3.new(1, 0, 1)
	if look.Magnitude < 0.1 then
		return true
	end

	look = look.Unit

	-- Lower is better: close and dead ahead wins.
	local function score(position)
		local offset = (position - enemyRoot.Position) * Vector3.new(1, 0, 1)
		local distance = offset.Magnitude
		if distance < 0.1 then
			return 0
		end

		local dot = look:Dot(offset.Unit)
		if distance > 4 and dot < cosLimit then
			return nil
		end

		return distance * (2 - dot)
	end

	local mine = score(myRoot.Position)
	if not mine then
		return false
	end

	for _, player in ipairs(playersService:GetPlayers()) do
		local character = player.Character
		if player ~= localPlayer and character and character ~= enemyRoot.Parent then
			local root = character:FindFirstChild("HumanoidRootPart")
			local humanoid = character:FindFirstChildOfClass("Humanoid")
			if root and humanoid and humanoid.Health > 0 then
				local other = score(root.Position)
				if other and other < mine * 0.85 then
					return false
				end
			end
		end
	end

	return true
end

---Delay, range and name of the side dash zone a distance falls in.
---@param distance number
---@return number?, number?, string?
local function pickZone(distance)
	if Settings.closeMode and distance <= Settings.closeRange then
		return Settings.closeDelay / 1000, Settings.closeRange, "close"
	end

	if Settings.farMode and distance <= Settings.farRange then
		return Settings.farDelay / 1000, Settings.farRange, "far"
	end

	return nil, nil, nil
end

-- Threats.

---Which kind of move an enemy animation is, or nil when it is none we react to.
---@param track AnimationTrack
---@param id string?
---@return string?
local function classify(track, id)
	if id and DASH_TYPES[id] then
		return DASH_TYPES[id]
	end

	if id and (Learned.consec[id] or SEED_IDS.consec[id]) then
		return "CONSEC"
	end

	if id and (Learned.shove[id] or SEED_IDS.shove[id]) then
		return "SHOVE"
	end

	if id and UPPERCUT_IDS[id] then
		return nil
	end

	if id and Learned.m1[id] then
		return "M1"
	end

	-- Unknown characters: a short one shot action animation is treated as an M1.
	if Settings.learnedM1Only or track.Looped or track.Length <= 0.1 or track.Length > M1_MAX_LENGTH then
		return nil
	end

	return ACTION_PRIORITIES[track.Priority] and "M1" or nil
end

---Start tracking a move an enemy just played.
---@param record table
---@param track AnimationTrack
---@param polled boolean
function Threats.onTrack(record, track, polled)
	local now = os.clock()
	local last = Threats.seen[track]
	if last and (polled or now - last < 0.05) then
		return
	end
	Threats.seen[track] = now

	-- A polled track that is already far into its animation did not just start.
	if polled and track.TimePosition > 0.3 then
		return
	end

	local id = trackId(track)
	local kind = classify(track, id)
	if not kind or kind == "BACK" or kind == "FRONT" then
		return
	end

	-- Their hurt animation right after our own M1 is a reaction, not a swing.
	if kind == "M1" and now - record.lastHurt < 0.3 and now - Input.lastM1 < 1 then
		return
	end

	local myRoot = getMe()
	if not myRoot then
		return
	end

	-- Two tracks of one swing start together; the first one is enough.
	for _, other in ipairs(Threats.active) do
		if other.record == record and other.kind == kind and now - other.startedAt < 0.08 then
			return
		end
	end

	local entry = {
		kind = kind,
		record = record,
		track = track,
		startedAt = now,
		length = track.Length > 0 and track.Length or 0.5,
		t0 = track.TimePosition,
		fired = false,
		known = id ~= nil and Learned.m1[id] ~= nil,
	}

	if kind == "SIDE" then
		local distance = measure(record.root, myRoot)
		local delay, range, name = pickZone(distance)
		if not (Settings.sideM1 and delay) then
			return
		end

		entry.delay, entry.zoneRange, entry.zoneName = delay, range, name
	end

	-- Judge it right away, so a move that qualifies is answered on this very frame.
	if not Threats.evaluate(entry, now, myRoot) then
		table.insert(Threats.active, entry)
	end
end

---Fire the answer to one move once it qualifies.
---@param entry table
---@param now number
---@param myRoot BasePart
---@return boolean True when the entry is finished.
function Threats.evaluate(entry, now, myRoot)
	local kind = entry.kind
	local distance, dot = measure(entry.record.root, myRoot)
	local elapsed = now - entry.startedAt
	local name = entry.record.character.Name

	if kind == "CONSEC" then
		if entry.fired then
			-- The hold ends with the move, or early when it is cancelled.
			if not entry.track.IsPlaying or elapsed > entry.length + 0.4 then
				Block.cut(entry.blockEnd)
				return true
			end

			return false
		end

		if not Settings.consecBlock or elapsed > 0.5 then
			return true
		end

		if distance <= Settings.consecRange and aimedAt(distance, dot, LOOSE_COS) then
			local remaining = math.clamp(entry.length - (elapsed + entry.t0), 0.4, 3)
			entry.blockEnd = Block.request(remaining + BLOCK_TAIL + pingLead())
			entry.fired = true
			log(string.format("%s consecutive punches: block held %.2fs, d=%.1f", name, remaining, distance))
		end

		return false
	end

	if kind == "M1" then
		if not Settings.autoBlock or elapsed > 0.35 then
			return true
		end

		-- They got hurt as this swing started and we just swung: it is their reaction.
		if now - entry.record.lastHurt < 0.25 and now - Input.lastM1 < 1 then
			return true
		end

		-- A move we only guessed is an M1 has to be tighter: close and squarely at us.
		local range = entry.known and Settings.blockRange or math.min(Settings.blockRange, 11)
		local angle = entry.known and Settings.blockAim or math.min(Settings.blockAim, 35)
		local cosLimit = math.cos(math.rad(angle))

		-- Only a swing at us counts: pointed our way, meant for us rather than someone nearer,
		-- and not a swing from somebody backing off.
		local atUs = distance <= range
			and aimedAt(distance, dot, cosLimit)
			and (distance > 4 or dot > 0)
			and not (distance > 8 and closingSpeed(entry.record.root, myRoot) < -8)
			and swingsAtUs(entry.record.root, myRoot, cosLimit)

		if atUs then
			local remaining = math.clamp(entry.length - (elapsed + entry.t0), 0.3, 1.2)
			Block.request(remaining + BLOCK_TAIL + pingLead())
			log(string.format("%s M1: block held %.2fs, d=%.1f", name, remaining, distance))
			return true
		end

		return false
	end

	if kind == "SHOVE" then
		if not Settings.shoveM1 or elapsed > 0.4 then
			return true
		end

		if distance <= Settings.shoveRange and aimedAt(distance, dot, math.cos(math.rad(Settings.blockAim))) then
			-- A swing a moment ago blocks this one; keep trying until it goes out.
			if Input.m1Through("shove") then
				log(string.format("%s shove: M1 sent, d=%.1f", name, distance))
				return true
			end

			return false
		end

		return false
	end

	if kind == "SIDE" then
		if not Settings.sideM1 or elapsed > math.max(entry.length, 0.4) then
			return true
		end

		-- Coming at us: turned our way, or already closing in on us.
		local comingAtUs = aimedAt(distance, dot, LOOSE_COS) or closingSpeed(entry.record.root, myRoot) > 6

		-- Not close enough yet or not coming at us: keep watching the dash. With a delay of 0
		-- the M1 goes out on the frame the dash qualifies.
		if distance > entry.zoneRange + 4 or not comingAtUs or elapsed < entry.delay then
			return false
		end

		-- A swing a moment ago blocks this one; keep trying until it goes out.
		if Input.m1Through("side dash") then
			log(string.format("%s side dash (%s mode): M1 sent after %.0f ms, d=%.1f", name, entry.zoneName, elapsed * 1000, distance))
			return true
		end

		return false
	end

	return true
end

---Drop everything a finished or abandoned entry was holding.
---@param entry table
function Threats.finish(entry)
	if entry.blockEnd then
		Block.cut(entry.blockEnd)
	end
end

---Judge every pending move.
function Threats.step()
	local now = os.clock()
	local myRoot = getMe()
	for index = #Threats.active, 1, -1 do
		local entry = Threats.active[index]
		local finished = false
		if not myRoot or not entry.record.alive or not entry.record.root.Parent then
			Threats.finish(entry)
			finished = true
		else
			finished = Threats.evaluate(entry, now, myRoot)
		end

		if finished then
			table.remove(Threats.active, index)
		end
	end
end

---Safety net for missed animation events: look at what near enemies are playing.
function Threats.poll()
	local myRoot = getMe()
	if not myRoot then
		return
	end

	for _, record in pairs(Enemies.map) do
		if record.alive and (record.root.Position - myRoot.Position).Magnitude <= 60 then
			for _, track in ipairs(record.animator:GetPlayingAnimationTracks()) do
				Threats.onTrack(record, track, true)
			end
		end
	end
end

-- Enemies.

---Stop watching a character and forget its moves.
---@param character Model
function Enemies.remove(character)
	local record = Enemies.map[character]
	if not record then
		return
	end

	record.alive = false
	for _, connection in ipairs(record.connections) do
		connection:Disconnect()
	end

	Enemies.map[character] = nil
end

---Start watching a character's animations and health.
---@param character Model
function Enemies.watch(character)
	if Enemies.map[character] or character == localPlayer.Character or playersService:GetPlayerFromCharacter(character) == localPlayer then
		return
	end

	task.spawn(function()
		local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
		local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
		local animator = humanoid and (humanoid:FindFirstChildOfClass("Animator") or humanoid:WaitForChild("Animator", 5))
		if not (humanoid and root and animator and character.Parent) or Enemies.map[character] then
			return
		end

		local record = {
			character = character,
			humanoid = humanoid,
			root = root,
			animator = animator,
			health = humanoid.Health,
			lastHurt = 0,
			alive = true,
			connections = {},
		}
		Enemies.map[character] = record

		table.insert(record.connections, animator.AnimationPlayed:Connect(function(track)
			Threats.onTrack(record, track, false)
		end))
		table.insert(record.connections, humanoid.HealthChanged:Connect(function(health)
			if health < record.health then
				record.lastHurt = os.clock()
			end

			record.health = health
		end))
		table.insert(record.connections, character.AncestryChanged:Connect(function()
			if not character:IsDescendantOf(workspace) then
				Enemies.remove(character)
			end
		end))
	end)
end

---Watch players' characters and the Live folder.
function Enemies.start()
	local function watchPlayer(player)
		if player == localPlayer then
			return
		end

		connect(player.CharacterAdded, Enemies.watch)
		if player.Character then
			Enemies.watch(player.Character)
		end
	end

	for _, player in ipairs(playersService:GetPlayers()) do
		watchPlayer(player)
	end

	connect(playersService.PlayerAdded, watchPlayer)

	local function watchLive(folder)
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") then
				Enemies.watch(child)
			end
		end

		connect(folder.ChildAdded, function(child)
			if child:IsA("Model") then
				Enemies.watch(child)
			end
		end)
	end

	local live = workspace:FindFirstChild("Live")
	if live then
		watchLive(live)
	else
		connect(workspace.ChildAdded, function(child)
			if child.Name == "Live" then
				watchLive(child)
			end
		end)
	end
end

-- Learn.

---Save an animation of ours as one kind of move; M1 stays on until it is pressed again.
---@param track AnimationTrack
function Learn.onTrack(track)
	local mode = Learn.mode
	if not mode or track.Looped or track.Length <= 0.1 or not ACTION_PRIORITIES[track.Priority] then
		return
	end

	local id = trackId(track)
	if not id or DASH_TYPES[id] then
		return
	end

	for kind, ids in pairs(Learned) do
		ids[id] = nil
	end

	Learned[mode][id] = true
	Config.save()
	Gui.setStatus(string.format("Learned %s: %s", mode, id))
	log(string.format("learned %s id %s", mode, id))

	if mode ~= "m1" then
		Learn.mode = nil
		Gui.refreshLearn()
	end
end

---Follow our own animator, again after every respawn.
function Learn.bind()
	local function bindCharacter(character)
		Block.reset()
		task.spawn(function()
			local humanoid = character:WaitForChild("Humanoid", 10)
			local animator = humanoid and (humanoid:FindFirstChildOfClass("Animator") or humanoid:WaitForChild("Animator", 10))
			if animator then
				connect(animator.AnimationPlayed, Learn.onTrack)
			end
		end)
	end

	connect(localPlayer.CharacterAdded, bindCharacter)
	if localPlayer.Character then
		bindCharacter(localPlayer.Character)
	end
end

-- Gui.

---Next layout slot inside a container, so rows keep the order they were built in.
---@param parent Instance
---@return number
function Gui.nextOrder(parent)
	Gui.orders = Gui.orders or setmetatable({}, { __mode = "k" })
	local order = (Gui.orders[parent] or 0) + 1
	Gui.orders[parent] = order
	return order
end

---Create an instance with its properties set before it is parented.
---@param className string
---@param properties table
---@param parent Instance
---@return Instance
local function create(className, properties, parent)
	local instance = Instance.new(className)
	for key, value in pairs(properties) do
		instance[key] = value
	end

	instance.Parent = parent
	return instance
end

---One pixel outline around a frame.
---@param instance Instance
---@param color Color3?
local function outline(instance, color)
	create("UIStroke", {
		Color = color or COLORS.border,
		Thickness = 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, instance)
end

---Round the corners of a frame.
---@param instance Instance
---@param radius number
local function corner(instance, radius)
	create("UICorner", { CornerRadius = UDim.new(0, radius) }, instance)
end

---Whether an input is a click or a touch.
---@param input InputObject
---@return boolean
local function isPointer(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

---Text in the menu's one font.
---@param parent Instance
---@param properties table
---@return TextLabel
local function label(parent, properties)
	if properties.BackgroundTransparency == nil then
		properties.BackgroundTransparency = 1
	end

	properties.Font = properties.Font or Enum.Font.Gotham
	properties.TextSize = properties.TextSize or 12
	properties.TextColor3 = properties.TextColor3 or COLORS.text
	return create("TextLabel", properties, parent)
end

---Rounded card with its title at the top; returns the frame rows go into.
---@param page Instance
---@param title string
---@return Frame
function Gui.group(page, title)
	local box = create("Frame", {
		LayoutOrder = Gui.nextOrder(page),
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = COLORS.panel,
		BorderSizePixel = 0,
	}, page)
	corner(box, 6)
	outline(box)

	local inner = create("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, box)
	create("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, inner)
	create("UIPadding", {
		PaddingTop = UDim.new(0, 10),
		PaddingBottom = UDim.new(0, 10),
		PaddingLeft = UDim.new(0, 12),
		PaddingRight = UDim.new(0, 12),
	}, inner)

	label(inner, {
		LayoutOrder = Gui.nextOrder(inner),
		Size = UDim2.new(1, 0, 0, 16),
		Text = title,
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamMedium,
		TextSize = 12,
	})

	return inner
end

---Checkbox bound to a setting.
---@param parent Instance
---@param text string
---@param key string
function Gui.toggle(parent, text, key)
	local row = create("TextButton", {
		LayoutOrder = Gui.nextOrder(parent),
		Size = UDim2.new(1, 0, 0, 24),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
	}, parent)

	local box = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		Size = UDim2.fromOffset(16, 16),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, row)
	corner(box, 3)
	outline(box, COLORS.borderStrong)

	local mark = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(8, 8),
		BackgroundColor3 = COLORS.accent,
		BorderSizePixel = 0,
	}, box)
	corner(mark, 2)

	label(row, {
		Position = UDim2.fromOffset(26, 0),
		Size = UDim2.new(1, -26, 1, 0),
		Text = text,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	local function refresh()
		mark.Visible = Settings[key] == true
	end

	connect(row.Activated, function()
		Settings[key] = not Settings[key]
		refresh()
		Config.queueSave()
	end)

	refresh()
end

---Bar slider bound to a setting, the value is written inside the bar.
---@param parent Instance
---@param text string
---@param key string
---@param minimum number
---@param maximum number
---@param step number
---@param suffix string
---@param scroller ScrollingFrame Page that must stop scrolling while a slider is dragged.
function Gui.slider(parent, text, key, minimum, maximum, step, suffix, scroller)
	local row = create("Frame", {
		LayoutOrder = Gui.nextOrder(parent),
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundTransparency = 1,
	}, parent)

	label(row, {
		Size = UDim2.new(1, 0, 0, 16),
		Text = text,
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	local bar = create("Frame", {
		Position = UDim2.fromOffset(0, 18),
		Size = UDim2.new(1, 0, 0, 18),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, row)
	corner(bar, 4)
	outline(bar)

	local fill = create("Frame", { BackgroundColor3 = COLORS.accentDim, BorderSizePixel = 0 }, bar)
	corner(fill, 4)
	local value = label(bar, { Size = UDim2.new(1, 0, 1, 0), ZIndex = 2 })

	local function refresh()
		local alpha = (Settings[key] - minimum) / (maximum - minimum)
		fill.Size = UDim2.new(alpha, 0, 1, 0)
		value.Text = tostring(Settings[key]) .. suffix
	end

	local function setFromInput(input)
		local alpha = math.clamp((input.Position.X - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
		local raw = minimum + (maximum - minimum) * alpha
		Settings[key] = math.clamp(math.floor(raw / step + 0.5) * step, minimum, maximum)
		refresh()
		Config.queueSave()
	end

	local dragging = false
	connect(bar.InputBegan, function(input)
		if isPointer(input) then
			dragging = true
			scroller.ScrollingEnabled = false
			setFromInput(input)
		end
	end)

	connect(userInputService.InputChanged, function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			setFromInput(input)
		end
	end)

	connect(userInputService.InputEnded, function(input)
		if dragging and isPointer(input) then
			dragging = false
			scroller.ScrollingEnabled = true
		end
	end)

	refresh()
end

---Flat button.
---@param parent Instance
---@param text string
---@param callback function
---@return TextButton
function Gui.button(parent, text, callback)
	local button = create("TextButton", {
		LayoutOrder = Gui.nextOrder(parent),
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundColor3 = COLORS.accent,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 12,
		AutoButtonColor = false,
	}, parent)
	corner(button, 4)
	connect(button.Activated, callback)
	return button
end

---Show a line in the Learn group.
---@param text string
function Gui.setStatus(text)
	if Gui.status then
		Gui.status.Text = text
	end
end

---Show which learn mode is armed.
function Gui.refreshLearn()
	for mode, button in pairs(Gui.learnButtons or {}) do
		button.BackgroundColor3 = Learn.mode == mode and COLORS.accentDim or COLORS.accent
	end
end

---Build the window: a title bar, a tab list on the left and one scrolling page per tab.
function Gui.build()
	local parent = (gethui and gethui()) or coreGui
	local screen = create("ScreenGui", { Name = "0 stage", ResetOnSpawn = false, DisplayOrder = 50 }, parent)
	Gui.screen = screen

	local window = create("Frame", {
		Position = UDim2.new(0, 60, 0, 36),
		Size = UDim2.fromOffset(470, 310),
		BackgroundColor3 = COLORS.window,
		BorderSizePixel = 0,
	}, screen)
	corner(window, 8)
	outline(window)

	local sidebar = create("Frame", {
		Size = UDim2.new(0, 112, 1, 0),
		BackgroundColor3 = COLORS.sidebar,
		BorderSizePixel = 0,
	}, window)
	corner(sidebar, 8)
	create("Frame", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 0),
		Size = UDim2.new(0, 1, 1, 0),
		BackgroundColor3 = COLORS.border,
		BorderSizePixel = 0,
	}, sidebar)

	-- The title block is the drag handle.
	local title = label(sidebar, {
		Position = UDim2.fromOffset(12, 10),
		Size = UDim2.new(1, -40, 0, 24),
		Text = "0 stage",
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamBold,
		TextSize = 18,
	})
	label(sidebar, {
		Position = UDim2.fromOffset(12, 34),
		Size = UDim2.new(1, -20, 0, 12),
		Text = "M1 TOOLS",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = 9,
	})

	local close = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -6, 0, 8),
		Size = UDim2.fromOffset(22, 22),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
		Text = "-",
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
	}, sidebar)
	corner(close, 4)

	local function header(text, y)
		label(sidebar, {
			Position = UDim2.fromOffset(12, y),
			Size = UDim2.new(1, -20, 0, 14),
			Text = text,
			TextColor3 = COLORS.dim,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextSize = 11,
		})
	end

	header("Features", 62)
	header("Utility", 126)

	local pages, tabs = {}, {}
	local function select(name)
		for pageName, page in pairs(pages) do
			local active = pageName == name
			page.Visible = active
			tabs[pageName].button.TextColor3 = active and COLORS.text or COLORS.dim
			tabs[pageName].button.BackgroundTransparency = active and 0 or 1
			tabs[pageName].bar.Visible = active
		end
	end

	local function addPage(name, y)
		local page = create("ScrollingFrame", {
			Position = UDim2.fromOffset(122, 10),
			Size = UDim2.new(1, -132, 1, -20),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = COLORS.dim,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			Visible = false,
		}, window)
		create("UIListLayout", { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder }, page)
		create("UIPadding", { PaddingTop = UDim.new(0, 2), PaddingRight = UDim.new(0, 6), PaddingBottom = UDim.new(0, 8) }, page)
		pages[name] = page

		local button = create("TextButton", {
			Position = UDim2.fromOffset(8, y),
			Size = UDim2.new(1, -16, 0, 30),
			BackgroundColor3 = COLORS.tab,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Text = name,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = COLORS.dim,
			Font = Enum.Font.GothamMedium,
			TextSize = 13,
			AutoButtonColor = false,
		}, sidebar)
		corner(button, 6)
		create("UIPadding", { PaddingLeft = UDim.new(0, 14) }, button)

		local bar = create("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, -10, 0.5, 0),
			Size = UDim2.fromOffset(2, 16),
			BackgroundColor3 = COLORS.accent,
			BorderSizePixel = 0,
			Visible = false,
		}, button)
		tabs[name] = { button = button, bar = bar }
		connect(button.Activated, function()
			select(name)
		end)

		return page
	end

	-- Combat: every feature lives here.
	local combat = addPage("Combat", 80)

	local block = Gui.group(combat, "M1 Block")
	Gui.toggle(block, "Auto block", "autoBlock")
	Gui.slider(block, "Block range", "blockRange", 0, 40, 1, " studs", combat)
	Gui.slider(block, "Aim angle", "blockAim", 20, 90, 5, " deg", combat)
	Gui.toggle(block, "Learned M1s only", "learnedM1Only")

	local side = Gui.group(combat, "Side Dash M1")
	Gui.toggle(side, "Side dash M1", "sideM1")
	Gui.toggle(side, "Close mode", "closeMode")
	Gui.slider(side, "Close range", "closeRange", 0, 40, 1, " studs", combat)
	Gui.slider(side, "Close delay", "closeDelay", 0, 550, 10, " ms", combat)
	Gui.toggle(side, "Far mode", "farMode")
	Gui.slider(side, "Far range", "farRange", 0, 40, 1, " studs", combat)
	Gui.slider(side, "Far delay", "farDelay", 0, 500, 10, " ms", combat)

	local consec = Gui.group(combat, "Consecutive Block")
	Gui.toggle(consec, "Consecutive block", "consecBlock")
	Gui.slider(consec, "Range", "consecRange", 0, 40, 1, " studs", combat)

	local shove = Gui.group(combat, "Shove M1")
	Gui.toggle(shove, "Shove M1", "shoveM1")
	Gui.slider(shove, "Range", "shoveRange", 0, 40, 1, " studs", combat)

	-- Misc: learning moves, logging and unloading.
	local misc = addPage("Misc", 144)

	local learn = Gui.group(misc, "Learn")
	Gui.learnButtons = {}
	local labels = { m1 = "Learn M1 (again to stop)", consec = "Learn consecutive", shove = "Learn shove" }
	for _, mode in ipairs({ "m1", "consec", "shove" }) do
		Gui.learnButtons[mode] = Gui.button(learn, labels[mode], function()
			Learn.mode = Learn.mode ~= mode and mode or nil
			Gui.setStatus(Learn.mode and ("use your " .. mode .. " now") or "")
			Gui.refreshLearn()
		end)
	end

	Gui.button(learn, "Clear learned", function()
		for _, ids in pairs(Learned) do
			table.clear(ids)
		end

		Config.save()
		Gui.setStatus("cleared")
	end)

	Gui.status = label(learn, {
		LayoutOrder = Gui.nextOrder(learn),
		Size = UDim2.new(1, 0, 0, 16),
		Text = "",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	local other = Gui.group(misc, "Other")
	Gui.toggle(other, "Debug log", "logging")
	Gui.button(other, "Unload", function()
		ZeroStage.detach()
	end)

	select("Combat")

	-- Status chip at the bottom of the sidebar.
	local chip = create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 8, 1, -8),
		Size = UDim2.new(1, -16, 0, 36),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, sidebar)
	corner(chip, 6)
	outline(chip)
	local dot = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 8, 0.5, 0),
		Size = UDim2.fromOffset(8, 8),
		BackgroundColor3 = COLORS.bad,
		BorderSizePixel = 0,
	}, chip)
	corner(dot, 4)
	local chipTitle = label(chip, {
		Position = UDim2.fromOffset(22, 4),
		Size = UDim2.new(1, -26, 0, 14),
		Text = "Auto block",
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamMedium,
		TextSize = 11,
	})
	local chipSub = label(chip, {
		Position = UDim2.fromOffset(22, 18),
		Size = UDim2.new(1, -26, 0, 12),
		Text = "off",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = 10,
	})

	local nextChip = 0
	connect(runService.Heartbeat, function()
		local now = os.clock()
		if now < nextChip then
			return
		end

		nextChip = now + 0.5
		dot.BackgroundColor3 = Settings.autoBlock and COLORS.good or COLORS.bad
		chipSub.Text = Settings.autoBlock and "on" or "off"
	end)

	-- Collapsed, the menu leaves a small square to bring it back.
	local opener = create("TextButton", {
		Position = UDim2.new(0, 12, 0.5, -18),
		Size = UDim2.fromOffset(36, 36),
		BackgroundColor3 = COLORS.window,
		BorderSizePixel = 0,
		Text = "0",
		TextColor3 = COLORS.accent,
		Font = Enum.Font.GothamBold,
		TextSize = 16,
		Visible = false,
	}, screen)
	corner(opener, 8)
	outline(opener, COLORS.accent)

	connect(close.Activated, function()
		window.Visible = false
		opener.Visible = true
	end)
	connect(opener.Activated, function()
		window.Visible = true
		opener.Visible = false
	end)

	-- Drag the window by its title.
	local dragging, dragStart, startPosition = false, nil, nil
	connect(title.InputBegan, function(input)
		if isPointer(input) then
			dragging, dragStart, startPosition = true, input.Position, window.Position
		end
	end)
	connect(userInputService.InputChanged, function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local delta = input.Position - dragStart
			window.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + delta.X, startPosition.Y.Scale, startPosition.Y.Offset + delta.Y)
		end
	end)
	connect(userInputService.InputEnded, function(input)
		if isPointer(input) then
			dragging = false
		end
	end)
end

-- Main loop.

---Everything that runs every frame, in order.
---@param _ number
local function onHeartbeat(_)
	local now = os.clock()

	if now - pingAt > 0.5 then
		pingAt = now
		local ok, value = pcall(function()
			return statsService.Network.ServerStatsItem["Data Ping"]:GetValue()
		end)
		if ok and value then
			pingAverage = pingAverage * 0.7 + value * 0.3
		end
	end

	if now - Threats.pollAt >= 0.05 then
		Threats.pollAt = now
		Threats.poll()
	end

	Threats.step()
	Block.update()
end

---Unload everything and release block.
function ZeroStage.detach()
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)

	for character in pairs(Enemies.map) do
		Enemies.remove(character)
	end

	Block.reset()
	Config.save()
	if Gui.screen then
		Gui.screen:Destroy()
	end

	if shared.ZeroStage == ZeroStage then
		shared.ZeroStage = nil
	end
end

---Start everything.
local function initializeScript()
	Config.load()
	Gui.build()
	Enemies.start()
	Learn.bind()
	connect(runService.Heartbeat, onHeartbeat)
	connect(localPlayer.CharacterRemoving, function()
		Block.reset()
		table.clear(Threats.active)
	end)
	shared.ZeroStage = ZeroStage
	log("loaded")
end

---@param error string
local function onInitializeError(error)
	warn("[0 stage] failed to initialize")
	warn(error)
	warn(debug.traceback())
	ZeroStage.detach()
end

xpcall(initializeScript, onInitializeError)

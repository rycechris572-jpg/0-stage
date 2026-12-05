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
local tweenService = game:GetService("TweenService")

-- Constants.
local BLOCK_KEY = Enum.KeyCode.F
local M1_MAX_LENGTH = 1.0
local BLOCK_TAIL = 0.15
local LOOSE_COS = 0.15
-- A side dash shows as a speed burst: this fast, sideways to where they face, after standing or walking.
local SIDE_BURST_SPEED = 38
local SIDE_SLOW_SPEED = 22
local SIDE_SIDEWAYS_DOT = 0.65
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
	sideMotion = true,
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
	friendCheck = true,
	logging = true,
}

local COLORS = {
	window = Color3.fromRGB(6, 6, 7),
	sidebar = Color3.fromRGB(8, 8, 9),
	panel = Color3.fromRGB(9, 9, 11),
	field = Color3.fromRGB(36, 36, 41),
	tab = Color3.fromRGB(26, 26, 30),
	border = Color3.fromRGB(40, 40, 46),
	borderStrong = Color3.fromRGB(66, 66, 74),
	accent = Color3.fromRGB(238, 238, 244),
	accentDim = Color3.fromRGB(110, 110, 120),
	text = Color3.fromRGB(240, 240, 244),
	dim = Color3.fromRGB(132, 132, 142),
	good = Color3.fromRGB(150, 235, 180),
	bad = Color3.fromRGB(235, 84, 96),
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
local Whitelist = { players = {}, friends = {}, rows = {} }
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

	if type(data.whitelist) == "table" then
		for id, on in pairs(data.whitelist) do
			if on == true then
				Whitelist.players[tostring(id)] = true
			end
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
		writefile(CONFIG_FILE, httpService:JSONEncode({ settings = Settings, learned = Learned, whitelist = Whitelist.players }))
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

-- Whitelist.

---Whether the script leaves this character alone: a whitelisted player, or a friend with the check on.
---@param character Model
---@return boolean
function Whitelist.ignores(character)
	local player = playersService:GetPlayerFromCharacter(character)
	if not player then
		return false
	end

	if Whitelist.players[tostring(player.UserId)] then
		return true
	end

	return Settings.friendCheck and Whitelist.friends[player.UserId] == true
end

---Work out whether a player is our friend; the answer is cached and a failed lookup is retried.
---@param player Player
function Whitelist.checkFriend(player)
	if player == localPlayer or Whitelist.friends[player.UserId] ~= nil then
		return
	end

	task.spawn(function()
		for _ = 1, 4 do
			local ok, result = pcall(localPlayer.IsFriendsWith, localPlayer, player.UserId)
			if ok then
				Whitelist.friends[player.UserId] = result == true
				if Whitelist.changed then
					Whitelist.changed()
				end

				return
			end

			task.wait(3)
			if not player.Parent then
				return
			end
		end
	end)
end

---Look up everyone's friend status now and for players who join later.
function Whitelist.start()
	for _, player in ipairs(playersService:GetPlayers()) do
		Whitelist.checkFriend(player)
	end

	connect(playersService.PlayerAdded, Whitelist.checkFriend)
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

---Start answering a side dash. It comes from the animation or from the speed burst, whichever is first.
---@param record table
---@param myRoot BasePart
---@param now number
---@param track AnimationTrack? Nil when the movement detector saw it first.
function Threats.startSide(record, myRoot, now, track)
	-- The second signal of the same dash must not send a second M1.
	if now - (record.lastSide or 0) < 0.6 then
		return
	end

	local distance = measure(record.root, myRoot)
	local delay, range, name = pickZone(distance)
	if not (Settings.sideM1 and delay) then
		return
	end

	record.lastSide = now
	local entry = {
		kind = "SIDE",
		record = record,
		track = track,
		startedAt = now,
		length = track and track.Length > 0 and track.Length or 0.5,
		t0 = track and track.TimePosition or 0,
		fired = false,
		delay = delay,
		zoneRange = range,
		zoneName = name,
		-- They were facing us just before the dash, so it was thrown at us even if they turn mid dash.
		aimed = record.aimedAt ~= nil and now - record.aimedAt <= 0.6,
		source = track and "animation" or "movement",
	}

	-- Judge it right away, so a dash that qualifies is answered on this very frame.
	if not Threats.evaluate(entry, now, myRoot) then
		table.insert(Threats.active, entry)
	end
end

---Watch every near enemy's speed and aim each frame: remember who faced us, and catch a side dash
---from its speed burst without waiting for its animation to arrive.
---@param now number
function Threats.motion(now)
	local myRoot = getMe()
	if not myRoot then
		return
	end

	local reach = math.max(Settings.farRange, Settings.closeRange) + 10
	for _, record in pairs(Enemies.map) do
		if record.alive and record.root.Parent then
			local root = record.root
			local distance, dot = measure(root, myRoot)
			if distance <= reach then
				if aimedAt(distance, dot, 0.5) then
					record.aimedAt = now
				end

				local velocity = root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
				local speed = velocity.Magnitude
				if speed < SIDE_SLOW_SPEED then
					record.slowAt = now
				elseif Settings.sideMotion and Settings.sideM1 and speed >= SIDE_BURST_SPEED and now - (record.slowAt or 0) < 0.25 then
					local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
					local sideways = look.Magnitude > 0.1 and math.abs(look.Unit:Dot(velocity.Unit)) < SIDE_SIDEWAYS_DOT
					local grounded = record.humanoid.FloorMaterial ~= Enum.Material.Air

					-- A hit sends people flying too, that is not a dash.
					if sideways and grounded and now - record.lastHurt > 0.5 and not Whitelist.ignores(record.character) then
						Threats.startSide(record, myRoot, now, nil)
					end
				end
			end
		end
	end
end

---Start tracking a move an enemy just played.
---@param record table
---@param track AnimationTrack
---@param polled boolean
function Threats.onTrack(record, track, polled)
	if Whitelist.ignores(record.character) then
		return
	end

	local now = os.clock()
	local last = Threats.seen[track]
	if last and (polled or now - last < 0.05) then
		-- A polled track that just restarted is a new play whose event was missed.
		if not (polled and track.TimePosition < 0.12 and now - last > 0.3) then
			return
		end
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

	-- A side dash has its own start, shared with the movement detector so one dash is answered once.
	if kind == "SIDE" then
		Threats.startSide(record, myRoot, now, track)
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
	-- Whitelisted mid move: forget it and let go of any block it was holding.
	if Whitelist.ignores(entry.record.character) then
		Threats.finish(entry)
		return true
	end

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

		-- A dash that closes in switches to the nearer zone, so it gets that zone's delay.
		local zoneDelay, zoneRange, zoneName = pickZone(distance)
		if zoneDelay and zoneDelay < entry.delay then
			entry.delay, entry.zoneRange, entry.zoneName = zoneDelay, zoneRange, zoneName
		end

		-- Close up a side dash is answered at once whichever way they face, since it is
		-- already on top of us. Further out it has to be turned our way or closing in.
		local comingAtUs = entry.zoneName == "close" or entry.aimed or aimedAt(distance, dot, LOOSE_COS) or closingSpeed(entry.record.root, myRoot) > 6

		-- Not close enough yet or not coming at us: keep watching the dash. With a delay of 0
		-- the M1 goes out on the frame the dash qualifies.
		if distance > entry.zoneRange + 4 or not comingAtUs or elapsed < entry.delay then
			return false
		end

		-- A swing a moment ago blocks this one; keep trying until it goes out.
		if Input.m1Through("side dash") then
			log(string.format("%s side dash (%s mode, seen by %s): M1 sent after %.0f ms, d=%.1f", name, entry.zoneName, entry.source or "animation", elapsed * 1000, distance))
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

local FAST = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local SMOOTH = TweenInfo.new(0.2, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local TOPBAR_HEIGHT = 44
local SIDEBAR_WIDE = 150
local SIDEBAR_NARROW = 52

-- Every feature panel, kept so the search box can filter them.
Gui.panels = {}
Gui.query = ""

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

---Animate properties of an instance.
---@param instance Instance
---@param properties table
---@param info TweenInfo?
local function tween(instance, properties, info)
	tweenService:Create(instance, info or FAST, properties):Play()
end

---One pixel outline around a frame.
---@param instance Instance
---@param color Color3?
---@param transparency number?
---@return UIStroke
local function outline(instance, color, transparency)
	return create("UIStroke", {
		Color = color or COLORS.border,
		Thickness = 1,
		Transparency = transparency or 0,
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

---Thin separator at the bottom of a row.
---@param row Instance
local function rowLine(row)
	create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundColor3 = COLORS.border,
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
	}, row)
end

---Draw a small tab icon from plain frames. Returns the icon and a function that recolours it.
---@param parent Instance
---@param name string
---@return Frame, function
local function drawIcon(parent, name)
	local icon = create("Frame", { Size = UDim2.fromOffset(18, 18), BackgroundTransparency = 1 }, parent)
	local parts = {}

	local function part(properties, radius)
		properties.BorderSizePixel = 0
		local frame = create("Frame", properties, icon)
		if radius then
			corner(frame, radius)
		end

		table.insert(parts, frame)
		return frame
	end

	if name == "combat" then
		part({ AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 1, 0.5, -1), Size = UDim2.fromOffset(2, 15), Rotation = 45 }, 1)
		part({ AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, -3, 0.5, 3), Size = UDim2.fromOffset(9, 2), Rotation = -45 }, 1)
	elseif name == "learn" then
		local ring = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(15, 15),
			BackgroundTransparency = 1,
		}, icon)
		corner(ring, 8)
		table.insert(parts, create("UIStroke", { Thickness = 2, Color = COLORS.dim }, ring))
		part({ AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(4, 4) }, 2)
	elseif name == "whitelist" then
		part({ AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 1), Size = UDim2.fromOffset(7, 7) }, 4)
		part({ AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -1), Size = UDim2.fromOffset(14, 7) }, 4)
	else
		-- Settings: three sliders.
		local knobs = { 4, 10, 6 }
		for index = 1, 3 do
			local y = 2 + (index - 1) * 6
			part({ Position = UDim2.fromOffset(1, y + 1), Size = UDim2.fromOffset(16, 2) }, 1)
			part({ Position = UDim2.fromOffset(knobs[index], y), Size = UDim2.fromOffset(4, 4) }, 2)
		end
	end

	local function setColor(color)
		for _, instance in ipairs(parts) do
			if instance:IsA("UIStroke") then
				instance.Color = color
			else
				instance.BackgroundColor3 = color
			end
		end
	end

	setColor(COLORS.dim)
	return icon, setColor
end

-- Panels and rows.

---Register a row so the search box can show and hide it.
---@param panel table
---@param row Instance
---@param source TextLabel|TextButton Text the search matches against.
function Gui.registerRow(panel, row, source)
	table.insert(panel.rows, { frame = row, source = source })
	Gui.applySearch()
end

---Forget a row that is about to be destroyed.
---@param panel table
---@param row Instance
function Gui.unregisterRow(panel, row)
	for index, entry in ipairs(panel.rows) do
		if entry.frame == row then
			table.remove(panel.rows, index)
			return
		end
	end
end

---Show only the rows and panels that match the search text; empty text shows everything again.
function Gui.applySearch()
	local query = string.lower(Gui.query or "")
	if query == "" and not Gui.searching then
		return
	end

	Gui.searching = query ~= ""
	local matchedPages = {}
	for _, panel in ipairs(Gui.panels) do
		local titleMatch = query == "" or string.find(string.lower(panel.title), query, 1, true) ~= nil
		local visibleRows = 0
		for _, entry in ipairs(panel.rows) do
			local match = titleMatch or string.find(string.lower(entry.source.Text), query, 1, true) ~= nil
			entry.frame.Visible = match
			if match then
				visibleRows += 1
			end
		end

		local show = titleMatch or visibleRows > 0
		panel.frame.Visible = show
		panel.body.Visible = (query ~= "" and show) or panel.expanded
		if show then
			matchedPages[panel.page] = true
		end
	end

	if Gui.searchResults then
		Gui.searchResults(matchedPages, query)
	end
end

---Compact rounded panel with a title and a fold button; rows go into its body.
---@param page table
---@param title string
---@param column number? 1 for the left column, 2 for the right one.
---@return table
function Gui.panel(page, title, column)
	local holder = column == 2 and page.right or page.left
	local frame = create("Frame", {
		LayoutOrder = Gui.nextOrder(holder),
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = COLORS.panel,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, holder)
	corner(frame, 14)
	outline(frame, COLORS.border)
	create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, frame)

	local header = create("TextButton", {
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
	}, frame)
	label(header, {
		Position = UDim2.fromOffset(14, 0),
		Size = UDim2.new(1, -50, 1, 0),
		Text = string.upper(title),
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
	})
	local chevron = label(header, {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.fromOffset(16, 16),
		Text = "-",
		TextColor3 = COLORS.dim,
		Font = Enum.Font.GothamBold,
		TextSize = 16,
	})

	local body = create("Frame", {
		LayoutOrder = 2,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, frame)
	create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, body)
	create("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingBottom = UDim.new(0, 6) }, body)
	create("Frame", {
		LayoutOrder = 0,
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundColor3 = COLORS.border,
		BorderSizePixel = 0,
	}, body)

	local panel = { frame = frame, body = body, title = title, rows = {}, expanded = true, page = page.name }
	table.insert(Gui.panels, panel)

	connect(header.MouseEnter, function()
		tween(chevron, { TextColor3 = COLORS.text })
	end)
	connect(header.MouseLeave, function()
		tween(chevron, { TextColor3 = COLORS.dim })
	end)
	connect(header.Activated, function()
		panel.expanded = not panel.expanded
		body.Visible = panel.expanded
		chevron.Text = panel.expanded and "-" or "+"
	end)

	return panel
end

---Switch bound to a setting (or to another table); the whole row is the click target.
---@param panel table
---@param text string
---@param key string
---@param store table? Table that holds the value, the settings by default.
---@return TextButton, TextLabel
function Gui.toggle(panel, text, key, store)
	store = store or Settings

	local row = create("TextButton", {
		LayoutOrder = Gui.nextOrder(panel.body),
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
	}, panel.body)
	rowLine(row)

	local nameLabel = label(row, {
		Size = UDim2.new(1, -56, 1, 0),
		Text = text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Font = Enum.Font.FredokaOne,
		TextSize = 14,
	})

	local track = create("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(42, 22),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, row)
	corner(track, 11)
	local trackStroke = outline(track, COLORS.borderStrong)

	local knob = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 3, 0.5, 0),
		Size = UDim2.fromOffset(16, 16),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0,
	}, track)
	corner(knob, 8)

	local function refresh(animate)
		local on = store[key] == true
		local info = animate and SMOOTH or TweenInfo.new(0)
		tween(track, { BackgroundColor3 = on and COLORS.accentDim or COLORS.field }, info)
		tween(trackStroke, { Color = on and COLORS.accentDim or COLORS.borderStrong }, info)
		tween(knob, { Position = UDim2.new(0, on and 23 or 3, 0.5, 0) }, info)
	end

	connect(row.MouseEnter, function()
		tween(row, { BackgroundTransparency = 0.96 })
	end)
	connect(row.MouseLeave, function()
		tween(row, { BackgroundTransparency = 1 })
	end)
	connect(row.Activated, function()
		local value = not store[key]
		store[key] = (store == Settings) and value or (value or nil)
		refresh(true)
		Config.queueSave()
	end)

	refresh(false)
	Gui.registerRow(panel, row, nameLabel)
	return row, nameLabel
end

---Slider bound to a setting: name on the left, value and bar on the right.
---@param panel table
---@param text string
---@param key string
---@param minimum number
---@param maximum number
---@param step number
---@param suffix string
---@param page table Page that must stop scrolling while a slider is dragged.
function Gui.slider(panel, text, key, minimum, maximum, step, suffix, page)
	local row = create("Frame", {
		LayoutOrder = Gui.nextOrder(panel.body),
		Size = UDim2.new(1, 0, 0, 44),
		BackgroundTransparency = 1,
	}, panel.body)
	rowLine(row)

	local nameLabel = label(row, {
		Size = UDim2.new(0.42, 0, 1, 0),
		Text = text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Font = Enum.Font.FredokaOne,
		TextSize = 14,
	})

	local valueLabel = label(row, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 6),
		Size = UDim2.new(0.55, 0, 0, 14),
		TextColor3 = COLORS.text,
		TextXAlignment = Enum.TextXAlignment.Right,
		Font = Enum.Font.GothamBold,
		TextSize = 11,
	})

	local bar = create("Frame", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -7, 0, 28),
		Size = UDim2.new(0.55, -14, 0, 6),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, row)
	corner(bar, 3)

	local fill = create("Frame", { BackgroundColor3 = COLORS.accent, BorderSizePixel = 0 }, bar)
	corner(fill, 3)

	local knob = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(14, 14),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0,
		ZIndex = 2,
	}, bar)
	corner(knob, 7)

	-- A taller invisible target so a thumb can hit the bar.
	local hit = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 18),
		Size = UDim2.new(0.55, 0, 0, 26),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 3,
	}, row)

	local function refresh()
		local alpha = (Settings[key] - minimum) / (maximum - minimum)
		fill.Size = UDim2.new(alpha, 0, 1, 0)
		knob.Position = UDim2.new(alpha, 0, 0.5, 0)
		valueLabel.Text = tostring(Settings[key]) .. suffix
	end

	local function setFromInput(input)
		local alpha = math.clamp((input.Position.X - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
		local raw = minimum + (maximum - minimum) * alpha
		Settings[key] = math.clamp(math.floor(raw / step + 0.5) * step, minimum, maximum)
		refresh()
		Config.queueSave()
	end

	local dragging = false
	connect(hit.InputBegan, function(input)
		if isPointer(input) then
			dragging = true
			page.scroller.ScrollingEnabled = false
			tween(knob, { Size = UDim2.fromOffset(17, 17) })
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
			page.scroller.ScrollingEnabled = true
			tween(knob, { Size = UDim2.fromOffset(14, 14) })
		end
	end)

	refresh()
	Gui.registerRow(panel, row, nameLabel)
end

---Colours of a button style: background, text and hover background.
---@param style string
---@param active boolean
---@return Color3, Color3, Color3
local function buttonColors(style, active)
	if style == "danger" then
		return Color3.fromRGB(58, 28, 34), COLORS.bad, Color3.fromRGB(78, 34, 42)
	end

	if active then
		return COLORS.accentDim, Color3.fromRGB(255, 255, 255), Color3.fromRGB(132, 132, 142)
	end

	-- Light buttons with dark text, like the reference.
	return Color3.fromRGB(224, 224, 230), Color3.fromRGB(14, 14, 16), Color3.fromRGB(246, 246, 250)
end

---Button in one of three styles: primary, ghost or danger.
---@param panel table
---@param text string
---@param callback function
---@param style string?
---@return TextButton
function Gui.button(panel, text, callback, style)
	style = style or "ghost"
	local base, textColor, hover = buttonColors(style, false)

	local row = create("Frame", {
		LayoutOrder = Gui.nextOrder(panel.body),
		Size = UDim2.new(1, 0, 0, 42),
		BackgroundTransparency = 1,
	}, panel.body)

	local button = create("TextButton", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		Size = UDim2.new(1, 0, 0, 30),
		BackgroundColor3 = base,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = textColor,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		AutoButtonColor = false,
	}, row)
	corner(button, 8)
	local stroke = outline(button, base)
	local scale = create("UIScale", {}, button)

	Gui.buttons = Gui.buttons or setmetatable({}, { __mode = "k" })
	Gui.buttons[button] = { style = style, base = base, hover = hover, stroke = stroke }

	connect(button.MouseEnter, function()
		tween(button, { BackgroundColor3 = Gui.buttons[button].hover })
	end)
	connect(button.MouseLeave, function()
		tween(button, { BackgroundColor3 = Gui.buttons[button].base })
		tween(scale, { Scale = 1 })
	end)
	connect(button.MouseButton1Down, function()
		tween(scale, { Scale = 0.97 })
	end)
	connect(button.MouseButton1Up, function()
		tween(scale, { Scale = 1 })
	end)
	connect(button.Activated, callback)

	Gui.registerRow(panel, row, button)
	return button
end

---Switch a button between its idle and active look.
---@param button TextButton
---@param active boolean
function Gui.setButtonActive(button, active)
	local data = Gui.buttons and Gui.buttons[button]
	if not data then
		return
	end

	local base, textColor, hover = buttonColors(data.style, active)
	data.base, data.hover = base, hover
	tween(button, { BackgroundColor3 = base, TextColor3 = textColor })
	tween(data.stroke, { Color = base })
end

---Read only row: a name and a value.
---@param panel table
---@param text string
---@param value string
---@return TextLabel
function Gui.info(panel, text, value)
	local row = create("Frame", {
		LayoutOrder = Gui.nextOrder(panel.body),
		Size = UDim2.new(1, 0, 0, 34),
		BackgroundTransparency = 1,
	}, panel.body)
	rowLine(row)

	local nameLabel = label(row, {
		Size = UDim2.new(0.5, 0, 1, 0),
		Text = text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
	})
	local valueLabel = label(row, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 0),
		Size = UDim2.new(0.5, 0, 1, 0),
		Text = value,
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Right,
	})

	Gui.registerRow(panel, row, nameLabel)
	return valueLabel
end

---Show a line in the Learn panel.
---@param text string
function Gui.setStatus(text)
	if Gui.status then
		Gui.status.Text = text
	end
end

---Show which learn mode is armed.
function Gui.refreshLearn()
	for mode, button in pairs(Gui.learnButtons or {}) do
		Gui.setButtonActive(button, Learn.mode == mode)
	end
end

---Fill the Whitelist page: the friend check and a live list of the players in the server.
---@param page table
function Gui.whitelist(page)
	local friends = Gui.panel(page, "Friends", 1)
	Gui.toggle(friends, "Friend check", "friendCheck")
	local count = Gui.info(friends, "Friends in server", "0")

	local list = Gui.panel(page, "Players", 2)
	local empty = label(list.body, {
		LayoutOrder = 90,
		Size = UDim2.new(1, 0, 0, 34),
		Text = "No other players in the server",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	---Name shown for a player, with a tag when they are a friend.
	local function describe(player)
		local text = player.DisplayName == player.Name and player.Name or (player.DisplayName .. " (@" .. player.Name .. ")")
		return Whitelist.friends[player.UserId] and (text .. "  [friend]") or text
	end

	---Add rows for new players, drop rows of players who left and keep the list sorted.
	local function refresh()
		local players = {}
		for _, player in ipairs(playersService:GetPlayers()) do
			if player ~= localPlayer then
				table.insert(players, player)
			end
		end

		table.sort(players, function(a, b)
			return a.Name:lower() < b.Name:lower()
		end)

		local present, friendCount = {}, 0
		for index, player in ipairs(players) do
			local id = player.UserId
			present[id] = true
			if Whitelist.friends[id] then
				friendCount += 1
			end

			local entry = Whitelist.rows[id]
			if not entry then
				local row, name = Gui.toggle(list, describe(player), tostring(id), Whitelist.players)
				entry = { row = row, name = name }
				Whitelist.rows[id] = entry
			end

			entry.name.Text = describe(player)
			entry.row.LayoutOrder = 100 + index
		end

		for id, entry in pairs(Whitelist.rows) do
			if not present[id] then
				Gui.unregisterRow(list, entry.row)
				entry.row:Destroy()
				Whitelist.rows[id] = nil
			end
		end

		empty.Visible = #players == 0
		count.Text = tostring(friendCount)
	end

	Whitelist.changed = refresh
	connect(playersService.PlayerAdded, function()
		task.defer(refresh)
	end)
	connect(playersService.PlayerRemoving, function()
		task.defer(refresh)
	end)

	refresh()
end

---Whether any feature is switched on, for the status pill.
---@return boolean
local function scriptEnabled()
	return Settings.autoBlock or Settings.sideM1 or Settings.consecBlock or Settings.shoveM1
end

---Build the window: top bar with search, sidebar, and one scrolling two column page per tab.
function Gui.build()
	local parent = (gethui and gethui()) or coreGui
	local screen = create("ScreenGui", {
		Name = "0 stage",
		ResetOnSpawn = false,
		DisplayOrder = 50,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, parent)
	Gui.screen = screen

	-- The holder is what moves, scales and hides.
	local holder = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(780, 440),
		BackgroundTransparency = 1,
	}, screen)
	local holderScale = create("UIScale", {}, holder)

	local window = create("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = COLORS.window,
		BorderSizePixel = 0,
	}, holder)
	corner(window, 12)
	outline(window, COLORS.border)

	-- Top bar: branding, search and the window buttons. The bar is also the drag handle.
	local topbar = create("Frame", {
		Size = UDim2.new(1, 0, 0, TOPBAR_HEIGHT),
		BackgroundTransparency = 1,
	}, window)
	create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundColor3 = COLORS.border,
		BorderSizePixel = 0,
	}, topbar)

	local dragArea = create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 1,
	}, topbar)

	label(topbar, {
		Position = UDim2.fromOffset(18, 0),
		Size = UDim2.fromOffset(90, TOPBAR_HEIGHT),
		Text = '<font color="#8C8C98">0</font> STAGE',
		RichText = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.FredokaOne,
		TextSize = 17,
		ZIndex = 2,
	})

	---Small square button for the top bar.
	local function barButton(offset, text, hoverColor)
		local button = create("TextButton", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, offset, 0.5, 0),
			Size = UDim2.fromOffset(28, 28),
			BackgroundColor3 = COLORS.field,
			BorderSizePixel = 0,
			Text = text,
			TextColor3 = COLORS.text,
			Font = Enum.Font.GothamBold,
			TextSize = 15,
			AutoButtonColor = false,
			ZIndex = 2,
		}, topbar)
		corner(button, 8)
		connect(button.MouseEnter, function()
			tween(button, { BackgroundColor3 = hoverColor })
		end)
		connect(button.MouseLeave, function()
			tween(button, { BackgroundColor3 = COLORS.field })
		end)
		return button
	end

	local hideButton = barButton(-48, "-", COLORS.tab)
	local closeButton = barButton(-14, "x", Color3.fromRGB(96, 36, 46))

	-- Search box with a clear button.
	local searchBox = create("TextBox", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -86, 0.5, 0),
		Size = UDim2.fromOffset(200, 28),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Search",
		PlaceholderColor3 = COLORS.dim,
		TextColor3 = COLORS.text,
		ClearTextOnFocus = false,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = 2,
	}, topbar)
	corner(searchBox, 8)
	local searchStroke = outline(searchBox, COLORS.border)
	create("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 26) }, searchBox)

	local clearButton = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -4, 0.5, 0),
		Size = UDim2.fromOffset(20, 20),
		BackgroundTransparency = 1,
		Text = "x",
		TextColor3 = COLORS.dim,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		AutoButtonColor = false,
		Visible = false,
		ZIndex = 3,
	}, searchBox)

	connect(searchBox.Focused, function()
		tween(searchStroke, { Color = COLORS.accent })
	end)
	connect(searchBox.FocusLost, function()
		tween(searchStroke, { Color = COLORS.border })
	end)
	connect(clearButton.Activated, function()
		searchBox.Text = ""
	end)

	-- Sidebar: navigation on top, the status at the bottom.
	local sidebar = create("Frame", {
		Position = UDim2.fromOffset(0, TOPBAR_HEIGHT),
		Size = UDim2.new(0, SIDEBAR_WIDE, 1, -TOPBAR_HEIGHT),
		BackgroundTransparency = 1,
	}, window)
	local sideLine = create("Frame", {
		Position = UDim2.fromOffset(SIDEBAR_WIDE - 1, TOPBAR_HEIGHT),
		Size = UDim2.new(0, 1, 1, -TOPBAR_HEIGHT),
		BackgroundColor3 = COLORS.border,
		BorderSizePixel = 0,
	}, window)

	local nav = create("Frame", { Size = UDim2.new(1, 0, 1, -50), BackgroundTransparency = 1 }, sidebar)
	create("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, nav)
	create("UIPadding", { PaddingTop = UDim.new(0, 12), PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, nav)

	local status = create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 10, 1, -12),
		Size = UDim2.new(1, -20, 0, 26),
		BackgroundColor3 = COLORS.field,
		BorderSizePixel = 0,
	}, sidebar)
	corner(status, 8)
	local dot = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 10, 0.5, 0),
		Size = UDim2.fromOffset(7, 7),
		BackgroundColor3 = COLORS.dim,
		BorderSizePixel = 0,
	}, status)
	corner(dot, 4)
	local statusText = label(status, {
		Position = UDim2.fromOffset(25, 0),
		Size = UDim2.new(1, -28, 1, 0),
		Text = "IDLE",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.GothamBold,
		TextSize = 10,
	})

	-- Content: the page name and the page itself.
	local content = create("Frame", { BackgroundTransparency = 1, ClipsDescendants = true }, window)
	local pageTitle = label(content, {
		Size = UDim2.new(1, 0, 0, 30),
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = Enum.Font.FredokaOne,
		TextSize = 20,
	})
	local noResults = label(content, {
		Position = UDim2.fromOffset(0, 44),
		Size = UDim2.new(1, 0, 0, 20),
		Text = "Nothing matches your search",
		TextColor3 = COLORS.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Visible = false,
	})

	local pages, tabs, pageOrder = {}, {}, {}
	local selected = nil

	local function select(name)
		selected = name
		pageTitle.Text = name
		for pageName, page in pairs(pages) do
			local active = pageName == name
			local tab = tabs[pageName]
			page.scroller.Visible = active
			tween(tab.button, { BackgroundTransparency = active and 0 or 1 })
			tween(tab.label, { TextColor3 = active and COLORS.text or COLORS.dim })
			tab.setIcon(active and COLORS.text or COLORS.dim)
			tab.bar.Visible = active
		end
	end

	local function addPage(name, iconName, order)
		local scroller = create("ScrollingFrame", {
			Position = UDim2.fromOffset(0, 36),
			Size = UDim2.new(1, 0, 1, -36),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = COLORS.borderStrong,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			Visible = false,
		}, content)
		create("UIPadding", { PaddingRight = UDim.new(0, 6), PaddingBottom = UDim.new(0, 14) }, scroller)

		local body = create("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
		}, scroller)
		local layout = create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 10),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, body)

		local function column(order)
			local frame = create("Frame", {
				LayoutOrder = order,
				Size = UDim2.new(0.5, -5, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
			}, body)
			create("UIListLayout", { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder }, frame)
			return frame
		end

		local page = { name = name, scroller = scroller, layout = layout, left = column(1), right = column(2) }
		pages[name] = page
		table.insert(pageOrder, name)

		local button = create("TextButton", {
			LayoutOrder = order,
			Size = UDim2.new(1, 0, 0, 36),
			BackgroundColor3 = COLORS.tab,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
		}, nav)
		corner(button, 8)

		local icon, setIcon = drawIcon(button, iconName)
		icon.Position = UDim2.new(0, 12, 0.5, -9)

		local tabLabel = label(button, {
			Position = UDim2.fromOffset(42, 0),
			Size = UDim2.new(1, -46, 1, 0),
			Text = name,
			TextColor3 = COLORS.dim,
			TextXAlignment = Enum.TextXAlignment.Left,
			Font = Enum.Font.GothamMedium,
			TextSize = 13,
		})

		local bar = create("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 0, 0.5, 0),
			Size = UDim2.fromOffset(3, 18),
			BackgroundColor3 = COLORS.accent,
			BorderSizePixel = 0,
			Visible = false,
		}, button)
		corner(bar, 2)

		tabs[name] = { button = button, label = tabLabel, icon = icon, setIcon = setIcon, bar = bar }
		connect(button.MouseEnter, function()
			if selected ~= name then
				tween(button, { BackgroundTransparency = 0.6 })
			end
		end)
		connect(button.MouseLeave, function()
			if selected ~= name then
				tween(button, { BackgroundTransparency = 1 })
			end
		end)
		connect(button.Activated, function()
			select(name)
		end)

		return page
	end

	-- Search jumps to the first page that has a match when the current one has none.
	Gui.searchResults = function(matchedPages, query)
		local any = false
		for _, name in ipairs(pageOrder) do
			if matchedPages[name] then
				any = true
				break
			end
		end

		noResults.Visible = query ~= "" and not any
		if query ~= "" and any and not matchedPages[selected] then
			for _, name in ipairs(pageOrder) do
				if matchedPages[name] then
					select(name)
					break
				end
			end
		end
	end

	connect(searchBox:GetPropertyChangedSignal("Text"), function()
		Gui.query = searchBox.Text
		clearButton.Visible = searchBox.Text ~= ""
		Gui.applySearch()
	end)

	-- Fit the window to the screen: icon only sidebar and one column when it is small.
	local lastViewport = nil
	local function applyLayout()
		local camera = workspace.CurrentCamera
		local viewport = camera and camera.ViewportSize or Vector2.new(800, 450)
		lastViewport = viewport

		local width = math.clamp(viewport.X - 40, 420, 780)
		local height = math.clamp(viewport.Y - 40, 260, 440)
		holder.Size = UDim2.fromOffset(width, height)

		local wide = width >= 560
		local sidebarWidth = wide and SIDEBAR_WIDE or SIDEBAR_NARROW
		sidebar.Size = UDim2.new(0, sidebarWidth, 1, -TOPBAR_HEIGHT)
		sideLine.Position = UDim2.fromOffset(sidebarWidth - 1, TOPBAR_HEIGHT)
		content.Position = UDim2.fromOffset(sidebarWidth + 16, TOPBAR_HEIGHT + 12)
		content.Size = UDim2.new(1, -(sidebarWidth + 32), 1, -(TOPBAR_HEIGHT + 24))

		for _, tab in pairs(tabs) do
			tab.label.Visible = wide
			tab.icon.Position = wide and UDim2.new(0, 12, 0.5, -9) or UDim2.new(0.5, -9, 0.5, -9)
		end

		statusText.Visible = wide
		dot.Position = wide and UDim2.new(0, 10, 0.5, 0) or UDim2.new(0.5, -3, 0.5, 0)
		searchBox.Size = UDim2.fromOffset(wide and 200 or 130, 28)

		local twoColumns = width - sidebarWidth - 32 >= 500
		for _, page in pairs(pages) do
			page.layout.FillDirection = twoColumns and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical
			local size = twoColumns and UDim2.new(0.5, -5, 0, 0) or UDim2.new(1, 0, 0, 0)
			page.left.Size = size
			page.right.Size = size
		end
	end

	-- Combat: every feature lives here.
	local combat = addPage("Combat", "combat", 1)

	local block = Gui.panel(combat, "M1 Block", 1)
	Gui.toggle(block, "Auto block", "autoBlock")
	Gui.slider(block, "Block range", "blockRange", 0, 40, 1, " studs", combat)
	Gui.slider(block, "Aim angle", "blockAim", 20, 90, 5, " deg", combat)
	Gui.toggle(block, "Learned M1s only", "learnedM1Only")

	local consec = Gui.panel(combat, "Consecutive Block", 1)
	Gui.toggle(consec, "Consecutive block", "consecBlock")
	Gui.slider(consec, "Range", "consecRange", 0, 40, 1, " studs", combat)

	local shove = Gui.panel(combat, "Shove M1", 1)
	Gui.toggle(shove, "Shove M1", "shoveM1")
	Gui.slider(shove, "Range", "shoveRange", 0, 40, 1, " studs", combat)

	local side = Gui.panel(combat, "Side Dash M1", 2)
	Gui.toggle(side, "Side dash M1", "sideM1")
	Gui.toggle(side, "Detect by movement", "sideMotion")
	Gui.toggle(side, "Close mode", "closeMode")
	Gui.slider(side, "Close range", "closeRange", 0, 40, 1, " studs", combat)
	Gui.slider(side, "Close delay", "closeDelay", 0, 550, 10, " ms", combat)
	Gui.toggle(side, "Far mode", "farMode")
	Gui.slider(side, "Far range", "farRange", 0, 40, 1, " studs", combat)
	Gui.slider(side, "Far delay", "farDelay", 0, 500, 10, " ms", combat)

	-- Learn: teach the script a character's moves.
	local learnPage = addPage("Learn", "learn", 2)
	local learn = Gui.panel(learnPage, "Learn Moves", 1)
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
	Gui.status = Gui.info(learn, "Status", "")

	-- Whitelist: players the script never reacts to.
	local whitelistPage = addPage("Whitelist", "whitelist", 3)
	Gui.whitelist(whitelistPage)

	-- Settings: general configuration.
	local settingsPage = addPage("Settings", "settings", 4)
	local general = Gui.panel(settingsPage, "General", 1)
	Gui.toggle(general, "Debug log", "logging")
	Gui.info(general, "Hide key", "Right Shift")
	Gui.button(general, "Unload script", function()
		ZeroStage.detach()
	end, "danger")

	applyLayout()
	select("Combat")

	-- Hide and show: the window shrinks away and a small pill brings it back.
	local opener = create("TextButton", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 14, 1, -14),
		Size = UDim2.fromOffset(98, 30),
		BackgroundColor3 = COLORS.window,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Text = '<font color="#8C8C98">0</font> STAGE',
		RichText = true,
		TextColor3 = COLORS.text,
		Font = Enum.Font.GothamBlack,
		TextSize = 13,
		AutoButtonColor = false,
		Visible = false,
	}, screen)
	corner(opener, 15)
	local openerStroke = outline(opener, COLORS.borderStrong, 1)

	local shown = true
	local function setShown(show)
		shown = show
		if show then
			holder.Visible = true
			holderScale.Scale = 0.94
			tween(holderScale, { Scale = 1 }, SMOOTH)
			tween(opener, { BackgroundTransparency = 1, TextTransparency = 1 })
			tween(openerStroke, { Transparency = 1 })
			task.delay(0.15, function()
				if shown then
					opener.Visible = false
				end
			end)
		else
			tween(holderScale, { Scale = 0.94 }, SMOOTH)
			opener.Visible = true
			opener.BackgroundTransparency = 1
			opener.TextTransparency = 1
			tween(opener, { BackgroundTransparency = 0, TextTransparency = 0 })
			tween(openerStroke, { Transparency = 0 })
			task.delay(0.2, function()
				if not shown then
					holder.Visible = false
				end
			end)
		end
	end

	connect(hideButton.Activated, function()
		setShown(false)
	end)
	connect(opener.Activated, function()
		setShown(true)
	end)
	connect(userInputService.InputBegan, function(input, processed)
		if not processed and input.KeyCode == Enum.KeyCode.RightShift then
			setShown(not shown)
		end
	end)

	-- Close unloads the script; the first click asks, the second confirms.
	local armed = false
	connect(closeButton.Activated, function()
		if armed then
			ZeroStage.detach()
			return
		end

		armed = true
		closeButton.Text = "?"
		tween(closeButton, { BackgroundColor3 = COLORS.bad })
		task.delay(2, function()
			if armed and closeButton.Parent then
				armed = false
				closeButton.Text = "x"
				tween(closeButton, { BackgroundColor3 = COLORS.field })
			end
		end)
	end)

	-- Drag the window by the top bar.
	local dragging, dragStart, startPosition = false, nil, nil
	connect(dragArea.InputBegan, function(input)
		if isPointer(input) then
			dragging, dragStart, startPosition = true, input.Position, holder.Position
		end
	end)
	connect(userInputService.InputChanged, function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local delta = input.Position - dragStart
			holder.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + delta.X, startPosition.Y.Scale, startPosition.Y.Offset + delta.Y)
		end
	end)
	connect(userInputService.InputEnded, function(input)
		if isPointer(input) then
			dragging = false
		end
	end)

	-- Status pill and screen size, checked a few times a second.
	local nextCheck = 0
	local wasEnabled = nil
	connect(runService.Heartbeat, function()
		local now = os.clock()
		if now < nextCheck then
			return
		end

		nextCheck = now + 0.25

		local enabled = scriptEnabled() and true or false
		if enabled ~= wasEnabled then
			wasEnabled = enabled
			statusText.Text = enabled and "ACTIVE" or "IDLE"
			tween(statusText, { TextColor3 = enabled and COLORS.text or COLORS.dim })
			tween(dot, { BackgroundColor3 = enabled and COLORS.good or COLORS.dim })
		end

		local camera = workspace.CurrentCamera
		if camera and camera.ViewportSize ~= lastViewport then
			applyLayout()
		end
	end)

	-- Open with a short grow-in.
	holderScale.Scale = 0.94
	tween(holderScale, { Scale = 1 }, SMOOTH)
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

	Threats.motion(now)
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
	Whitelist.start()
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

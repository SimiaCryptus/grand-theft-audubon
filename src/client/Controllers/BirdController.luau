--!strict

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Aerodynamics = require(ReplicatedStorage.Shared.Simulation.Aerodynamics)
local PerchLogic = require(ReplicatedStorage.Shared.Simulation.PerchLogic)
local RatNPCAI = require(ReplicatedStorage.Shared.Simulation.RatNPCAI)
local SpeciesConfig = require(ReplicatedStorage.Shared.Config.SpeciesConfig)
local TreeSDF = require(ReplicatedStorage.Shared.Simulation.TreeSDF)
local Vec3 = require(ReplicatedStorage.Shared.Simulation.Vec3)
local WindField = require(ReplicatedStorage.Shared.Simulation.WindField)

export type SpeciesDef = SpeciesConfig.SpeciesDef
export type WindVolume = WindField.WindVolume

export type BirdTelemetry = {
	mode: "Ground" | "Perched" | "Flying",
	airspeed: number,
	stamina: number,
	maxStamina: number,
	wingLoading: number,
	stallIntensity: number,
	stalled: boolean,
	wingModeLabel: string,
	statusMessage: string,
	bonkTimer: number,
}

export type BirdCallbacks = {
	onGlassBonk: (hitPart: BasePart, pos: Vector3) -> (),
	onPerch: (surfaceKind: PerchLogic.SurfaceKind) -> (),
	onPipeGate: (gateIndex: number) -> (),
	onHawkStrike: (preyUserId: number) -> (),
	onHawkEatRat: (ratId: number) -> (),
}

local BirdController = {}
BirdController.__index = BirdController

export type BirdControllerInstance = typeof(setmetatable(
	{} :: {
		rig: Model,
		root: BasePart,
		simCFrame: CFrame,
		species: SpeciesDef,
		wingState: Aerodynamics.WingState,
		mode: "Ground" | "Perched" | "Flying",
		velocity: Vec3.Vec3,
		pitch: number,
		yaw: number,
		roll: number,
		takeoffCameraPitch: number,
		keyboardPitchOffset: number,
		ignoreWUntilReleased: boolean,
		launchGraceTimer: number,
		statusMessage: string,
		statusTimer: number,
		flapQueued: boolean,
		lastGateHit: number,
		hawkCooldown: number,
		callbacks: BirdCallbacks,
		leftWingJoint: Motor6D?,
		rightWingJoint: Motor6D?,
	},
	BirdController
))

local function toVec3(v: Vector3): Vec3.Vec3
	return { x = v.X, y = v.Y, z = v.Z }
end

local function toVector3(v: Vec3.Vec3): Vector3
	return Vector3.new(v.x, v.y, v.z)
end

local function shortestAngleDiff(target: number, current: number): number
	local diff = (target - current) % (math.pi * 2)
	if diff > math.pi then
		diff -= math.pi * 2
	end
	return diff
end

-- Shared client cache of procedural TreeSDF skeletons via O(N_trees) CollectionService tag (zero GetDescendants stalls!)
local cachedBirdTrees: { TreeSDF.TreeSkeleton } = {}
local skeletonByTreeInst: { [Instance]: TreeSDF.TreeSkeleton } = {}
local cachedBirdCity: Instance? = nil
local cachedBirdEpoch = -1

local function getBirdForestSkeletons(): { TreeSDF.TreeSkeleton }
	local city = Workspace:FindFirstChild("City")
	if not city then
		return {}
	end
	local epoch = (city:GetAttribute("StreamedChunkEpoch") or 0) :: number
	if city ~= cachedBirdCity or epoch ~= cachedBirdEpoch or #cachedBirdTrees == 0 then
		if city ~= cachedBirdCity then
			table.clear(skeletonByTreeInst)
		end
		cachedBirdCity = city
		cachedBirdEpoch = epoch
		table.clear(cachedBirdTrees)
		local seen: { [Instance]: boolean } = {}
		for _, inst in CollectionService:GetTagged("SDFTree") do
			if inst:IsDescendantOf(city) then
				seen[inst] = true
				local skel = skeletonByTreeInst[inst]
				if not skel then
					local basePos = inst:GetAttribute("TreeBasePos")
					local height = inst:GetAttribute("TreeHeight")
					if typeof(basePos) == "Vector3" and typeof(height) == "number" then
						skel = TreeSDF.buildSkeleton(toVec3(basePos), height)
						skeletonByTreeInst[inst] = skel
					end
				end
				if skel then
					cachedBirdTrees[#cachedBirdTrees + 1] = skel
				end
			end
		end
		for inst in skeletonByTreeInst do
			if not seen[inst] then
				skeletonByTreeInst[inst] = nil
			end
		end
	end
	return cachedBirdTrees
end

-- Computes the exact top-surface perch position on any Wire, Branch, or Ledge BasePart
local function computePartPerchPoint(part: BasePart, worldPos: Vector3, birdHalfH: number): Vector3
	local cf = part.CFrame
	local lp = cf:PointToObjectSpace(worldPos)
	local hs = part.Size * 0.5
	local surfKind = part:GetAttribute("SurfaceKind")

	if surfKind == "Wire" or surfKind == "Branch" then
		-- Clamp along the longest local axis of the wire/branch cylinder or bar
		if hs.Z >= hs.X and hs.Z >= hs.Y then
			local axisPt = cf:PointToWorldSpace(Vector3.new(0, 0, math.clamp(lp.Z, -hs.Z, hs.Z)))
			return axisPt + Vector3.new(0, math.max(hs.X, hs.Y) + birdHalfH, 0)
		elseif hs.X >= hs.Y and hs.X >= hs.Z then
			local axisPt = cf:PointToWorldSpace(Vector3.new(math.clamp(lp.X, -hs.X, hs.X), 0, 0))
			return axisPt + Vector3.new(0, math.max(hs.Y, hs.Z) + birdHalfH, 0)
		end
	end

	-- General Ledge / horizontal top face
	local topLocal = Vector3.new(
		math.clamp(lp.X, -hs.X * 0.9, hs.X * 0.9),
		hs.Y,
		math.clamp(lp.Z, -hs.Z * 0.9, hs.Z * 0.9)
	)
	return cf:PointToWorldSpace(topLocal) + Vector3.new(0, birdHalfH, 0)
end

function BirdController.new(
	rig: Model,
	species: SpeciesDef,
	callbacks: BirdCallbacks
): BirdControllerInstance
	local root = rig.PrimaryPart :: BasePart
	root.Anchored = true

	local self = setmetatable({
		rig = rig,
		root = root,
		simCFrame = root.CFrame,
		species = species,
		wingState = Aerodynamics.newWingState(species),
		mode = "Ground" :: "Ground" | "Perched" | "Flying",
		velocity = Vec3.ZERO,
		pitch = 0,
		yaw = 0,
		roll = 0,
		takeoffCameraPitch = 0,
		keyboardPitchOffset = 0,
		ignoreWUntilReleased = false,
		launchGraceTimer = 0,
		statusMessage = "Press Space to take off & flap!",
		statusTimer = 4,
		flapQueued = false,
		lastGateHit = 0,
		hawkCooldown = 0,
		callbacks = callbacks,
		leftWingJoint = root:FindFirstChild("LeftWingJoint") :: Motor6D?,
		rightWingJoint = root:FindFirstChild("RightWingJoint") :: Motor6D?,
	}, BirdController)

	return self
end

function BirdController.queueFlap(self: BirdControllerInstance)
	self.flapQueued = true
end

function BirdController.addStamina(self: BirdControllerInstance, amount: number)
	self.wingState.stamina = math.min(self.species.maxStamina, self.wingState.stamina + amount)
end

function BirdController.applyPredatorHit(
	self: BirdControllerInstance,
	predKind: string,
	knockbackVel: Vector3,
	staminaLoss: number
)
	self.wingState.stamina = math.max(0, self.wingState.stamina - staminaLoss)
	self.mode = "Flying"
	self.launchGraceTimer = 0.25
	self.wingState.bonkTimer = 0.55
	self.velocity = toVec3(knockbackVel)
	self.simCFrame = self.simCFrame + Vector3.new(0, 1.5, 0)
	self.root.CFrame = self.simCFrame
	self:setStatus(`AMBUSHED BY {string.upper(predKind)}! Flap to escape!`, 2.6)
end

function BirdController.setStatus(self: BirdControllerInstance, msg: string, duration: number?)
	self.statusMessage = msg
	self.statusTimer = duration or 2.5
end

function BirdController.updateWingAnimation(self: BirdControllerInstance)
	local lw = self.leftWingJoint
	local rw = self.rightWingJoint
	if not lw or not rw then
		return
	end

	local ext = self.wingState.extension
	local flapAngle = 0
	if self.mode == "Flying" then
		if self.wingState.flapActive then
			flapAngle = math.sin(self.wingState.flapPhase) * math.rad(50)
		elseif self.wingState.tuckActive then
			flapAngle = math.rad(-58)
		elseif self.wingState.flareActive then
			flapAngle = math.rad(30)
		else
			flapAngle = math.rad(5)
		end
	else
		flapAngle = math.rad(-75)
		ext = 0.15
	end

	local sweepRad = math.rad(self.wingState.sweep * 45) * (1.2 - ext * 0.5)
	lw.Transform = CFrame.Angles(0, sweepRad, flapAngle)
	rw.Transform = CFrame.Angles(0, -sweepRad, -flapAngle)
end

function BirdController.beginFlight(
	self: BirdControllerInstance,
	initialVelocity: Vec3.Vec3,
	cameraPitchRad: number,
	wCurrentlyHeld: boolean
)
	self.velocity = initialVelocity
	self.yaw = math.atan2(-initialVelocity.x, -initialVelocity.z)
	-- Whatever camera view the player had at takeoff becomes their neutral flight-pitch reference!
	self.takeoffCameraPitch = cameraPitchRad
	self.keyboardPitchOffset = 0
	-- If W was held to walk forward on the ground, don't treat it as a nose-dive command until re-pressed!
	self.ignoreWUntilReleased = wCurrentlyHeld
	self.launchGraceTimer = 0.35
	self.pitch = math.rad(14)
	self.roll = 0
	self.mode = "Flying"
end

function BirdController.step(
	self: BirdControllerInstance,
	dt: number,
	cameraCFrame: CFrame,
	cameraPitchRad: number,
	cameraYawRad: number,
	windVolumes: { WindVolume },
	baseWind: Vec3.Vec3,
	simTime: number
): BirdTelemetry
	local aero = self.species.aero
	assert(aero ~= nil, "BirdController requires flyer species")

	-- Ignore delayed server CFrame echo packets; client kinematic simulation is authoritative locally!
	self.root.CFrame = self.simCFrame

	local safeDt = math.clamp(dt, 1 / 240, 0.08)
	if self.statusTimer > 0 then
		self.statusTimer = math.max(0, self.statusTimer - safeDt)
		if self.statusTimer == 0 then
			self.statusMessage = ""
		end
	end
	if self.hawkCooldown > 0 then
		self.hawkCooldown = math.max(0, self.hawkCooldown - safeDt)
	end
	if self.launchGraceTimer > 0 then
		self.launchGraceTimer = math.max(0, self.launchGraceTimer - safeDt)
	end

	local flapPressed = self.flapQueued or UserInputService:IsKeyDown(Enum.KeyCode.Space)
	self.flapQueued = false

	local wDown = UserInputService:IsKeyDown(Enum.KeyCode.W)
	local sDown = UserInputService:IsKeyDown(Enum.KeyCode.S)
	if not wDown then
		self.ignoreWUntilReleased = false
	end

	local rollInput = (if UserInputService:IsKeyDown(Enum.KeyCode.D) then 1 else 0)
		- (if UserInputService:IsKeyDown(Enum.KeyCode.A) then 1 else 0)
	local tuckHeld = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)

	-- Synonymized Flare & Land control: E, C, LeftControl, or RightControl ALL flare wings & extend feet to perch!
	local flareAndLandHeld = UserInputService:IsKeyDown(Enum.KeyCode.E)
		or UserInputService:IsKeyDown(Enum.KeyCode.C)
		or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	local flareHeld = flareAndLandHeld
	local feetExtended = flareAndLandHeld

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = { self.rig }
	rayParams.CollisionGroup = self.species.visual.collisionGroup

	-- 1. PERCHED or GROUND state (easy walking/foraging, Space to launch effortlessly)
	if self.mode == "Perched" or self.mode == "Ground" then
		local regen = if self.mode == "Perched"
			then self.species.staminaRegenPerch
			else self.species.staminaRegenGround
		self.wingState.stamina =
			math.min(self.species.maxStamina, self.wingState.stamina + regen * safeDt)
		self.wingState.airspeed = 0
		self.wingState.stalled = false
		self.wingState.stallIntensity = 0
		self.wingState.wingLoading = 0

		if flapPressed then
			local look = toVec3(cameraCFrame.LookVector)
			local launchVel = PerchLogic.getTakeoffImpulse(self.species, look)
			self:beginFlight(launchVel, cameraPitchRad, wDown)
			self.wingState.flapActive = true
			self.wingState.flapPhase = 0
			self.root.CFrame = self.root.CFrame + Vector3.new(0, 1.8, 0)
			self:setStatus("Airborne!", 1.2)
		elseif self.mode == "Ground" then
			local forward = Vector3.new(cameraCFrame.LookVector.X, 0, cameraCFrame.LookVector.Z)
			if forward.Magnitude > 1e-3 then
				forward = forward.Unit
			else
				forward = Vector3.new(0, 0, -1)
			end
			local right = forward:Cross(Vector3.yAxis).Unit
			local walkFwd = (if wDown then 1 else 0) - (if sDown then 1 else 0)
			local move = forward * walkFwd + right * rollInput
			if move.Magnitude > 0.05 then
				local dir = move.Unit
				local speed = if tuckHeld
					then self.species.ground.sprintSpeed
					else self.species.ground.walkSpeed
				local nextPos = self.root.Position + dir * speed * safeDt
				local downRay = Workspace:Raycast(
					nextPos + Vector3.new(0, 3, 0),
					Vector3.new(0, -8, 0),
					rayParams
				)
				if downRay then
					nextPos = downRay.Position + Vector3.new(0, self.root.Size.Y * 0.5, 0)
					self.root.CFrame = CFrame.lookAt(nextPos, nextPos + dir)
				else
					-- Stepped off a roof/ledge -> glide cleanly into flight!
					self:beginFlight(toVec3(dir * math.max(speed, 24)), cameraPitchRad, wDown)
				end
			end
		end

		self.simCFrame = self.root.CFrame
		self:updateWingAnimation()
		return {
			mode = self.mode,
			airspeed = 0,
			stamina = self.wingState.stamina,
			maxStamina = self.species.maxStamina,
			wingLoading = 0,
			stallIntensity = 0,
			stalled = false,
			wingModeLabel = if self.mode == "Perched" then "PERCHED" else "GROUND",
			statusMessage = self.statusMessage,
			bonkTimer = self.wingState.bonkTimer,
		}
	end

	-- 2. FLYING STATE (Full Energy-Conserving Aerodynamics)
	local payloadMass = ((self.rig:GetAttribute("CarryMass") or 0) :: number)
		+ (self.rig:GetAttribute("RiderMass") or 0) :: number

	-- Self-centering momentary keyboard pitch deflection (never permanently gets stuck!)
	local effectiveW = wDown and not self.ignoreWUntilReleased
	local targetKeyOffset = if sDown and not effectiveW
		then math.rad(28)
		elseif effectiveW and not sDown then math.rad(-34)
		else 0
	self.keyboardPitchOffset += (targetKeyOffset - self.keyboardPitchOffset) * math.min(
		1,
		safeDt * 7.5
	)

	if self.wingState.bonkTimer <= 0 then
		local isFlappingNow = flapPressed or self.wingState.flapActive
		local targetPitch = Aerodynamics.computeTargetPitch(
			cameraPitchRad,
			self.takeoffCameraPitch,
			self.keyboardPitchOffset,
			isFlappingNow,
			tuckHeld,
			self.velocity,
			aero
		)

		local maxPitchStep = aero.pitchRate * 1.8 * safeDt
		self.pitch = math.clamp(
			self.pitch + math.clamp(targetPitch - self.pitch, -maxPitchStep, maxPitchStep),
			math.rad(-78),
			math.rad(68)
		)

		-- Roll control: manual A/D banking, or gentle coordinated bank toward camera yaw
		if rollInput ~= 0 then
			self.roll = math.clamp(
				self.roll - rollInput * aero.rollRate * safeDt,
				math.rad(-64),
				math.rad(64)
			)
		else
			local camYawErr = shortestAngleDiff(cameraYawRad, self.yaw)
			local autoRoll = math.clamp(camYawErr * 0.95, math.rad(-38), math.rad(38))
			self.roll += (autoRoll - self.roll) * math.min(1, safeDt * 4.5)
		end

		-- Coordinated rudder assist at low speeds + true velocity-aligned yaw at flight speeds
		self.yaw += math.sin(self.roll) * aero.yawRate * 0.45 * safeDt
	else
		self.roll += math.rad(280) * safeDt
		self.pitch = math.clamp(self.pitch - safeDt * 1.5, math.rad(-60), math.rad(30))
	end

	local orientCF = CFrame.fromOrientation(self.pitch, self.yaw, self.roll)
	local forward = toVec3(orientCF.LookVector)
	local up = toVec3(orientCF.UpVector)
	local right = toVec3(orientCF.RightVector)
	local posVec = toVec3(self.root.Position)

	local localWind = WindField.sample(posVec, simTime, baseWind, windVolumes)

	local aeroRes = Aerodynamics.step(self.species, self.wingState, {
		position = posVec,
		velocity = self.velocity,
		forward = forward,
		up = up,
		right = right,
		wind = localWind,
		payloadMass = payloadMass,
	}, {
		flapPressed = flapPressed,
		tuckHeld = tuckHeld,
		flareHeld = flareHeld,
		feetExtended = feetExtended,
		pitchInput = 0,
		rollInput = rollInput,
		yawInput = 0,
	}, safeDt)

	-- Natural nose-drop recovery on low-speed stall or heavy payload
	self.pitch =
		math.clamp(self.pitch + aeroRes.pitchTorqueBias * safeDt, math.rad(-78), math.rad(68))
	self.velocity = aeroRes.newVelocity

	-- Align body yaw smoothly with horizontal velocity vector (zero sideslip crabbing!)
	local horizSpeed = Vec3.horizontalSpeed(self.velocity)
	if horizSpeed > 6.0 and self.wingState.bonkTimer <= 0 then
		local velYaw = math.atan2(-self.velocity.x, -self.velocity.z)
		self.yaw += shortestAngleDiff(velYaw, self.yaw) * math.min(1, safeDt * 8.0)
	end

	local velVector = toVector3(self.velocity)
	local displacement = velVector * safeDt

	-- Magnetic / Tolerant Branch & Wire Perch Catch!
	-- Crows get a huge tree-branch catch radius + passive auto-talon catch when coasting into tree boughs!
	local passiveTreeCatch = aero.autoTreeBranchGrip
		and not flapPressed
		and not self.wingState.flapActive
		and not tuckHeld
		and aeroRes.airspeed <= aero.safePerchSpeed * 1.35
	if
		(flareAndLandHeld or passiveTreeCatch)
		and self.launchGraceTimer <= 0
		and self.wingState.bonkTimer <= 0
	then
		local birdHalfH = self.root.Size.Y * 0.52
		local baseCatch = if self.species.id == "Hawk" then 5.2 else 4.6
		local treeCatchRadius = if flareAndLandHeld
			then baseCatch + aero.treeCatchRadiusBonus
			else baseCatch + aero.treeCatchRadiusBonus * 0.55

		-- 1. Check nearby Wires, Branches, and Ledges in Workspace
		local overlap = OverlapParams.new()
		overlap.FilterType = Enum.RaycastFilterType.Exclude
		overlap.FilterDescendantsInstances = { self.rig }
		local nearby = Workspace:GetPartBoundsInRadius(self.root.Position, treeCatchRadius, overlap)

		local bestPerchPos: Vector3? = nil
		local bestKind: PerchLogic.SurfaceKind? = nil
		local bestPriority = 0
		local blockedBySpikes = false

		for _, part in nearby do
			if
				part:GetAttribute("DeterrentSpikes") == true
				and part:GetAttribute("Active") == true
			then
				blockedBySpikes = true
			end
		end

		for _, part in nearby do
			if part:GetAttribute("Foliage") == true then
				continue
			end
			local sk = part:GetAttribute("SurfaceKind")
			if sk == "Wire" or sk == "Branch" or sk == "Ledge" then
				-- Passive auto-catch only snaps onto tree Branches; explicit Flare & Land catches all perches
				if not flareAndLandHeld and sk ~= "Branch" then
					continue
				end
				if
					sk ~= "Branch"
					and (part.Position - self.root.Position).Magnitude > baseCatch + 4.0
				then
					continue
				end
				local prio = if sk == "Wire" then 3 elseif sk == "Branch" then 2 else 1
				if prio > bestPriority then
					local kindCast = sk :: PerchLogic.SurfaceKind
					local eval = PerchLogic.evaluateLanding(
						self.species,
						self.velocity,
						flareAndLandHeld,
						kindCast,
						blockedBySpikes
					)
					if eval.outcome == "Perch" then
						bestPriority = prio
						bestKind = kindCast
						bestPerchPos = computePartPerchPoint(part, self.root.Position, birdHalfH)
					end
				end
			end
		end

		-- 2. Also check analytic TreeSDF branches inside monumental park/street trees!
		if bestPriority < 2 and not blockedBySpikes then
			local evalBranch = PerchLogic.evaluateLanding(
				self.species,
				self.velocity,
				flareAndLandHeld,
				"Branch",
				false
			)
			if evalBranch.outcome == "Perch" then
				local branchTop = TreeSDF.findNearestBranchPerch(
					getBirdForestSkeletons(),
					toVec3(self.root.Position),
					treeCatchRadius
				)
				if branchTop then
					bestKind = "Branch" :: PerchLogic.SurfaceKind
					bestPerchPos = toVector3(branchTop) + Vector3.new(0, birdHalfH, 0)
				end
			end
		end

		if bestPerchPos and bestKind then
			self.mode = "Perched"
			self.velocity = Vec3.ZERO
			self.pitch = 0
			self.roll = 0
			self.keyboardPitchOffset = 0
			self.root.CFrame = CFrame.new(bestPerchPos) * CFrame.Angles(0, self.yaw, 0)
			self.simCFrame = self.root.CFrame
			self:setStatus(`Perched cleanly on {bestKind}! (Space to launch)`, 2.2)
			self.callbacks.onPerch(bestKind)
			self:updateWingAnimation()
			return {
				mode = self.mode,
				airspeed = 0,
				stamina = self.wingState.stamina,
				maxStamina = self.species.maxStamina,
				wingLoading = 0,
				stallIntensity = 0,
				stalled = false,
				wingModeLabel = "PERCHED",
				statusMessage = self.statusMessage,
				bonkTimer = 0,
			}
		end
	end

	-- Collision & Perching sweep (skip ground recapture during the initial 0.35s launch grace!)
	local hit = if displacement.Magnitude > 0.01 and self.launchGraceTimer <= 0
		then Workspace:Raycast(
			self.root.Position,
			displacement + displacement.Unit * (self.root.Size.Z * 0.55),
			rayParams
		)
		else nil

	if hit and hit.Instance and hit.Instance:IsA("BasePart") then
		local hitPart = hit.Instance
		local isGlass = hitPart:GetAttribute("IsGlass") == true
		local hasSpikes = hitPart:GetAttribute("DeterrentSpikes") == true
			and hitPart:GetAttribute("Active") == true
		local surfKind = (hitPart:GetAttribute("SurfaceKind") or "Ground") :: PerchLogic.SurfaceKind
		local isWireOrBranch = (surfKind == "Wire" or surfKind == "Branch")
		local crowTreeAssist = (surfKind == "Branch" and aero.autoTreeBranchGrip)
		local poweringThroughTree = crowTreeAssist
			and not flareAndLandHeld
			and (flapPressed or self.wingState.flapActive or tuckHeld)

		if poweringThroughTree then
			-- Actively flapping or diving through branches: Crows weave tangentially without bark-bonk tumbles!
			self.velocity = Vec3.projectOnPlane(self.velocity, toVec3(hit.Normal))
		elseif
			isGlass
			or (
				hit.Normal.Y < 0.45
				and not (flareAndLandHeld and isWireOrBranch)
				and not crowTreeAssist
			)
		then
			local bonked, bounceVel, tumbleTime =
				Aerodynamics.computeBonkRecovery(self.velocity, toVec3(hit.Normal), aero)
			if bonked then
				self.velocity = bounceVel
				self.wingState.bonkTimer = tumbleTime
				self:setStatus(
					if isGlass then "BONK! Glass window!" else "BONK! Impact tumble!",
					2.0
				)
				if isGlass then
					self.callbacks.onGlassBonk(hitPart, hit.Position)
				end
			else
				self.velocity = Vec3.projectOnPlane(self.velocity, toVec3(hit.Normal))
			end
		else
			local eval = PerchLogic.evaluateLanding(
				self.species,
				self.velocity,
				feetExtended,
				surfKind,
				hasSpikes
			)
			if eval.outcome == "Perch" or eval.outcome == "Walk" then
				self.mode = if eval.outcome == "Perch" then "Perched" else "Ground"
				self.velocity = Vec3.ZERO
				self.pitch = 0
				self.roll = 0
				self.keyboardPitchOffset = 0
				local birdHalfH = self.root.Size.Y * 0.52
				local landPos = if surfKind == "Branch" or surfKind == "Wire"
					then computePartPerchPoint(hitPart, hit.Position, birdHalfH)
					else hit.Position + Vector3.new(0, birdHalfH, 0)
				self.root.CFrame = CFrame.new(landPos) * CFrame.Angles(0, self.yaw, 0)
				self:setStatus(eval.reason, 2.2)
				if eval.outcome == "Perch" then
					self.callbacks.onPerch(surfKind)
				end
			elseif eval.outcome == "Crash" then
				local _, bounceVel, tumbleTime =
					Aerodynamics.computeBonkRecovery(self.velocity, toVec3(hit.Normal), aero)
				self.velocity = Vec3.add(bounceVel, Vec3.new(0, 10, 0))
				self.wingState.bonkTimer = math.max(0.6, tumbleTime)
				self:setStatus(eval.reason, 2.4)
			else
				self.velocity = Vec3.new(
					self.velocity.x * 0.72,
					math.max(12, -self.velocity.y * 0.45),
					self.velocity.z * 0.72
				)
				self:setStatus(eval.reason, 2.2)
			end
		end
	else
		local newPos = self.root.Position + displacement
		if newPos.Y < -20 then
			newPos = Vector3.new(0, 60, 0)
			self.velocity = Vec3.ZERO
		end
		self.root.CFrame = CFrame.new(newPos)
			* CFrame.fromOrientation(self.pitch, self.yaw, self.roll)
	end

	-- Check 10-Pipe "Flappy Bird" gates
	local city = Workspace:FindFirstChild("City")
	local course = if city then city:FindFirstChild("FlappyBirdCourse") else nil
	if course then
		for _, child in course:GetChildren() do
			if child:IsA("BasePart") then
				local idx = child:GetAttribute("PipeGateIndex")
				if typeof(idx) == "number" and idx ~= self.lastGateHit then
					if (child.Position - self.root.Position).Magnitude < 14 then
						self.lastGateHit = idx
						self.callbacks.onPipeGate(idx)
						self:setStatus(`Pipe Gate {idx}/10!`, 1.4)
					end
				end
			end
		end
	end

	-- Hawk Predation: Swoop & snatch NPC Street Rats (and high-speed PvP dive strikes!)
	if aero.canDiveAttack and self.hawkCooldown <= 0 then
		if aeroRes.airspeed >= 20 then
			for _, ratRoot in CollectionService:GetTagged("NPCRatRoot") do
				if
					ratRoot:IsA("BasePart")
					and ratRoot:GetAttribute("RatAlive") == true
					and (ratRoot.Position - self.root.Position).Magnitude
						<= RatNPCAI.HAWK_CATCH_RADIUS
				then
					local rId = ratRoot:GetAttribute("NPCRatId")
					if typeof(rId) == "number" then
						self.hawkCooldown = 1.2
						self.callbacks.onHawkEatRat(rId)
						self:setStatus("TALON CATCH! Snatched Street Rat!", 2.0)
						break
					end
				end
			end
		end

		if self.hawkCooldown <= 0 and aeroRes.airspeed > 75 then
			for _, otherPlr in Players:GetPlayers() do
				if
					otherPlr ~= Players.LocalPlayer
					and otherPlr.Character
					and otherPlr.Character.PrimaryPart
				then
					local d = (otherPlr.Character.PrimaryPart.Position - self.root.Position).Magnitude
					if d < 8.5 then
						self.hawkCooldown = 3.0
						self.callbacks.onHawkStrike(otherPlr.UserId)
						break
					end
				end
			end
		end
	end

	self.simCFrame = self.root.CFrame
	self:updateWingAnimation()

	local wingLabel = if self.wingState.bonkTimer > 0
		then "BONK TUMBLE"
		elseif self.wingState.tuckActive then "TUCK DIVE"
		elseif self.wingState.flareActive then "FLARE + FEET"
		elseif self.wingState.flapActive then "FLAPPING"
		elseif feetExtended then "FEET EXTENDED"
		else "GLIDING"

	return {
		mode = self.mode,
		airspeed = aeroRes.airspeed,
		stamina = self.wingState.stamina,
		maxStamina = self.species.maxStamina,
		wingLoading = aeroRes.wingLoading,
		stallIntensity = aeroRes.stallIntensity,
		stalled = aeroRes.stalled,
		wingModeLabel = wingLabel,
		statusMessage = self.statusMessage,
		bonkTimer = self.wingState.bonkTimer,
	}
end

return BirdController

--!strict

local process = require("@lune/process")

local Aerodynamics = require("../src/shared/Simulation/Aerodynamics")
local AttentionLogic = require("../src/shared/Simulation/AttentionLogic")
local Ballistics = require("../src/shared/Simulation/Ballistics")
local CarryLogic = require("../src/shared/Simulation/CarryLogic")
local CityLayout = require("../src/shared/Simulation/CityLayout")
local ClimbLogic = require("../src/shared/Simulation/ClimbLogic")
local CombatLogic = require("../src/shared/Simulation/CombatLogic")
local FoodConfig = require("../src/shared/Config/FoodConfig")
local Hello = require("../src/shared/Hello")
local PerchLogic = require("../src/shared/Simulation/PerchLogic")
local RatNPCAI = require("../src/shared/Simulation/RatNPCAI")
local SpeciesConfig = require("../src/shared/Config/SpeciesConfig")
local TheftLogic = require("../src/shared/Simulation/TheftLogic")
local TreeSDF = require("../src/shared/Simulation/TreeSDF")
local Vec3 = require("../src/shared/Simulation/Vec3")
local WindField = require("../src/shared/Simulation/WindField")
local WorldConfig = require("../src/shared/Config/WorldConfig")

type TestCase = {
	name: string,
	fn: () -> (),
}

local tests: { TestCase } = {
	{
		name = "Hello.greet formats greeting",
		fn = function()
			local actual = Hello.greet("World")
			assert(actual == "Hello, World!", `Expected "Hello, World!", got "{actual}"`)
		end,
	},
	{
		name = "SpeciesConfig defines 3 flyers and 3 ground species with Hawk slot cap",
		fn = function()
			local flyers = 0
			local ground = 0
			for _, id in SpeciesConfig.ORDER do
				local def = SpeciesConfig.get(id)
				if def.isFlyer then
					flyers += 1
					assert(def.aero ~= nil, `Flyer {id} must define aero profile`)
				else
					ground += 1
				end
			end
			assert(flyers == 3, `Expected 3 flyers, got {flyers}`)
			assert(ground == 3, `Expected 3 ground species, got {ground}`)
			assert(SpeciesConfig.getMaxSlots("Hawk", 30) == 2, "Hawk hard cap should be 2")
			assert(
				SpeciesConfig.getMaxSlots("Hawk", 1) == 1,
				"At least 1 Hawk allowed in solo play"
			)
		end,
	},
	{
		name = "Aerodynamics lift increases with airspeed and drops past stall angle",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local aero = pigeon.aero :: SpeciesConfig.AeroProfile
			local clNormal, stalledNormal = Aerodynamics.computeLiftCoefficient(math.rad(10), aero)
			local clStall, stalledPast = Aerodynamics.computeLiftCoefficient(math.rad(38), aero)
			assert(not stalledNormal, "10 deg AoA should not stall")
			assert(stalledPast, "38 deg AoA should stall")
			assert(clStall < clNormal, "Post-stall CL should drop below normal climbing CL")
		end,
	},
	{
		name = "Aerodynamics active flap produces thrust and lift from stationary rest",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local state = Aerodynamics.newWingState(pigeon)
			local res = Aerodynamics.step(pigeon, state, {
				position = Vec3.ZERO,
				velocity = Vec3.ZERO,
				forward = Vec3.FORWARD,
				up = Vec3.UP,
				right = Vec3.RIGHT,
				wind = Vec3.ZERO,
				payloadMass = 0,
			}, {
				flapPressed = true,
				tuckHeld = false,
				flareHeld = false,
				feetExtended = false,
				pitchInput = 0,
				rollInput = 0,
				yawInput = 0,
			}, 0.02)
			assert(res.flapDownstroke, "Flap press should initiate downstroke")
			assert(res.thrustForce.y > 0, "Downstroke must generate upward lift thrust")
			assert(res.thrustForce.z < 0, "Downstroke must generate forward thrust along -Z")
		end,
	},
	{
		name = "Aerodynamics sustained flapping powers forward acceleration and climb",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local state = Aerodynamics.newWingState(pigeon)
			local vel = PerchLogic.getTakeoffImpulse(pigeon, Vec3.FORWARD)
			local pos = Vec3.new(0, 10, 0)
			local pitchRad = math.rad(14)
			local fwd = Vec3.new(0, math.sin(pitchRad), -math.cos(pitchRad))
			local up = Vec3.new(0, math.cos(pitchRad), math.sin(pitchRad))

			for _ = 1, 60 do
				local res = Aerodynamics.step(pigeon, state, {
					position = pos,
					velocity = vel,
					forward = fwd,
					up = up,
					right = Vec3.RIGHT,
					wind = Vec3.ZERO,
					payloadMass = 0,
				}, {
					flapPressed = true,
					tuckHeld = false,
					flareHeld = false,
					feetExtended = false,
					pitchInput = 0,
					rollInput = 0,
					yawInput = 0,
				}, 1 / 60)
				vel = res.newVelocity
				pos = Vec3.add(pos, Vec3.scale(vel, 1 / 60))
			end

			local speed = Vec3.magnitude(vel)
			assert(speed > 26, `Sustained flapping should accelerate pigeon > 26 st/s, got {speed}`)
			assert(pos.y > 18, `Sustained flapping should climb above launch height, got y={pos.y}`)
		end,
	},
	{
		name = "SpeciesConfig assigns foliage sanctuary collision groups properly",
		fn = function()
			assert(
				SpeciesConfig.get("Pigeon").visual.collisionGroup == "SmallBird",
				"Pigeon is SmallBird"
			)
			assert(
				SpeciesConfig.get("Crow").visual.collisionGroup == "SmallBird",
				"Crow is SmallBird"
			)
			assert(
				SpeciesConfig.get("Hawk").visual.collisionGroup == "LargeBird",
				"Hawk is LargeBird"
			)
			assert(
				SpeciesConfig.get("Squirrel").visual.collisionGroup == "SquirrelHull",
				"Squirrel is SquirrelHull"
			)
		end,
	},
	{
		name = "Aerodynamics bonk recovery triggers tumble above impact threshold",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local aero = pigeon.aero :: SpeciesConfig.AeroProfile
			local bonked, bounce, tumble =
				Aerodynamics.computeBonkRecovery(Vec3.new(0, 0, -45), Vec3.new(0, 0, 1), aero)
			assert(bonked, "45 st/s impact into glass should trigger bonk")
			assert(bounce.z > 0, "Bounce velocity should reflect away from glass")
			assert(tumble >= 0.45, "Tumble duration should be at least 0.45s")
		end,
	},
	{
		name = "Aerodynamics normalizes flight pitch relative to takeoff camera pitch",
		fn = function()
			local takeoffCamPitch = math.rad(-20) -- Looking comfortably down at bird on ground
			local levelPitch =
				Aerodynamics.normalizePitchFromCamera(takeoffCamPitch, takeoffCamPitch, 0)
			assert(
				math.abs(levelPitch) < 1e-4,
				"Holding takeoff camera pitch should yield level 0 pitch"
			)

			-- Raising camera slightly to -5 deg (still above ground!) should pitch bird UP positively (1:1 minus small deadzone)
			local climbPitch =
				Aerodynamics.normalizePitchFromCamera(math.rad(-5), takeoffCamPitch, 0)
			assert(
				climbPitch > math.rad(12),
				`Expected positive climb pitch, got {math.deg(climbPitch)} deg`
			)

			-- Looking further down to -35 deg should pitch bird DOWN
			local divePitch =
				Aerodynamics.normalizePitchFromCamera(math.rad(-35), takeoffCamPitch, 0)
			assert(
				divePitch < math.rad(-12),
				`Expected negative dive pitch, got {math.deg(divePitch)} deg`
			)
		end,
	},
	{
		name = "Aerodynamics converts potential energy to high kinetic speed in dive and back to altitude in zoom-climb",
		fn = function()
			local hawk = SpeciesConfig.get("Hawk")
			local aero = hawk.aero :: SpeciesConfig.AeroProfile
			local state = Aerodynamics.newWingState(hawk)
			local dt = 1 / 60

			-- Phase 1: Dive from Y = 220 without flapping (tucked stoop)
			local pos = Vec3.new(0, 220, 0)
			local vel = Vec3.new(0, -10, -45)
			local pitch = math.rad(-45)
			local e0 = 0.5 * hawk.mass * Vec3.magnitudeSq(vel)
				+ hawk.mass * WorldConfig.GRAVITY * pos.y

			for _ = 1, 130 do
				local targetPitch = Aerodynamics.computeTargetPitch(
					math.rad(-65),
					math.rad(-20),
					0,
					false,
					true,
					vel,
					aero
				)
				local maxStep = aero.pitchRate * 1.8 * dt
				pitch += math.clamp(targetPitch - pitch, -maxStep, maxStep)

				local fwd = Vec3.new(0, math.sin(pitch), -math.cos(pitch))
				local up = Vec3.new(0, math.cos(pitch), math.sin(pitch))
				local res = Aerodynamics.step(hawk, state, {
					position = pos,
					velocity = vel,
					forward = fwd,
					up = up,
					right = Vec3.RIGHT,
					wind = Vec3.ZERO,
					payloadMass = 0,
				}, {
					flapPressed = false,
					tuckHeld = true,
					flareHeld = false,
					feetExtended = false,
					pitchInput = 0,
					rollInput = 0,
					yawInput = 0,
				}, dt)
				vel = res.newVelocity
				pos = Vec3.add(pos, Vec3.scale(vel, dt))
				if pos.y <= 35 then
					break
				end
			end

			local diveSpeed = Vec3.magnitude(vel)
			local eDive = 0.5 * hawk.mass * Vec3.magnitudeSq(vel)
				+ hawk.mass * WorldConfig.GRAVITY * pos.y
			assert(
				diveSpeed > 155,
				`Diving Hawk should convert potential energy into > 155 st/s kinetic speed, got {diveSpeed}`
			)
			assert(
				eDive / e0 > 0.85,
				`Streamlined dive should retain > 85% mechanical energy, got {eDive / e0}`
			)

			-- Phase 2: Pull up smoothly (0 flaps!) and convert kinetic energy back into altitude!
			local bottomY = pos.y
			local peakY = bottomY
			for _ = 1, 180 do
				local targetPitch = Aerodynamics.computeTargetPitch(
					math.rad(25),
					math.rad(-20),
					0,
					false,
					false,
					vel,
					aero
				)
				local maxStep = aero.pitchRate * 1.8 * dt
				pitch += math.clamp(targetPitch - pitch, -maxStep, maxStep)

				local fwd = Vec3.new(0, math.sin(pitch), -math.cos(pitch))
				local up = Vec3.new(0, math.cos(pitch), math.sin(pitch))
				local res = Aerodynamics.step(hawk, state, {
					position = pos,
					velocity = vel,
					forward = fwd,
					up = up,
					right = Vec3.RIGHT,
					wind = Vec3.ZERO,
					payloadMass = 0,
				}, {
					flapPressed = false,
					tuckHeld = false,
					flareHeld = false,
					feetExtended = false,
					pitchInput = 0,
					rollInput = 0,
					yawInput = 0,
				}, dt)
				assert(
					not res.stalled or Vec3.magnitude(vel) < 30,
					"High-speed pull-up must not stall"
				)
				vel = res.newVelocity
				pos = Vec3.add(pos, Vec3.scale(vel, dt))
				if pos.y > peakY then
					peakY = pos.y
				end
			end

			local altitudeRegained = peakY - bottomY
			assert(
				altitudeRegained > 110,
				`Zoom-climb should convert kinetic speed back into > 110 studs of altitude without flapping, got {altitudeRegained}`
			)
		end,
	},
	{
		name = "Takeoff holding initial downward camera view climbs cleanly to brisk cruise speed",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local aero = pigeon.aero :: SpeciesConfig.AeroProfile
			local state = Aerodynamics.newWingState(pigeon)
			local takeoffCamPitch = math.rad(-32) -- Looking downward at pigeon on sidewalk
			local vel = PerchLogic.getTakeoffImpulse(pigeon, Vec3.FORWARD)
			local pos = Vec3.new(0, 2, 0)
			local pitch = math.rad(14)
			local dt = 1 / 60

			for _ = 1, 90 do
				-- Player does not move mouse at all (cameraPitch == takeoffCamPitch) and holds Space
				local targetPitch = Aerodynamics.computeTargetPitch(
					takeoffCamPitch,
					takeoffCamPitch,
					0,
					true,
					false,
					vel,
					aero
				)
				local maxStep = aero.pitchRate * 1.8 * dt
				pitch += math.clamp(targetPitch - pitch, -maxStep, maxStep)
				local fwd = Vec3.new(0, math.sin(pitch), -math.cos(pitch))
				local up = Vec3.new(0, math.cos(pitch), math.sin(pitch))

				local res = Aerodynamics.step(pigeon, state, {
					position = pos,
					velocity = vel,
					forward = fwd,
					up = up,
					right = Vec3.RIGHT,
					wind = Vec3.ZERO,
					payloadMass = 0,
				}, {
					flapPressed = true,
					tuckHeld = false,
					flareHeld = false,
					feetExtended = false,
					pitchInput = 0,
					rollInput = 0,
					yawInput = 0,
				}, dt)
				assert(not res.stalled, "Takeoff at steady camera angle must never stall")
				vel = res.newVelocity
				pos = Vec3.add(pos, Vec3.scale(vel, dt))
			end

			local speed = Vec3.magnitude(vel)
			assert(speed > 55, `Expected brisk powered flight > 55 st/s after 1.5s, got {speed}`)
			assert(pos.y > 16, `Expected effortless takeoff climb > 16 studs, got y={pos.y}`)
		end,
	},
	{
		name = "PerchLogic enforces feet extension, safe speed, and deterrent spikes",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local slow = Vec3.new(0, -4, -12)
			local fast = Vec3.new(0, -14, -55)

			local cleanWire = PerchLogic.evaluateLanding(pigeon, slow, true, "Wire", false)
			assert(cleanWire.outcome == "Perch", `Expected Perch, got {cleanWire.outcome}`)

			local noFeetWire = PerchLogic.evaluateLanding(pigeon, slow, false, "Wire", false)
			assert(
				noFeetWire.outcome == "Bounce",
				`Expected Bounce without feet, got {noFeetWire.outcome}`
			)

			local spikedWire = PerchLogic.evaluateLanding(pigeon, slow, true, "Wire", true)
			assert(spikedWire.outcome == "Bounce", "Deterrent spikes must block landing")

			local crashWire = PerchLogic.evaluateLanding(pigeon, fast, true, "Wire", false)
			assert(
				crashWire.outcome == "Crash",
				`Expected Crash at high speed, got {crashWire.outcome}`
			)

			local easyGround = PerchLogic.evaluateLanding(pigeon, slow, false, "Ground", false)
			assert(
				easyGround.outcome == "Walk",
				"Ground touchdown should allow walking without feet key"
			)
		end,
	},
	{
		name = "ClimbLogic enables squirrel climbing, tail steering, and mounting passing birds",
		fn = function()
			local squirrel = SpeciesConfig.get("Squirrel")
			local rat = SpeciesConfig.get("Rat")

			local climbVel =
				ClimbLogic.computeClimbVelocity(squirrel, Vec3.new(0, 0, 1), Vec3.RIGHT, {
					forward = 1,
					right = 0,
					sprint = false,
				})
			assert(climbVel.y > 20, "Squirrel should climb vertically up trunk")

			local canSquirrelMount =
				ClimbLogic.canMountBird(squirrel, Vec3.new(0, 12, 0), Vec3.new(0, 10, 0), 1.8)
			local canRatMount =
				ClimbLogic.canMountBird(rat, Vec3.new(0, 12, 0), Vec3.new(0, 10, 0), 1.8)
			assert(canSquirrelMount, "Squirrel should be able to mount nearby passing bird")
			assert(not canRatMount, "Rat should not mount birds")
		end,
	},
	{
		name = "CarryLogic requires 6 pigeons for WholePizza while 1 raccoon can solo it",
		fn = function()
			local pizza = FoodConfig.get("WholePizza")
			local pigeon = SpeciesConfig.get("Pigeon")
			local raccoon = SpeciesConfig.get("Raccoon")

			local soloPigeon = CarryLogic.evaluateCooperativeLift(pizza, { pigeon })
			assert(not soloPigeon.canLift, "1 pigeon must not be able to lift a WholePizza")

			local sixPigeons = CarryLogic.evaluateCooperativeLift(pizza, {
				pigeon,
				pigeon,
				pigeon,
				pigeon,
				pigeon,
				pigeon,
			})
			assert(sixPigeons.canLift, "6 pigeons should cooperatively lift a WholePizza")

			local soloRaccoon = CarryLogic.evaluateCooperativeLift(pizza, { raccoon })
			assert(soloRaccoon.canLift, "1 raccoon should easily carry a WholePizza")
		end,
	},
	{
		name = "WindField applies HVAC thermal updraft inside volume only",
		fn = function()
			local vols: { WindField.WindVolume } = {
				{
					id = "TestThermal",
					kind = "Thermal",
					center = Vec3.new(0, 40, 0),
					halfSize = Vec3.new(10, 20, 10),
					windVector = Vec3.new(0, 25, 0),
				},
			}
			local inside = WindField.sample(Vec3.new(0, 35, 0), 1.0, Vec3.ZERO, vols)
			local outside = WindField.sample(Vec3.new(50, 35, 0), 1.0, Vec3.ZERO, vols)
			assert(inside.y == 25, `Expected 25 updraft inside thermal, got {inside.y}`)
			assert(outside.y == 0, `Expected 0 updraft outside thermal, got {outside.y}`)
		end,
	},
	{
		name = "Ballistics drops under gravity, drifts with wind, and rewards moving targets",
		fn = function()
			local st = Ballistics.stepDropping(
				{ position = Vec3.new(0, 50, 0), velocity = Vec3.new(10, 0, 0), age = 0 },
				Vec3.new(0, 0, 12),
				0.1
			)
			assert(st.velocity.y < 0, "Dropping must accelerate downward")
			assert(st.velocity.z > 0, "Crosswind must push dropping along +Z")
			local carPts = Ballistics.getTargetReward("MovingCar")
			local groundPts = Ballistics.getTargetReward("Ground")
			assert(carPts > groundPts and carPts >= 75, "MovingCar should grant high bonus points")
		end,
	},
	{
		name = "AttentionLogic escalates human reactions and district deterrents",
		fn = function()
			local mind = AttentionLogic.newHumanMind()
			assert(AttentionLogic.getHumanAction(mind) == "Oblivious", "Starts oblivious")
			AttentionLogic.applyStimulus(mind, 30, 30, 0, "Pigeon")
			assert(AttentionLogic.getHumanAction(mind) == "Shoo", "Moderate irritation should shoo")
			AttentionLogic.applyStimulus(mind, 20, 40, 0, "Pigeon")
			assert(AttentionLogic.getHumanAction(mind) == "Chase", "High irritation should chase")

			local cafe = AttentionLogic.newDistrict("CafePlaza")
			AttentionLogic.addDistrictHeat(cafe, 82)
			assert(cafe.tier == 4, `Expected tier 4 at 82 heat, got {cafe.tier}`)
			assert(cafe.animalControlActive, "Animal control should activate at tier >= 3")
			assert(cafe.deterrentsActive, "Deterrents should activate at tier >= 4")
		end,
	},
	{
		name = "CityLayout generates huge (>2000x2000) 25-block procedural city with full ecosystem",
		fn = function()
			local plan = CityLayout.generate(424242)
			assert(
				plan.halfExtent * 2 >= 2300,
				`Expected city span >= 2300 studs, got {plan.halfExtent * 2}`
			)
			assert(#plan.blocks == 25, `Expected 25 city blocks (5x5), got {#plan.blocks}`)

			local kindCounts: { [string]: number } = {}
			local totalBuildings = 0
			for _, blk in plan.blocks do
				kindCounts[blk.kind] = (kindCounts[blk.kind] or 0) + 1
				totalBuildings += #blk.buildings
			end
			assert(
				(kindCounts["GrandPark"] or 0) == 7,
				"Expected 7 GrandPark blocks (6-block Mega-Park + 1 botanical park)"
			)
			assert(
				#plan.megaParkSeams >= 9,
				`Expected >= 9 merged Mega-Park grass seams, got {#plan.megaParkSeams}`
			)
			assert(
				#plan.megaParkTrees >= 10,
				`Expected >= 10 colossal bridge & mother trees, got {#plan.megaParkTrees}`
			)
			assert((kindCounts["SkyscraperCanyon"] or 0) == 4, "Expected 4 SkyscraperCanyon blocks")
			assert((kindCounts["CafeQuarter"] or 0) == 3, "Expected 3 CafeQuarter blocks")
			assert((kindCounts["GlazingShowroom"] or 0) == 2, "Expected 2 GlazingShowroom blocks")
			assert((kindCounts["IndustrialAlley"] or 0) == 4, "Expected 4 IndustrialAlley blocks")
			assert((kindCounts["BrownstoneRow"] or 0) == 5, "Expected 5 BrownstoneRow blocks")
			assert(
				totalBuildings >= 36,
				`Expected >= 36 buildings across city, got {totalBuildings}`
			)
			assert(#plan.stormGrates == 16, `Expected 16 sewer grates, got {#plan.stormGrates}`)
			assert(
				#plan.movingCars == 16,
				`Expected 16 moving traffic cars, got {#plan.movingCars}`
			)
			assert(
				#plan.pipeCourse == 10,
				`Expected 10 Flappy Bird pipe gates, got {#plan.pipeCourse}`
			)

			for _, spId in SpeciesConfig.ORDER do
				local pts = plan.spawnPoints[spId]
				assert(pts ~= nil and #pts >= 1, `Species {spId} must have at least 1 spawn point`)
			end
		end,
	},
	{
		name = "CityLayout is deterministic per seed and varies layout across different seeds",
		fn = function()
			local planA1 = CityLayout.generate(101010)
			local planA2 = CityLayout.generate(101010)
			local planB = CityLayout.generate(909090)

			for i = 1, #planA1.blocks do
				assert(
					planA1.blocks[i].kind == planA2.blocks[i].kind,
					"Same seed must produce identical block zoning"
				)
			end

			local diffBlocks = 0
			for i = 1, #planA1.blocks do
				if planA1.blocks[i].kind ~= planB.blocks[i].kind then
					diffBlocks += 1
				end
			end
			assert(
				diffBlocks >= 8,
				`Different seeds should randomize block zoning (got {diffBlocks} diffs)`
			)
		end,
	},
	{
		name = "TreeSDF projects onto smooth-union trunk and branch manifold and builds monumental trees",
		fn = function()
			local plan = CityLayout.generate(424242)
			local maxTreeH = 0
			for _, blk in plan.blocks do
				for _, tr in blk.trees do
					assert(
						tr.height >= 100,
						`Expected monumental trees >= 100 studs, got {tr.height}`
					)
					if tr.height > maxTreeH then
						maxTreeH = tr.height
					end
				end
			end
			for _, tr in plan.megaParkTrees do
				if tr.height > maxTreeH then
					maxTreeH = tr.height
				end
			end
			assert(
				maxTreeH >= 230,
				`Expected colossal Ancient Mother Oak >= 230 studs tall, got {maxTreeH}`
			)

			local tree = TreeSDF.buildSkeleton(Vec3.new(0, 0, 0), 210)
			assert(
				#tree.capsules >= 30,
				"Colossal titan tree skeleton must include 6 roots, 3-stage trunk, 8 boughs, and 16 sub-branches"
			)

			-- Inside trunk core is deep negative SDF
			local insideD = TreeSDF.distanceToTree(tree, Vec3.new(0, 35, 0))
			assert(
				insideD < -6.0,
				`Expected deep negative SDF inside colossal trunk, got {insideD}`
			)

			-- Tolerant auto-grab outside the colossal bark snaps onto exact bellyOffset iso-surface
			local bellyOffset = 0.5
			local projected = TreeSDF.projectToTreeSurface(tree, Vec3.new(13.5, 35, 0), bellyOffset)
			assert(
				math.abs(projected.distance) < 0.08,
				`Projection should land on d = bellyOffset, residual = {projected.distance}`
			)
			assert(
				projected.normal.x > 0.9,
				`Expected outward +X trunk normal, got {projected.normal.x}`
			)

			-- Projecting near a high canopy limb tip lands smoothly on the branch
			local tip = tree.perchTips[1]
			local limbProj =
				TreeSDF.projectToTreeSurface(tree, Vec3.add(tip, Vec3.new(0, 2.5, 0)), bellyOffset)
			assert(
				math.abs(limbProj.distance) < 0.1,
				`Limb projection should converge cleanly, residual = {limbProj.distance}`
			)
		end,
	},
	{
		name = "TreeSDF computeControlAxes provides gimbal-free tangent axes on trunks, branches, and undersides",
		fn = function()
			-- 1. Looking horizontally (-Z) into a vertical trunk (+Z normal): W climbs straight UP (+Y)
			local trunkAxes = TreeSDF.computeControlAxes(
				Vec3.new(0, 0, 1),
				Vec3.new(0, 0, -1),
				Vec3.new(1, 0, 0),
				Vec3.new(0, 1, 0)
			)
			assert(
				trunkAxes.forward.y > 0.95,
				`Expected W to climb up vertical bark, got y={trunkAxes.forward.y}`
			)
			assert(
				math.abs(Vec3.dot(trunkAxes.forward, trunkAxes.up)) < 1e-5,
				"Forward orthogonal to normal"
			)
			assert(
				math.abs(Vec3.dot(trunkAxes.right, trunkAxes.up)) < 1e-5,
				"Right orthogonal to normal"
			)

			-- 2. Upside-down under a horizontal oak limb (normal = -Y): still orthonormal & right-handed
			local underAxes = TreeSDF.computeControlAxes(
				Vec3.new(0, -1, 0),
				Vec3.new(0, -0.2, -0.98),
				Vec3.new(1, 0, 0),
				Vec3.new(0, 0.98, -0.2)
			)
			assert(
				math.abs(Vec3.magnitude(underAxes.forward) - 1) < 1e-4,
				"Unit forward on underside"
			)
			assert(math.abs(Vec3.magnitude(underAxes.right) - 1) < 1e-4, "Unit right on underside")
			assert(
				math.abs(Vec3.dot(underAxes.forward, underAxes.right)) < 1e-5,
				"Forward orthogonal to right"
			)
		end,
	},
	{
		name = "CityLayout.generateChunk supports unending world coordinates with Mega-Parks and sewers",
		fn = function()
			local seed = 777123
			-- Far-flung chunk coordinates millions of studs away from origin
			local c1 = CityLayout.generateChunk(seed, 42, -87)
			local c1Repeat = CityLayout.generateChunk(seed, 42, -87)
			local cFar = CityLayout.generateChunk(seed, 10000, -10000)

			assert(c1.block.kind == c1Repeat.block.kind, "Infinite chunks must be deterministic")
			assert(
				math.abs(cFar.block.centerX - 10000 * CityLayout.CELL_PITCH) < 1e-3,
				"Chunk at gx=10000 must sit at 4,560,000 studs X"
			)

			-- Every distant 5x5 super-cell (e.g. mx=50, mz=-30 -> gx=248..252, gz=-152..-148) gets its own 6-block Mega-Park!
			local parkCount = 0
			for gx = 248, 252 do
				for gz = -152, -148 do
					if CityLayout.getInfiniteBlockKind(seed, gx, gz) == "GrandPark" then
						parkCount += 1
					end
				end
			end
			assert(
				parkCount == 7,
				`Expected 7 GrandPark blocks in distant 5x5 super-cell, got {parkCount}`
			)

			local gY = CityLayout.getInfiniteGroundY(seed, 4560000, -4560000)
			assert(gY >= 0 and gY <= 0.6, `Expected valid ground Y at 4.56M studs, got {gY}`)
		end,
	},
	{
		name = "Unified flare-and-land brakes brisk cruise speed into clean wire and branch perches",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local state = Aerodynamics.newWingState(pigeon)
			local vel = Vec3.new(0, -14, -72) -- Fast descending approach
			local pos = Vec3.new(0, 50, 0)

			-- Hold unified Flare & Land (flareHeld = true, feetExtended = true) for 0.75s
			for _ = 1, 45 do
				local res = Aerodynamics.step(pigeon, state, {
					position = pos,
					velocity = vel,
					forward = Vec3.FORWARD,
					up = Vec3.UP,
					right = Vec3.RIGHT,
					wind = Vec3.ZERO,
					payloadMass = 0,
				}, {
					flapPressed = false,
					tuckHeld = false,
					flareHeld = true,
					feetExtended = true,
					pitchInput = 0,
					rollInput = 0,
					yawInput = 0,
				}, 1 / 60)
				vel = res.newVelocity
				pos = Vec3.add(pos, Vec3.scale(vel, 1 / 60))
			end

			local wireEval = PerchLogic.evaluateLanding(pigeon, vel, true, "Wire", false)
			local branchEval = PerchLogic.evaluateLanding(pigeon, vel, true, "Branch", false)
			assert(
				wireEval.outcome == "Perch",
				`Flared approach should perch cleanly on Wire, got {wireEval.outcome}`
			)
			assert(
				branchEval.outcome == "Perch",
				`Flared approach should perch cleanly on Branch, got {branchEval.outcome}`
			)

			-- Verify TreeSDF branch-top ridge finder locates a high branch perch point
			local tree = TreeSDF.buildSkeleton(Vec3.new(0, 0, 0), 180)
			local tip = tree.perchTips[1]
			local perchPt =
				TreeSDF.findNearestBranchPerch({ tree }, Vec3.add(tip, Vec3.new(0, 2.5, 0)), 5.0)
			assert(
				perchPt ~= nil,
				"findNearestBranchPerch should snap onto nearby SDF branch ridge"
			)
		end,
	},
	{
		name = "CombatLogic drives aggressive Cat/Dog knockback and Raccoon fight-back retreats",
		fn = function()
			local raccoon = SpeciesConfig.get("Raccoon")
			local pigeon = SpeciesConfig.get("Pigeon")

			local catState = CombatLogic.newPredatorState("Cat")
			local dogState = CombatLogic.newPredatorState("Dog")
			assert(dogState.chaseSpeed >= 40, "Dogs should pursue aggressively at high speed")

			local kbVel, hLoss, sLoss =
				CombatLogic.computePredatorKnockback("Dog", Vec3.ZERO, Vec3.new(0, 0, 5))
			assert(
				kbVel.z > 30 and kbVel.y > 15,
				"Dog attack must deal strong upward/outward knockback"
			)
			assert(hLoss > 0 and sLoss > 0, "Predator hit must drain hunger and stamina")

			-- Pigeon cannot fight back
			local pigeonTry =
				CombatLogic.applyRaccoonSwipe(pigeon, Vec3.ZERO, Vec3.new(0, 0, 4), catState)
			assert(not pigeonTry.hit, "Pigeons must not swipe predators")

			-- Raccoon fights back: 2 swipes defeat Alley Cat and send it retreating!
			local s1 =
				CombatLogic.applyRaccoonSwipe(raccoon, Vec3.ZERO, Vec3.new(0, 0, 6), catState)
			assert(
				s1.hit and not s1.defeated and catState.stunTimer > 0,
				"First swipe hits and stuns Cat"
			)
			local s2 =
				CombatLogic.applyRaccoonSwipe(raccoon, Vec3.ZERO, Vec3.new(0, 0, 6), catState)
			assert(
				s2.hit and s2.defeated and catState.retreatTimer > 8.0,
				"Second swipe sends Cat retreating!"
			)

			-- 3 swipes defeat Aggressive Dog and send it retreating!
			CombatLogic.applyRaccoonSwipe(raccoon, Vec3.ZERO, Vec3.new(0, 0, 6), dogState)
			CombatLogic.applyRaccoonSwipe(raccoon, Vec3.ZERO, Vec3.new(0, 0, 6), dogState)
			local d3 =
				CombatLogic.applyRaccoonSwipe(raccoon, Vec3.ZERO, Vec3.new(0, 0, 6), dogState)
			assert(
				d3.defeated and dogState.retreatTimer > 8.0,
				"Three Raccoon swipes send Dog retreating!"
			)

			-- Dogs and Cats must ONLY hit within tight horizontal AND vertical contact reach
			assert(
				CombatLogic.isWithinAttackReach(dogState, Vec3.new(0, 2, 0), Vec3.new(4, 3.5, 0)),
				"Dog should hit ground prey within 5.6 horizontal and 3.8 vertical studs"
			)
			assert(
				not CombatLogic.isWithinAttackReach(
					dogState,
					Vec3.new(0, 2, 0),
					Vec3.new(2, 8.5, 0)
				),
				"Dog must NOT hit birds or squirrels flying/climbing 6.5 studs overhead"
			)
			assert(
				not CombatLogic.isWithinAttackReach(dogState, Vec3.new(0, 2, 0), Vec3.new(12, 2, 0)),
				"Dog must NOT hit distant players"
			)
		end,
	},
	{
		name = "TheftLogic scores 3x human pickpocket theft, 2x human food theft, and species-gated totem stash quests",
		fn = function()
			local sandwich = FoodConfig.get("Sandwich")
			local acorn = FoodConfig.get("Acorn")
			local shinyKey = FoodConfig.get("ShinyKey")

			-- 3.0x daring theft right out of a human's personal space (<= 18 studs)
			local hotSteal = TheftLogic.computeTheftScore(sandwich, 10.0, true, false, false)
			assert(
				hotSteal.multiplier == 3.0 and hotSteal.points == sandwich.theftPoints * 3,
				`Expected 3x points ({sandwich.theftPoints * 3}), got {hotSteal.points}`
			)
			assert(hotSteal.isHotHumanTheft, "Close theft must flag hot human reaction")

			-- 2.0x theft of unattended human food even when human is far away
			local tableSteal = TheftLogic.computeTheftScore(sandwich, 120.0, true, false, false)
			assert(
				tableSteal.multiplier == 2.0 and tableSteal.points == sandwich.theftPoints * 2,
				"Human food stolen off table should award 2x points"
			)

			-- 1.0x wild non-human forage far from humans, plus +75 bonus when part of a totem stash!
			local wildAcorn = TheftLogic.computeTheftScore(acorn, 90.0, false, false, false)
			assert(wildAcorn.multiplier == 1.0 and wildAcorn.points == acorn.theftPoints)
			local stashAcorn = TheftLogic.computeTheftScore(acorn, 90.0, false, true, false)
			assert(
				stashAcorn.points == acorn.theftPoints + TheftLogic.STASH_ITEM_BONUS,
				"Totem stash item must add STASH_ITEM_BONUS"
			)

			-- Crow shiny collector bonus + eat bonus
			local crowShiny = TheftLogic.computeTheftScore(shinyKey, 100.0, true, false, true)
			local pigeonShiny = TheftLogic.computeTheftScore(shinyKey, 100.0, true, false, false)
			assert(crowShiny.points > pigeonShiny.points, "Crows should score higher on shiny loot")
			assert(TheftLogic.computeEatBonus(sandwich) >= 10, "Eating stolen food awards bonus")

			-- Species-specific totems only tip off their matching animal
			local okPigeon, _ = TheftLogic.canUseTotem("Pigeon", "Pigeon")
			local okWrong, wrongHint = TheftLogic.canUseTotem("Raccoon", "Pigeon")
			assert(okPigeon and not okWrong, "Totems must be gated to their specific animal")
			assert(#wrongHint > 10, "Wrong species interaction should return a flavor hint")

			-- Every playable species generates valid stash offers 230..420 studs away
			for _, spId in SpeciesConfig.ORDER do
				local def = TheftLogic.getTotemDef(spId)
				assert(def ~= nil and #def.totemName > 0, `Missing totem def for {spId}`)
				local offer = TheftLogic.generateStashOffer(spId, Vec3.new(10, 50, -20), 3)
				local dx = offer.targetPos.x - 10
				local dz = offer.targetPos.z - -20
				local dist = math.sqrt(dx * dx + dz * dz)
				assert(
					dist >= 229 and dist <= 421,
					`Stash distance for {spId} should be 230..420 st, got {dist}`
				)
				assert(#offer.items >= 3 and offer.completionBonus >= 200)
			end
		end,
	},
	{
		name = "CityLayout places all 6 species totems in natural habitats across initial and streamed chunks",
		fn = function()
			local plan = CityLayout.generate(424242)
			local bySpecies: { [string]: CityLayout.TotemPlacement } = {}
			for _, t in plan.totems do
				bySpecies[t.speciesId] = t
			end
			for _, spId in SpeciesConfig.ORDER do
				assert(bySpecies[spId] ~= nil, `Initial city must include a {spId} totem`)
			end
			assert(bySpecies.Pigeon.y > 40, "Pigeon birdseed pile totem should be on a rooftop")
			assert(bySpecies.Hawk.y > 120, "Hawk eyrie totem should be atop a skyscraper")
			assert(bySpecies.Squirrel.y >= 20, "Squirrel acorn nook totem should be up on a tree")
			assert(bySpecies.Raccoon.y < 5, "Raccoon dumpster totem should be in a ground alley")
			assert(bySpecies.Rat.y < -10, "Rat cheese altar totem should be in the sewer")

			-- Verify streamed infinite chunks also spawn species totems
			local streamedTotemCount = 0
			for gx = 3, 7 do
				for gz = -2, 2 do
					local chunk = CityLayout.generateChunk(424242, gx, gz)
					if chunk.totem ~= nil then
						streamedTotemCount += 1
					end
				end
			end
			assert(
				streamedTotemCount >= 8,
				`Expected streamed chunks to spawn totems, got {streamedTotemCount}`
			)
		end,
	},
	{
		name = "RatNPCAI drives food-stealing street rats, player re-steal panic, Hawk predation, and Raptor Vision zoom",
		fn = function()
			local sandwich = FoodConfig.get("Sandwich")
			local pizza = FoodConfig.get("WholePizza")
			local crumb = FoodConfig.get("Crumb")

			assert(RatNPCAI.canStealFood(sandwich), "Street rats should steal portable sandwiches")
			assert(
				not RatNPCAI.canStealFood(pizza),
				"Single street rat should not steal whole pizza"
			)

			local chosen = RatNPCAI.pickBestStealableFood(Vec3.new(0, 1, 0), {
				{ uid = "Pizza1", pos = Vec3.new(5, 1, 0), foodDef = pizza, isCarried = false },
				{ uid = "Crumb1", pos = Vec3.new(12, 1, 0), foodDef = crumb, isCarried = false },
				{ uid = "Sand1", pos = Vec3.new(14, 2, 0), foodDef = sandwich, isCarried = false },
			})
			assert(
				chosen == "Sand1",
				`Rat should prioritize high-value sandwich nearby, got {tostring(chosen)}`
			)

			-- Grabbing food transitions to CarryingLoot; player re-stealing triggers PanicFlee
			local st = RatNPCAI.newState(0)
			RatNPCAI.onGrabbedFood(st, "Sand1", sandwich.displayName)
			assert(st.mode == "CarryingLoot" and st.carriedFoodUid == "Sand1")
			assert(RatNPCAI.getMoveSpeed(st) == RatNPCAI.CARRY_ESCAPE_SPEED)

			RatNPCAI.onFoodStolenBack(st)
			assert(
				st.mode == "PanicFlee" and st.carriedFoodUid == nil,
				"Re-stealing food must clear carried loot and make rat panic-flee"
			)
			assert(RatNPCAI.getMoveSpeed(st) == RatNPCAI.PANIC_SPRINT_SPEED)

			-- Hawk eating a thief rat drops its stolen food and enters respawn cooldown
			RatNPCAI.onGrabbedFood(st, "Sand2", sandwich.displayName)
			local hawkPts, droppedUid = RatNPCAI.onEatenByHawk(st)
			assert(
				hawkPts == RatNPCAI.HAWK_EAT_RAT_POINTS + RatNPCAI.HAWK_EAT_THIEF_BONUS,
				"Hawk eating a food-carrying thief rat should award thief bonus points"
			)
			assert(droppedUid == "Sand2", "Eaten thief rat must drop its stolen food")
			assert(st.mode == "Eaten")

			local stepRes = RatNPCAI.stepTimers(st, RatNPCAI.RESPAWN_DELAY + 0.5)
			assert(
				stepRes.respawned and st.mode == "Scurry",
				"Eaten rat should respawn after delay"
			)

			-- Hawk Raptor Vision mode is Hawk-only and computes 2.2x..5.0x magnification + damped look sensitivity
			assert(RatNPCAI.canUseHawkVision("Hawk") and not RatNPCAI.canUseHawkVision("Pigeon"))
			local visDefault = RatNPCAI.computeHawkVisionParams(RatNPCAI.HAWK_VISION_DEFAULT_FOV)
			local visMaxZoom = RatNPCAI.computeHawkVisionParams(10.0)
			assert(
				visDefault.magnification > 3.0 and visDefault.lookSensitivityScale < 0.4,
				"Default Hawk vision should magnify >3x and damp mouse sensitivity"
			)
			assert(
				math.abs(visMaxZoom.magnification - 5.0) < 0.05,
				`Clamped min FOV should reach 5.0x magnification, got {visMaxZoom.magnification}`
			)
		end,
	},
	{
		name = "Crow flies faster than Pigeon and slower than Hawk across powered flight and tucked dives",
		fn = function()
			local function simulatePoweredSpeed(speciesId: SpeciesConfig.SpeciesId): number
				local sp = SpeciesConfig.get(speciesId)
				local aero = sp.aero :: SpeciesConfig.AeroProfile
				local st = Aerodynamics.newWingState(sp)
				local vel = PerchLogic.getTakeoffImpulse(sp, Vec3.FORWARD)
				local pos = Vec3.new(0, 80, 0)
				local pitch = math.rad(4)
				local dt = 1 / 60

				for _ = 1, 210 do
					local targetPitch = Aerodynamics.computeTargetPitch(
						math.rad(-20),
						math.rad(-20),
						0,
						true,
						false,
						vel,
						aero
					)
					local maxStep = aero.pitchRate * 1.8 * dt
					pitch += math.clamp(targetPitch - pitch, -maxStep, maxStep)
					local fwd = Vec3.new(0, math.sin(pitch), -math.cos(pitch))
					local up = Vec3.new(0, math.cos(pitch), math.sin(pitch))
					local res = Aerodynamics.step(sp, st, {
						position = pos,
						velocity = vel,
						forward = fwd,
						up = up,
						right = Vec3.RIGHT,
						wind = Vec3.ZERO,
						payloadMass = 0,
					}, {
						flapPressed = true,
						tuckHeld = false,
						flareHeld = false,
						feetExtended = false,
						pitchInput = 0,
						rollInput = 0,
						yawInput = 0,
					}, dt)
					vel = res.newVelocity
					pos = Vec3.add(pos, Vec3.scale(vel, dt))
				end
				return Vec3.magnitude(vel)
			end

			local pigeonSpd = simulatePoweredSpeed("Pigeon")
			local crowSpd = simulatePoweredSpeed("Crow")
			local hawkSpd = simulatePoweredSpeed("Hawk")

			assert(
				crowSpd > pigeonSpd + 6,
				`Crow powered flight ({crowSpd}) must be clearly faster than Pigeon ({pigeonSpd})`
			)
			assert(
				hawkSpd > crowSpd + 6,
				`Hawk powered flight ({hawkSpd}) must be clearly faster than Crow ({crowSpd})`
			)

			local pAero = SpeciesConfig.get("Pigeon").aero :: SpeciesConfig.AeroProfile
			local cAero = SpeciesConfig.get("Crow").aero :: SpeciesConfig.AeroProfile
			local hAero = SpeciesConfig.get("Hawk").aero :: SpeciesConfig.AeroProfile
			assert(
				pAero.maxAirspeed < cAero.maxAirspeed and cAero.maxAirspeed < hAero.maxAirspeed,
				"Max dive airspeeds must strictly satisfy Pigeon < Crow < Hawk"
			)
		end,
	},
	{
		name = "Crow gets huge tree-branch landing bonuses including high-speed catch and auto-talon grip",
		fn = function()
			local pigeon = SpeciesConfig.get("Pigeon")
			local crow = SpeciesConfig.get("Crow")
			local hawk = SpeciesConfig.get("Hawk")

			local cAero = crow.aero :: SpeciesConfig.AeroProfile
			local pAero = pigeon.aero :: SpeciesConfig.AeroProfile
			assert(
				cAero.treeCatchRadiusBonus >= 6.0
					and cAero.treeCatchRadiusBonus > pAero.treeCatchRadiusBonus,
				"Crow must have a huge magnetic tree-branch catch radius bonus"
			)

			-- At a fast 95 st/s swoop into a tree branch, Pigeon and Hawk crash while Crow perches cleanly!
			local fastTreeApproach = Vec3.new(0, -30, -90)
			local pEval =
				PerchLogic.evaluateLanding(pigeon, fastTreeApproach, true, "Branch", false)
			local hEval = PerchLogic.evaluateLanding(hawk, fastTreeApproach, true, "Branch", false)
			local cEval = PerchLogic.evaluateLanding(crow, fastTreeApproach, true, "Branch", false)
			assert(pEval.outcome == "Crash", `Pigeon should crash at 95 st/s, got {pEval.outcome}`)
			assert(
				hEval.outcome == "Crash",
				`Hawk should crash in trees at 95 st/s, got {hEval.outcome}`
			)
			assert(
				cEval.outcome == "Perch",
				`Crow should perch cleanly in trees at 95 st/s, got {cEval.outcome}`
			)

			-- Crow auto-extends talons on tree branches even without holding Flare & Land (feetExtended = false)
			local casualBranch = Vec3.new(0, -14, -55)
			local crowAutoBranch =
				PerchLogic.evaluateLanding(crow, casualBranch, false, "Branch", false)
			local pigeonNoFeet =
				PerchLogic.evaluateLanding(pigeon, casualBranch, false, "Branch", false)
			local crowWireNoFeet =
				PerchLogic.evaluateLanding(crow, Vec3.new(0, -5, -25), false, "Wire", false)
			assert(
				crowAutoBranch.outcome == "Perch",
				`Crow should auto-grip tree branches without feetExtended, got {crowAutoBranch.outcome}`
			)
			assert(pigeonNoFeet.outcome ~= "Perch", "Pigeon must still extend feet for branches")
			assert(
				crowWireNoFeet.outcome == "Bounce",
				"Crow auto-grip bonus is specific to tree branches"
			)
		end,
	},
}

local passed = 0
local failed = 0

for _, test in tests do
	local ok, err = pcall(test.fn)
	if ok then
		passed += 1
		print(`[PASS] {test.name}`)
	else
		failed += 1
		print(`[FAIL] {test.name}: {err}`)
	end
end

print(`\nResults: {passed} passed, {failed} failed`)

if failed > 0 then
	process.exit(1)
end

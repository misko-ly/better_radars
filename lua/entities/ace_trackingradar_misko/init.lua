AddCSLuaFile("cl_init.lua")
AddCSLuaFile("shared.lua")

include("shared.lua")


local function define_ent(...)
	DEFINE_BASECLASS( "ace_trackingradar" )
	--DEFINE_BASECLASS( "base_wire_entity" )

	--[[
	local cannot_init = false

	if not CFW_GetContraption then
		cannot_init = true
		MsgC(Color(255, 0, 0), "Missing \"Contraption Framework\", unable to initialize \"Better radars for ACE\"\n.")
	end

	if not ACE  then
		cannot_init = true
		MsgC(Color(255, 0, 0), "Missing ACE (Armored Combat Extended), unable to initialize \"Better radars for ACE\"\n.")
	end

	if cannot_init then
		return
	end
	]]

	local deg, acos = math.deg, math.acos
	local TraceHull = util.TraceHull
	local abs = math.abs
	local tableInsert = table.insert
	local mathHuge = math.huge

	local PDClutterSwitchDistance = 200 -- Switch to PD mode if ground clutter is closer than this distance (meters)
	local PDMinVelocity = 30 -- Minimum radial velocity (m/s) for targets to be picked up in PD mode


	local inaccuracy_factor_cvar = CreateConVar("ace_trackingradar_inaccuracy_factor", "0.1", {FCVAR_ARCHIVE}, "Sets the inaccuracy factor for Misko's modified ACE radars. 0.2 is on par with ACE's radars.")


	local LOSTraceData = {
		mask = MASK_SOLID_BRUSHONLY,
		mins = vector_origin,
		maxs = vector_origin,
	}

	local GCTraceData = {
		mask = bit.bor(MASK_WATER, MASK_SOLID_BRUSHONLY),
		mins = vector_origin,
		maxs = vector_origin,
	}

	local WaterTraceData = {
		mask = MASK_WATER,
		mins = vector_origin,
		maxs = vector_origin,
	}

	local function GetAngleBetweenVectors(v1, v2)
		return deg(acos(v1:Dot(v2)))
	end

	function ENT:Initialize()
		self.BaseClass.Initialize(self)
		MsgC(Color(0, 255, 150), "[Misko radars] ", Color(255, 255, 255), "creating misko tracking radar with innac:", inaccuracy_factor_cvar:GetFloat(), "\n")
	end

	local function SetConeParameters( Radar )
		Radar.ConeInducedGCTRSize    = Radar.ICone * 30
	end

	function MakeMiskoTrackingRadar(Owner, Pos, Angle, Id)
		MsgC(Color(0, 255, 150), "[Misko radars] ", Color(255, 255, 255), "making misko tracking radar with innac:", inaccuracy_factor_cvar:GetFloat(), "\n")


		if not Owner:CheckLimit("_ace_missileradar") then return false end

		Id = Id or "Large-TRACK"

		local radar = ACE.Weapons.Radars[Id]

		if not radar then return false end

		local Radar = ents.Create("ace_trackingradar_misko")
		if not IsValid(Radar) then return false end

		Radar:SetAngles(Angle)
		Radar:SetPos(Pos)

		Radar.Model = radar.model
		Radar.Weight = radar.weight
		Radar.ACFName = radar.name
		Radar.ICone = radar.viewcone	--Note: intentional. --Recorded initial cone
		Radar.Cone = Radar.ICone
		Radar.PowerID = radar.powerid
		Radar.ACEPoints		= radar.acepoints or 0.9

		Radar.InaccuracyMul = (0.035 * (Radar.ICone / 15) ^ 2) * 0.2
		Radar.DPLRFAC = 65 - (Radar.ICone / 2)

		Radar.OffBoreInaccFactor = radar.offborefactor
		Radar.Burnthrough = radar.burnthrough

		SetConeParameters(Radar)

		Radar.Id = Id
		Radar.Class = radar.class

		Radar:Spawn()

		Radar:CPPISetOwner(Owner)

		Radar:SetModelEasy(radar.model)
		Radar:SetActive(ACE_GetDefaultActiveInputState(Radar), true)

		Radar:SetNWString( "WireName", Radar.ACFName )

		Radar:UpdateOverlayText()

		Owner:AddCount( "_ace_missileradar", Radar )
		Owner:AddCleanup( "acemenu", Radar )

		return Radar

	end

	list.Set( "ACFCvars", "ace_trackingradar_misko", {"id"} )
	duplicator.RegisterEntityClass("ace_trackingradar_misko", MakeMiskoTrackingRadar, "Pos", "Angle", "Id" )


	function ENT:ScanForContraptions()
		local Owners = {}
		local Distances = {}
		local Positions = {}
		local Velocities = {}
		local IDs = {}
		self.AcquiredTargets		= {}

		local SelfContraption = self:CFW_GetContraption()
		local SelfPos = self:WorldSpaceCenter()
		local SelfForward = self:GetForward()
		local SearchCone = self.Cone
		local ConeClutterSize = self.ConeInducedGCTRSize
		GCTraceData.mins = Vector(-ConeClutterSize, -ConeClutterSize, -ConeClutterSize)
		GCTraceData.maxs = Vector(ConeClutterSize, ConeClutterSize, ConeClutterSize)

		--0-1x multiplier. Scales down burnthrough range based on fraction of radar cone used. 
		--1x at 5 degrees.
		--0.33x at max radar cone.
		--Intermittent values fall somewhere between the two.
		local BTFactor = 1 / (1 + (math.max(self.Cone - 5,0) / math.max(self.ICone - 5,1)) * 2)


		--Inaccuracy of radar per meter of range.
		local inaccuracy_factor = inaccuracy_factor_cvar:GetFloat()
		local BaseRadInaccuracy = 0.01 * 39.37 * inaccuracy_factor --0.01 meters per every meter. 4 meters @ 400m. 8 meters @ 100m.


		local CounterMeasures = ACE_Missile_GetFlaresInCone(SelfPos, SelfForward, self.Cone * 2)
		local CMCount = table.Count(CounterMeasures)

		for Contraption in pairs(CFW.Contraptions) do
			local Base = Contraption:GetACEBaseplate()
			if Contraption ~= SelfContraption and IsValid(Base) then
				local BasePos = Base:GetPos()
				local PosDiff = BasePos - SelfPos
				local BaseDistance = PosDiff:Length()
				local DirectionToTarget = PosDiff / BaseDistance
				local AngleFromTarget = GetAngleBetweenVectors(DirectionToTarget, SelfForward)
				local Owner = Base:CPPIGetOwner()
				BaseDistance = BaseDistance / 39.3701 --Used to normalize vector. Convert to meters for other calcs

				LOSTraceData.start = SelfPos
				LOSTraceData.endpos = BasePos

				--If not jammed 
				--OR
				--Burnthrough distance is greater than the current distrance to the target(In meters)
				local BurnThrough = self.IsJammed == 0 or (self.Burnthrough * BTFactor) / self.JamStrength >= BaseDistance

				if AngleFromTarget > SearchCone or not IsValid(Owner) or TraceHull(LOSTraceData).Hit or not BurnThrough then continue end

				--debugoverlay.Line(SelfPos, BasePos, 0.15, Color(0, 255, 0))

				GCTraceData.start = BasePos
				GCTraceData.endpos = BasePos + DirectionToTarget * 50000

				local GCTrace = TraceHull(GCTraceData)
				local GCTraceHitPos = GCTrace.HitPos


				local ClutterDistance
				if not GCTrace.HitSky then
					-- If the trace is starting in a solid, the ground is right behind/below the target
					ClutterDistance = GCTrace.StartSolid and 0 or (GCTraceHitPos:Distance(BasePos) / 39.3701)

					if (Contraption.totalMass or 0) > 20000 then --The contraption weighs more than 20 tons. About the weight of most planes. It is clearly a large target.
						WaterTraceData.start = BasePos + vector_up * 5000
						WaterTraceData.endpos = BasePos - vector_up * 5000
						local WaterTrace = TraceHull(WaterTraceData)
						if WaterTrace.Hit and abs(BasePos.z-WaterTrace.HitPos.z) < 250 then --Target is on the water. Assuming the target is large enough, makes radar returns easier to find.
							ClutterDistance = mathHuge
						end
					end
				else
					ClutterDistance = mathHuge
				end

				local BaseVelocityVector = Base:GetVelocity() / 39.3701

				local OutputPosition, ValidTarget
				
				if ClutterDistance < PDClutterSwitchDistance then -- PD mode
					debugoverlay.Line(BasePos, GCTraceHitPos, 0.15, Color(255, 0, 0))
					debugoverlay.Box(GCTraceHitPos, GCTraceData.mins, GCTraceData.maxs, 0.15, Color(255, 0, 0, 0))
					debugoverlay.Text(GCTraceHitPos, "Ground Clutter", 0.15)

					local RadialVelocity = BaseVelocityVector:Dot(DirectionToTarget)

					if abs(RadialVelocity) > PDMinVelocity then
						ValidTarget = true
					end
				else
					ValidTarget = true
				end

				if ValidTarget then
					local BaseInaccuracy = VectorRand() * BaseDistance * BaseRadInaccuracy * (1 + self.JamStrength / 2)
					local OffboreInaccuracy = 1 + (AngleFromTarget / self.ICone) * self.OffBoreInaccFactor


					if CMCount > 0 then
						BaseInaccuracy = BaseInaccuracy * 1.25
						OffboreInaccuracy = OffboreInaccuracy * 3 --Added to help countermeasures break locks. Radar that isn't aiming directly at the target will suffer accuracy penalties and have a harder time re-acquiring.
						local ratio = math.Rand(0,1)
						if ratio > 0.6 then
							local CM = CounterMeasures[math.random(1,CMCount)]
							local SigStrength = CM.RadarSig
							if SigStrength > 0.2 then
								BasePos = CM:GetPos()
								BaseInaccuracy = BaseInaccuracy * 2.25
							end
						end
					end

					OutputPosition = BasePos + BaseInaccuracy * OffboreInaccuracy

					local ContraptionIndex = ACE_GetContraptionIndex(Contraption)
					local InsertionIndex = ACE_GetBinaryInsertIndex(Distances, BaseDistance)

					tableInsert(Owners, InsertionIndex, Owner:Nick())
					tableInsert(Distances, InsertionIndex, BaseDistance) --If this becomes too intensive the SRC and TRK radar can be rewritten to use sqrt distance. Biggest issue will be refactoring inaccuracy.
					tableInsert(Positions, InsertionIndex, OutputPosition)
					tableInsert(Velocities, InsertionIndex, Base:GetVelocity())
					tableInsert(IDs, InsertionIndex, ContraptionIndex)
					tableInsert(self.AcquiredTargets, Base)

					debugoverlay.Line(SelfPos, OutputPosition, 0.15, Color(0, 255, 0))
				end
			end
		end

		--It's ugly I know. But it's simplified and doesn't copy the CFW table.
		if not self.FilterMissiles then
			for Missile in pairs(ACE.ActiveMissiles) do
				if IsValid(Missile) then
					local MissilePos = Missile:GetPos()
					local PosDiff = MissilePos - SelfPos
					local MissileDistance = PosDiff:Length()
					local DirectionToTarget = PosDiff / MissileDistance
					local AngleFromTarget = GetAngleBetweenVectors(DirectionToTarget, SelfForward)
					local Owner = Missile:CPPIGetOwner()
					MissileDistance = MissileDistance / 39.3701 --Used to normalize vector. Convert to meters for other calcs

					LOSTraceData.start = SelfPos
					LOSTraceData.endpos = MissilePos

					--If not jammed 
					--OR
					--Burnthrough distance is greater than the current distrance to the target(In meters)
					local BurnThrough = self.IsJammed == 0 or (self.Burnthrough * BTFactor) / self.JamStrength >= MissileDistance

					if AngleFromTarget > SearchCone or not IsValid(Owner) or TraceHull(LOSTraceData).Hit or not BurnThrough then continue end

					local InsertionIndex = ACE_GetBinaryInsertIndex(Distances, MissileDistance)

					tableInsert(Owners, InsertionIndex, Owner:Nick())
					tableInsert(Distances, InsertionIndex, MissileDistance) --If this becomes too intensive the SRC and TRK radar can be rewritten to use sqrt distance. Biggest issue will be refactoring inaccuracy.
					tableInsert(Positions, InsertionIndex, MissilePos)
					tableInsert(Velocities, InsertionIndex, Missile.Flight * 39.37)
					tableInsert(IDs, InsertionIndex, -Missile.MissileID)
					tableInsert(self.AcquiredTargets, Missile)

					debugoverlay.Line(SelfPos, MissilePos, 0.15, Color(255, 0, 140))
				end
			end
		end

		local TargetDetected = #Owners > 0
		self.TargetDetected = TargetDetected
		local OutputData = self.OutputData

		if TargetDetected then
			WireLib.TriggerOutput(self, "Detected", 1)
			WireLib.TriggerOutput(self, "Owner", Owners)
			WireLib.TriggerOutput(self, "Position", Positions)
			WireLib.TriggerOutput(self, "Velocity", Velocities)
			WireLib.TriggerOutput(self, "ID", IDs)

			OutputData.Detected = 1
			OutputData.Owner = Owners
			OutputData.Position = Positions
			OutputData.Velocity = Velocities
			OutputData.ID = IDs

			table.Merge(self.AcquiredTargets,CounterMeasures)

		else
			WireLib.TriggerOutput(self, "Detected", 0)
			WireLib.TriggerOutput(self, "Owner", {})
			WireLib.TriggerOutput(self, "Position", {})
			WireLib.TriggerOutput(self, "Velocity", {})
			WireLib.TriggerOutput(self, "ID", {})

			OutputData.Detected = 0
			OutputData.Owner = {}
			OutputData.Position = {}
			OutputData.Velocity = {}
			OutputData.ID = {}
		end

	end


	function ENT:Think()
		local curTime = CurTime()
		self:NextThink(curTime + self.ThinkDelay)

		if ACE.CurTime > self.NextLegalCheck then

			self.Legal, self.LegalIssues = ACE_CheckLegal(self, self.Model, math.Round(self.Weight,2), nil, true, true)
			self.NextLegalCheck = ACE.Legal.NextCheck(self.legal)

			local shouldBeActive = ACE_GetDefaultActiveInputState(self)

			if self.Active ~= shouldBeActive then
				self:SetActive(shouldBeActive)
			end

		end

		if self.Active and self.Legal then
			WireLib.TriggerOutput(self, "IsJammed", self.IsJammed)
			self.OutputData.IsJammed = self.IsJammed

			self:ScanForContraptions()
		end

		if self.LastStatusUpdate + self.StatusUpdateDelay < curTime then
			self:UpdateStatus()
			self.LastStatusUpdate = curTime
		end

		WireLib.TriggerOutput( self, "JamDirection", self.JamDir )
		self:UpdateOverlayText()

		if self.IsJammed ~= 0 and ACE.CurTime > self.NextJamCheck then
			self.NextJamCheck = ACE.CurTime + self.ResetJamDelay

			--Reset everything for next check
			self.IsJammed			= 0
			self.JamStrength		= 0
			self.JamDir				= vector_origin

		end

		return true --Needed for think delay override
	end

end



if ACE then
	define_ent()
else 
	time.Simple(0, define_ent)
end
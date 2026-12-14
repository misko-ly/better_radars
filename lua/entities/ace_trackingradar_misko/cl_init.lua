include("shared.lua")

local function define_ent(...)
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

	local ACE_GunInfoWhileSeated = CreateClientConVar("ace_gun_info_while_seated", 0, true, false)

	function ENT:Initialize()
		self.BaseClass.Initialize(self)
	end

	function ENT:Draw()
		local lply = LocalPlayer()
		local hideBubble = not ACE_GunInfoWhileSeated:GetBool() and IsValid(lply) and lply:InVehicle()

		self.BaseClass.DoNormalDraw(self, false, hideBubble)
		Wire_Render(self)

		if self.GetBeamLength and (not self.GetShowBeam or self:GetShowBeam()) then
			-- Every SENT that has GetBeamLength should draw a tracer. Some of them have the GetShowBeam boolean
			Wire_DrawTracerBeam( self, 1, self.GetBeamHighlight and self:GetBeamHighlight() or false )
		end
	end

end



if ACE then
	define_ent()
else 
	time.Simple(0, define_ent)
end
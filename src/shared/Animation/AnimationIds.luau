--!strict

--[[
	Test / placeholder animation asset IDs for the R6 skeleton. These are all
	public Roblox catalog animations and are meant to be replaced with the final
	project-specific set before shipping.
--]]

local AnimationIds = {
	Punch = "rbxassetid://204062532", -- Full Punch
	LightAttack = "rbxassetid://204062532", -- Full Punch
	HeavyAttack = "rbxassetid://218504594", -- Full Swing
	Block = "rbxassetid://125750544", -- Idle1Animation
	Dodge = "rbxassetid://125750702", -- JumpAnimation
	LongDash = "rbxassetid://125750702", -- JumpAnimation (placeholder, same as Dodge)
	Parry = "rbxassetid://125750618", -- Idle2Animation
	Technique1 = "rbxassetid://313762630", -- Levitate
	Technique2 = "rbxassetid://188632011", -- Spinner
	Technique3 = "rbxassetid://181526230", -- Faint
	Technique4 = "rbxassetid://179224234", -- Float Sit
}

table.freeze(AnimationIds)

return AnimationIds

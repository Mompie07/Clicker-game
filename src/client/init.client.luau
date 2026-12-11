--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
Shared:WaitForChild("Framework")
ReplicatedStorage:WaitForChild("Packages")

local Loader = require(Shared.Framework.Loader)

Loader.LoadChildren(script.Controllers)
Loader.Start()

local Players = game:GetService("Players")
local playerScripts = Players.LocalPlayer:WaitForChild("PlayerScripts")
playerScripts:SetAttribute("ClientLoaderStarted", true)
print("[Client] started")

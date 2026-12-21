--!nonstrict
-- Roblox's text and voice chat where the game's players are (src/roblox/Chat.luau), on Lune's
-- Roblox instances: the speakers' parts, their audio chain, and bubbles over them.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local T = require("../core/testkit")
local Instance, Enum, Vector3 = roblox.Instance, roblox.Enum, roblox.Vector3

local workspace = Instance.new("Folder")
local players = { list = {} }
local localPlayer = Instance.new("Folder")
localPlayer.Name = "Me"
local function player(user: number, voiced: boolean)
	local p = Instance.new("Folder")
	p.Name = tostring(user)
	if voiced then
		Instance.new("AudioDeviceInput").Parent = p
	end
	players.list[user] = p
	return p
end
local removing, received = {}, {}
local curves = {}
local bubbles = {}
local coreChat = nil
local services = {
	Players = {
		LocalPlayer = setmetatable({ UserId = 1 }, { __index = localPlayer }),
		GetPlayerByUserId = function(_, user)
			return players.list[user]
		end,
		PlayerRemoving = { Connect = function(_, fn) table.insert(removing, fn) end },
	},
	StarterGui = {
		SetCoreGuiEnabled = function(_, kind, on)
			if kind == Enum.CoreGuiType.Chat then
				coreChat = on
			end
		end,
	},
	TextChatService = {
		FindFirstChildOfClass = function()
			return nil
		end,
		MessageReceived = { Connect = function(_, fn) table.insert(received, fn) end },
		DisplayBubble = function(_, part, text)
			table.insert(bubbles, { part, text })
		end,
	},
}
local env = setmetatable({
	game = { GetService = function(_, name) return services[name] end },
	workspace = workspace,
	Instance = { new = function(class) return Instance.new(class) end },
	Vector3 = Vector3,
	Enum = Enum,
}, { __index = getfenv() })
local Chat = luau.load(fs.readFile("src/roblox/Chat.luau"), { debugName = "Chat", environment = env })()
Chat.unfaded = function(emitter) -- (Lune's emitters have no methods)
	curves[emitter] = true
end

T.section("text chat")
Chat.install({ text_chat = true, voice_chat = true })
T.eq(coreChat, true, "Roblox's chat window shows")

T.section("a speaker")
player(7, true)
Chat.speakerAt(7, Vector3.new(4, 8, 12), -6, 3000)
local anchor = workspace.Speakers["7"]
T.eq(anchor.Position, Vector3.new(4, 8, 12), "a part where they are")
T.ok(anchor.Anchored and not anchor.CanCollide and not anchor.CanQuery and anchor.Transparency == 1, "that is in nobody's way")
local fader, filter = anchor:FindFirstChildOfClass("AudioFader"), anchor:FindFirstChildOfClass("AudioFilter")
T.ok(math.abs(fader.Volume - 10 ^ (-6 / 20)) < 1e-4, "as loud as the game says")
T.ok(math.abs(filter.Frequency - 3000) < 1e-3, "muffled as the game says")
local into = nil
for _, w in filter:GetChildren() do
	if w:IsA("Wire") then into = w.SourceInstance end
end
T.eq(into, players.list[7]:FindFirstChildOfClass("AudioDeviceInput"), "their voice goes in")
local emitter = anchor:FindFirstChildOfClass("AudioEmitter")
T.ok(emitter ~= nil and curves[emitter], "and comes out there, no quieter far away")

T.section("a speaker without a voice yet")
player(8, false)
Chat.speakerAt(8, Vector3.new(0, 0, 0), 0, 20000)
T.eq(#workspace.Speakers["8"]:FindFirstChildOfClass("AudioFilter"):GetChildren(), 0, "nothing wired")
Instance.new("AudioDeviceInput").Parent = players.list[8]
Chat.speakerAt(8, Vector3.new(0, 0, 0), 0, 20000)
T.eq(#workspace.Speakers["8"]:FindFirstChildOfClass("AudioFilter"):GetChildren(), 1, "until they have one")

T.section("bubbles")
received[1]({ TextSource = { UserId = 7 }, Text = "hi" })
T.eq(bubbles[1], { anchor, "hi" }, "over the speaker")
received[1]({ TextSource = { UserId = 99 }, Text = "who?" })
T.eq(#bubbles, 1, "none for a player the game has not placed")

T.section("leaving")
removing[1]({ UserId = 7 })
T.eq(workspace.Speakers:FindFirstChild("7"), nil, "their part goes")

T.finish("chat_test")

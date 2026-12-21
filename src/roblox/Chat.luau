--!nonstrict
-- Roblox's own text and voice chat in a game that draws its players itself (they have no
-- Character). "roblox": {"text_chat": true, "voice_chat": true} of godotblox.json turns them on.
--
-- The game says where each player is and how loud their voice comes (the `Roblox` singleton's
-- speaker_at, every frame): their chat bubbles show over that point, and their voice comes from
-- it, at that volume (dB) through a low-pass filter at that frequency, panned as Roblox pans any
-- sound for the camera. Nothing else fades a voice with distance.
--
-- Voice needs voice chat turned on in the experience's settings, and players who may use it.
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local TextChatService = game:GetService("TextChatService")

local Chat = {}

-- (studs) a speaker's anchor: small, invisible, touching nothing
local ANCHOR_SIZE = 0.2
-- (Hz) the filter of a voice that nothing muffles
local OPEN_HZ = 20000
-- a curve that does not fade with distance (studs -> gain)
local FLAT = { [0] = 1, [100000] = 1 }

-- An emitter that does not fade with distance.
function Chat.unfaded(emitter)
	emitter:SetDistanceAttenuation(FLAT)
end

local speakers = {} -- user id -> {anchor, filter, fader, wired}
local folder = nil

local function speaker(user: number)
	local held = speakers[user]
	if held then
		return held
	end
	if folder == nil then
		folder = Instance.new("Folder")
		folder.Name = "Speakers"
		folder.Parent = workspace
	end
	local anchor = Instance.new("Part")
	anchor.Name = tostring(user)
	anchor.Anchored, anchor.CanCollide, anchor.CanQuery, anchor.CanTouch = true, false, false, false
	anchor.Transparency = 1
	anchor.Size = Vector3.one * ANCHOR_SIZE
	local emitter = Instance.new("AudioEmitter")
	Chat.unfaded(emitter)
	emitter.Parent = anchor
	local filter = Instance.new("AudioFilter")
	filter.FilterType = Enum.AudioFilterType.Lowpass24dB
	filter.Frequency = OPEN_HZ
	filter.Parent = anchor
	local fader = Instance.new("AudioFader")
	fader.Parent = anchor
	local function wire(from, to)
		local w = Instance.new("Wire")
		w.SourceInstance, w.TargetInstance = from, to
		w.Parent = to
	end
	wire(filter, fader)
	wire(fader, emitter)
	anchor.Parent = folder
	held = { anchor = anchor, filter = filter, fader = fader, wired = false }
	speakers[user] = held
	return held
end

-- A player's voice into their speaker, once Roblox gives them a voice.
local function connect(held, user: number)
	if held.wired or user == Players.LocalPlayer.UserId then
		return
	end
	local player = Players:GetPlayerByUserId(user)
	local input = player and player:FindFirstChildOfClass("AudioDeviceInput")
	if input then
		local w = Instance.new("Wire")
		w.SourceInstance, w.TargetInstance = input, held.filter
		w.Parent = held.filter
		held.wired = true
	end
end

-- Where a user speaks from (studs), how loud (dB) and up to what frequency (Hz).
function Chat.speakerAt(user: number, position: Vector3, volumeDb: number, cutoffHz: number)
	local held = speaker(user)
	held.anchor.Position = position
	held.fader.Volume = 10 ^ (volumeDb / 20)
	held.filter.Frequency = math.clamp(cutoffHz, 20, OPEN_HZ)
	connect(held, user)
	held.seen = os.clock()
end

-- A user whose player is gone.
function Chat.forget(user: number)
	local held = speakers[user]
	if held then
		held.anchor:Destroy()
		speakers[user] = nil
	end
end

-- On a client, after the game hid Roblox's interface.
function Chat.install(config)
	if config.text_chat then
		pcall(function()
			StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Chat, true)
		end)
		local bubbles = TextChatService:FindFirstChildOfClass("BubbleChatConfiguration")
		if bubbles then
			bubbles.Enabled = true
		end
		TextChatService.MessageReceived:Connect(function(message)
			local source = message.TextSource
			local held = source and speakers[source.UserId]
			if held and message.Text ~= "" then
				pcall(TextChatService.DisplayBubble, TextChatService, held.anchor, message.Text)
			end
		end)
	end
	Players.PlayerRemoving:Connect(function(player)
		Chat.forget(player.UserId)
	end)
end

return Chat

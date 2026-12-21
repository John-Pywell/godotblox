--!nonstrict
local input = game:GetService("UserInputService")
local sounds = game:GetService("SoundService")
local haptics = game:GetService("HapticService")
local Platform = require("../engine/core/Platform")
local Input = require("../engine/scene/Input")
local Keys = require("../engine/core/Keys")
local Hooks = require("../engine/core/Hooks")
local Display = require("./Display")
-- mouseAsTouch: Studio aid. The left mouse button acts as one finger.
local Devices = {mouseAsTouch=false}
-- The touch layer receives every finger on the screen (positions in screen pixels):
--   active                    true while fingers drive the game (mouse input is then ignored)
--   setActive(on)             another device took over (false) or a finger came back (true)
--   reset()                   forget every finger (focus lost, input blocked)
--   touchBegan(id, x, y)  touchMoved(id, x, y)  touchEnded(id, x, y)
-- The default layer makes the first finger the game's mouse, as Godot does with
-- emulate_mouse_from_touch: press and release are the left button, a drag is mouse motion.
-- A game with touch controls of its own (a stick, buttons) passes its layer to
-- Devices.setTouchLayer before Devices.connect.
local Touch = {active=false}
do
	local first,lastX,lastY
	function Touch.setActive(on) Touch.active=on end
	function Touch.reset()
		if first~=nil then
			first=nil
			Input.feed_mouse_button(1,false,lastX,lastY,false)
		end
	end
	function Touch.touchBegan(id,x,y)
		if first~=nil then return end
		first=id
		lastX,lastY=Display.pointer(Vector2.new(x,y))
		Input.feed_mouse_motion(lastX,lastY,0,0)
		Input.feed_mouse_button(1,true,lastX,lastY,false)
	end
	function Touch.touchMoved(id,x,y)
		if id~=first then return end
		local gx,gy=Display.pointer(Vector2.new(x,y))
		Input.feed_mouse_motion(gx,gy,gx-lastX,gy-lastY)
		lastX,lastY=gx,gy
	end
	function Touch.touchEnded(id,x,y)
		if id~=first then return end
		first=nil
		lastX,lastY=Display.pointer(Vector2.new(x,y))
		Input.feed_mouse_button(1,false,lastX,lastY,false)
	end
end
function Devices.setTouchLayer(layer)
	Touch=layer
end
local voices, rates, nativeLoops, music, gains = {}, {}, {}, {}, {}
-- Roblox plays a mono Sound at the centre with constant power, each speaker at 0.71 of its
-- Volume (measured from Studio's output: stereo at 1.01, Volume linear). Godot plays a mono
-- stream at full level on both channels. Without this, every mono voice and effect is 3 dB
-- under stereo music. The effects packed into
-- shared sound banks are regions of mono uploads (all nine banks measured at 0.71), so they
-- take the same gain whatever their source file's channels.
local MONO = math.sqrt(2)
-- A Sound started at a time position stays silent for its first ~50 ms while its clock
-- already runs (measured in Studio, new and reused Sounds alike: the first audible point
-- of an effect landed 46-56 ms into it), which cut off the attack of every effect. Effects
-- sit in sound banks with 0.125 s of silence on each side, so a one-shot from a bank starts
-- this much earlier, inside that silence.
local PREROLL = .06
local audioInfo
local function gainOf(path)
	if audioInfo == nil then audioInfo = (Platform.loadAsset and Platform.loadAsset("audio")) or false end
	local info = audioInfo and audioInfo[path]
	return if info and info.channels == 1 then MONO else 1
end
-- A new Sound loads its asset again, even one played a moment ago, and can start a frame
-- late or be stopped before it is heard. Dialogue restarts its voice on every vowel. Stopped
-- Sounds are kept, loaded, for the next play of the same asset: up to SPARE_EACH per asset
-- and SPARE_ALL in all.
local SPARE_EACH, SPARE_ALL = 4, 128
local spare, spareCount = {}, 0
local function recycle(voice)
	if voice.Parent == nil then return end
	local id = voice.SoundId
	local list = spare[id]
	if not list then list = {} spare[id] = list end
	-- One still loading is kept too: the next play of its asset gets it further along.
	if #list >= SPARE_EACH or spareCount >= SPARE_ALL then
		voice:Destroy()
		return
	end
	voice:Stop()
	voice.Looped = false
	voice.PlaybackRegionsEnabled = false
	voice.Name = "Spare"
	list[#list+1] = voice
	spareCount += 1
end
function Devices.keepSound(voice)
	if not voice or voice.SoundId == "" then
		if voice then voice:Destroy() end
		return
	end
	if voice.Parent == nil then voice.Parent = sounds end
	recycle(voice)
end
function Devices.preloadAudio(uris, copies, provider)
	local want = math.clamp(copies or 2, 1, SPARE_EACH)
	local batch, seen = {}, {}
	for _, uri in uris do
		if type(uri) ~= "string" or uri == "" or seen[uri] then continue end
		seen[uri] = true
		local have = if spare[uri] then #spare[uri] else 0
		for _ = have + 1, want do
			local voice = Instance.new("Sound")
			voice.SoundId = uri
			voice.Name = "Spare"
			voice.Parent = sounds
			batch[#batch+1] = voice
		end
	end
	if #batch == 0 then return {} end
	local cp = provider or game:GetService("ContentProvider")
	local ok = {}
	pcall(function()
		cp:PreloadAsync(batch, function(uri, status)
			if status == Enum.AssetFetchStatus.Success then ok[uri] = true end
		end)
	end)
	for _, voice in batch do recycle(voice) end
	return ok
end
local function newVoice(uri)
	local list = spare[uri]
	local voice = list and table.remove(list)
	if voice then
		spareCount -= 1
		return voice
	end
	voice = Instance.new("Sound")
	voice.SoundId = uri
	return voice
end
-- Mixer gains and mute/solo state are already applied by AudioServer.
local audio = {layout=function() end, deferSilent=true}
function audio.stop(id,natural)
	local voice = voices[id]
	if voice then
		voices[id],rates[id],nativeLoops[id],music[id],gains[id]=nil,nil,nil,nil,nil
		-- The device may start mixing after the engine starts its clock. A
		-- simulated end must not truncate short or high-pitched one-shots.
		if natural and voice.IsPlaying and not voice.Looped then
			local done = false
			local function finish()
				if done then return end
				done = true
				recycle(voice)
			end
			voice.Ended:Once(finish)
			-- Failed loads may never signal Ended.
			task.delay(2, finish)
		else
			recycle(voice)
		end
	end
end
function audio.update(id,volume,pitch,pan,bus)
	local voice = voices[id]
	if not voice then return end
	voice.Volume = math.clamp(volume*(1+math.abs(pan))*(gains[id] or 1),0,10)
	voice.PlaybackSpeed = math.clamp(pitch*(rates[id] or 1),.01,20)
	voice.Name = bus
end
function audio.playingMusic(id)
	local voice = music[id]
	if voice and voice.IsLoaded then return voice.IsPlaying end
	return nil
end
function audio.start(id,path,from,volume,pitch,pan,bus,loop,length)
	if string.sub(path,1,6)~="res://" then return end
	audio.stop(id)
	local key = string.sub(path,7)
	local voice = newVoice(Platform.contentUri(key))
	voices[id]=voice
	rates[id] = if Platform.audioRates then Platform.audioRates[key] else nil
	local region = Platform.audioRegions and Platform.audioRegions[key]
	gains[id] = if region then MONO else gainOf(path)
	local rate = rates[id] or 1
	local first = if region then region.Min else 0
	local last = if region then region.Max else length
	if loop and loop.mode=="forward" and last and last>first then
		-- The first pass includes the intro. Both ranges use asset seconds,
		-- independent of the player's animated pitch and global speed.
		if loop["end"]>0 then last=math.min(last, first+loop["end"]*rate) end
		local restart = first+loop.begin*rate
		if restart<first or restart>=last then restart=first end
		if region or restart>first or loop["end"]>0 then
			region=NumberRange.new(first,last)
			voice.PlaybackRegionsEnabled=true
			voice.PlaybackRegion=region
			voice.LoopRegion=NumberRange.new(restart,last)
		end
		nativeLoops[id]=true
	elseif region then
		-- Substituted samples can be longer than the original at their mapped rate.
		if not loop and length and length>0 then
			region=NumberRange.new(first,math.min(last,first+length*rate))
		end
		voice.PlaybackRegionsEnabled=true
		voice.PlaybackRegion=if loop then region else NumberRange.new(math.max(region.Min-PREROLL,0),region.Max)
		voice.LoopRegion=region
	elseif not loop and Hooks.music and Hooks.music(path) then
		music[id]=voice
	end
	voice.Looped = loop~=nil
	voice.Parent = sounds
	audio.update(id,volume,pitch,pan,bus)
	voice.TimePosition = if region then math.clamp(region.Min+from*(rates[id] or 1)-(if loop then 0 else PREROLL),voice.PlaybackRegion.Min,region.Max) else from
	voice:Play()
end
function audio.pause(id,paused)
	local voice = voices[id]
	if voice then
		if paused then voice:Pause() else voice:Resume() end
	end
end
function audio.seek(id,t)
	-- Only simulated wraps arrive here. Explicit player seeks start a new voice.
	if nativeLoops[id] then return end
	local voice = voices[id]
	if not voice then return end
	local region = voice.PlaybackRegionsEnabled and voice.PlaybackRegion
	voice.TimePosition = if region then math.clamp(region.Min+t*(rates[id] or 1),region.Min,region.Max) else t
end
Platform.audio=audio

local buttons = {ButtonA=0,ButtonB=1,ButtonX=2,ButtonY=3,ButtonSelect=4,ButtonStart=6,
	ButtonL3=7,ButtonR3=8,ButtonL1=9,ButtonR1=10,DPadUp=11,DPadDown=12,DPadLeft=13,DPadRight=14}
local remap = {Return="Enter",KeypadEnter="Kp Enter",LeftControl="Ctrl",RightControl="Ctrl",
	LeftShift="Shift",RightShift="Shift",LeftAlt="Alt",RightAlt="Alt",Backquote="QuoteLeft",Tilde="QuoteLeft"}
local mouse = {MouseButton1=1,MouseButton2=2,MouseButton3=3}
local held = {}
-- What each key that is down was taken for when it went down (Hooks.keys): its release is the same key's.
local sent = {}
-- Each finger keeps one InputObject from press to release. The keys must be
-- strong: Roblox caches an InputObject's userdata weakly, so a weak key is
-- collected during a long hold and the finger's later events, its release
-- included, arrive as a new userdata that is not found. The stick then stays
-- held for good and no new finger can take it.
local fingers = {}
local fingerCount = 0
local lastTouch = -10
function Devices.block()
	Devices.blocked=true
	table.clear(held)
	table.clear(sent)
	table.clear(fingers)
	Touch.reset()
	Input.Input.release_pressed_events()
end
-- Keys and buttons held down when input comes back. The press that closed
-- an overlay drawn outside the game is still being dispatched: the game must
-- not see it as a new press, or its menu reopens what was closed.
local stale = {}
function Devices.unblock()
	Devices.blocked=false
	table.clear(stale)
	for _,k in input:GetKeysPressed() do stale[k.KeyCode.Name]=true end
	for _,gamepad in input:GetConnectedGamepads() do
		for _,state in input:GetGamepadState(gamepad) do
			if state.UserInputState==Enum.UserInputState.Begin then stale[state.KeyCode.Name]=true end
		end
	end
end
local MOUSE_FINGER = "mouse"
local function finger(e,pressed,processed)
	local p=e.Position
	if pressed then
		if Devices.blocked or processed or input:GetFocusedTextBox() then return end
		lastTouch=os.clock()
		fingerCount+=1
		fingers[e]=fingerCount
		Touch.setActive(true)
		Touch.touchBegan(fingerCount,p.X,p.Y)
	elseif fingers[e] then
		local id=fingers[e]
		fingers[e]=nil
		Touch.touchEnded(id,p.X,p.Y)
	end
end
-- Ends any finger whose release never reached InputEnded.
local ENDED = {End=true,Cancel=true}
function Devices.sweep()
	for e,id in fingers do
		if e~=MOUSE_FINGER and ENDED[e.UserInputState.Name] then
			fingers[e]=nil
			Touch.touchEnded(id,e.Position.X,e.Position.Y)
		end
	end
end
local function joyId(gamepad)
	return (tonumber(string.match(gamepad.Name,"Gamepad(%d+)")) or 1)-1
end
local function handle(e,pressed,processed)
	local kind,key=e.UserInputType,e.KeyCode
	if kind==Enum.UserInputType.Touch then return finger(e,pressed,processed) end
	if Devices.mouseAsTouch and kind==Enum.UserInputType.MouseButton1 then
		local p=e.Position
		if pressed then
			if Devices.blocked or processed then return end
			fingers[MOUSE_FINGER]=true
			Touch.setActive(true)
			Touch.touchBegan(MOUSE_FINGER,p.X,p.Y)
		elseif fingers[MOUSE_FINGER] then
			fingers[MOUSE_FINGER]=nil
			Touch.touchEnded(MOUSE_FINGER,p.X,p.Y)
		end
		return
	end
	if Devices.blocked then return end
	if stale[key.Name] then
		if not pressed then stale[key.Name]=nil end
		return
	end
	if pressed and (processed or input:GetFocusedTextBox()) then return end
	local name=key.Name
	-- Another device took over from the touch screen. Some devices also
	-- report a tap as a mouse click, so a click right after a touch is not one.
	if pressed and Touch.active and (kind==Enum.UserInputType.Keyboard or buttons[name]
		or (mouse[kind.Name] and os.clock()-lastTouch>.5)) then
		Touch.setActive(false)
	end
	if kind==Enum.UserInputType.Keyboard then
		if name=="Escape" then return end -- reserved by Roblox
		local as = sent[name]
		if pressed and not as then
			as = Input.key_stands_for(name)
		end
		sent[name] = if pressed then as else nil
		if as==nil then return end
		local code = Keys.findKeycode(remap[as] or as)
		if code==0 or code==8388607 then
			if key.Value>=32 and key.Value<=126 then code = key.Value else return end
		end
		local echo=held[code]~=nil
		if not pressed and not echo then return end
		held[code] = pressed or nil
		local shift = input:IsKeyDown(Enum.KeyCode.LeftShift) or input:IsKeyDown(Enum.KeyCode.RightShift)
		local ctrl = input:IsKeyDown(Enum.KeyCode.LeftControl) or input:IsKeyDown(Enum.KeyCode.RightControl)
		local alt = input:IsKeyDown(Enum.KeyCode.LeftAlt) or input:IsKeyDown(Enum.KeyCode.RightAlt)
		local unicode = if pressed then Keys.typed(code,shift) else 0
		Input.feed_key(code,code,pressed,pressed and echo,unicode,shift,ctrl,alt,false)
	elseif mouse[kind.Name] then
		if Touch.active then return end
		local x,y=Display.pointer(e.Position)
		Input.feed_mouse_motion(x,y,0,0)
		Input.feed_mouse_button(mouse[kind.Name],pressed,x,y,false)
	elseif buttons[name] then
		Input.feed_joy_button(joyId(kind),buttons[name],pressed)
	elseif not pressed and (name=="ButtonL2" or name=="ButtonR2") then
		Input.feed_joy_axis(joyId(kind),if name=="ButtonL2" then 4 else 5,0)
	elseif not pressed and (name=="Thumbstick1" or name=="Thumbstick2") then
		-- A stick that snaps back ends without a last change to the centre.
		local axis=if name=="Thumbstick1" then 0 else 2
		Input.feed_joy_axis(joyId(kind),axis,0)
		Input.feed_joy_axis(joyId(kind),axis+1,0)
	end
end
local function changed(e)
	if Devices.blocked then return end
	local k,p=e.UserInputType.Name,e.Position
	local name=e.KeyCode.Name
	if k=="Touch" then
		local id=fingers[e]
		if id then
			lastTouch=os.clock()
			Touch.touchMoved(id,p.X,p.Y)
		end
	elseif k=="MouseMovement" and Devices.mouseAsTouch then
		if fingers[MOUSE_FINGER] then Touch.touchMoved(MOUSE_FINGER,p.X,p.Y) end
	elseif k=="MouseMovement" then
		-- The touch layer owns the game's pointer while fingers drive it.
		if Touch.active then return end
		local x,y=Display.pointer(p)
		local oldX,oldY=Display.pointer(p-e.Delta)
		Input.feed_mouse_motion(x,y,x-oldX,y-oldY)
	elseif k=="MouseWheel" then
		Touch.setActive(false)
		local x,y=Display.pointer(p)
		local index=if p.Z>0 then 4 else 5
		Input.feed_mouse_button(index,true,x,y,false)
		Input.feed_mouse_button(index,false,x,y,false)
	elseif name=="Thumbstick1" or name=="Thumbstick2" then
		if Touch.active then
			-- A resting stick still reports small values.
			if math.abs(p.X)<.3 and math.abs(p.Y)<.3 then return end
			Touch.setActive(false)
		end
		local axis=if name=="Thumbstick1" then 0 else 2
		Input.feed_joy_axis(joyId(e.UserInputType),axis,p.X)
		Input.feed_joy_axis(joyId(e.UserInputType),axis+1,-p.Y)
	elseif name=="ButtonL2" or name=="ButtonR2" then
		Input.feed_joy_axis(joyId(e.UserInputType),if name=="ButtonL2" then 4 else 5,p.Z)
	end
end
local function vibration(device,weak,strong)
	local pad=Enum.UserInputType["Gamepad"..(device+1)]
	if pad and haptics:IsVibrationSupported(pad) then
		haptics:SetMotor(pad,Enum.VibrationMotor.Small,weak)
		haptics:SetMotor(pad,Enum.VibrationMotor.Large,strong)
	end
end
Platform.input = {
	touch=input.TouchEnabled,
	setMouseMode=function(mode)
		input.MouseIconEnabled=mode==0 or mode==3
		-- (captured: it stays put, and only how far it moved is told)
		input.MouseBehavior=if mode==2 then Enum.MouseBehavior.LockCenter else Enum.MouseBehavior.Default
	end,
	vibrate=vibration,stopVibration=function(d) vibration(d,0,0) end,
}
function Devices.connect()
	input.InputBegan:Connect(function(e,p) handle(e,true,p) end)
	input.InputEnded:Connect(function(e) handle(e,false,false) end)
	input.InputChanged:Connect(changed)
	input.WindowFocusReleased:Connect(function()
		table.clear(held)
		table.clear(fingers)
		Touch.reset()
		Input.Input.release_pressed_events()
	end)
	-- A phone or tablet with nothing else attached starts on touch. Any
	-- other device switches on its first input, and back on the first touch.
	if input.TouchEnabled and not input.KeyboardEnabled and not input.MouseEnabled and not input.GamepadEnabled then
		Touch.setActive(true)
	end
	local function connected(pad) Input.feed_joy_connection(joyId(pad),true,"Xbox Controller") end
	input.GamepadConnected:Connect(connected)
	input.GamepadDisconnected:Connect(function(pad) Input.feed_joy_connection(joyId(pad),false,"") end)
	for _,pad in input:GetConnectedGamepads() do connected(pad) end
end
return Devices

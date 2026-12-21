--!nonstrict
-- Engine singletons that are plain function tables (scripts call them with dot syntax:
-- `G.OS.has_feature("x")`): Engine, OS, Time, DisplayServer, RenderingServer, ProjectSettings,
-- ClassDB, Performance, TranslationServer. Input / InputMap / AudioServer / ResourceLoader live
-- in their own modules.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Platform = require("../core/Platform")
local GD = require("../core/GD")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Threads = require("./Threads")
local Geometry2D = require("./Geometry2D")
local Geometry3D = require("./Geometry3D")

local vcreate = vector.create
local G = GD.G

local ERR_UNAVAILABLE = 2
local LOCAL_ADDRESS = "127.0.0.1"

local S = {}

---------------------------------------------------------------------------------------------
-- Engine
---------------------------------------------------------------------------------------------
local Engine = {}
S.Engine = Engine
Engine.max_fps = 0
Engine.physics_ticks_per_second = 60
Engine.max_physics_steps_per_frame = 8
Engine.physics_jitter_fix = 0.5
Engine.time_scale = 1
Engine.print_error_messages = true
Engine._tree = nil
Engine._fps = 60
Engine._singletons = {}

function Engine.is_editor_hint(): boolean
	return false
end

function Engine.has_singleton(name: string): boolean
	return Engine._singletons[name] ~= nil
end

function Engine.get_singleton(name: string)
	return Engine._singletons[name]
end

function Engine.register_singleton(name: string, obj)
	Engine._singletons[name] = obj
end

function Engine.get_singleton_list()
	local out = Array.new()
	for k in Engine._singletons do
		out:append(k)
	end
	return out
end

function Engine.get_main_loop()
	return Engine._tree
end

function Engine.get_frames_drawn(): number
	local t = Engine._tree
	return t and t._frames or 0
end

function Engine.get_process_frames(): number
	local t = Engine._tree
	return t and t._frames or 0
end

function Engine.get_physics_frames(): number
	local t = Engine._tree
	return t and t._physFrames or 0
end

function Engine.get_frames_per_second(): number
	return Engine._fps
end

function Engine.get_physics_interpolation_fraction(): number
	return 0
end

function Engine.is_in_physics_frame(): boolean
	local t = Engine._tree
	return t ~= nil and t._inPhysics
end

function Engine.get_version_info()
	local d = Dictionary.new()
	d.major = 4
	d.minor = 5
	d.patch = 0
	d.hex = 0x040500
	d.status = "stable"
	d.build = "roblox"
	d.string = "4.5-stable (Roblox port)"
	return d
end

-- (the file that Godot's Movie Maker mode records to)
function Engine.get_write_movie_path(): string
	return ""
end

function Engine.get_architecture_name(): string
	return "luau"
end

function Engine.is_embedded_in_editor(): boolean
	return false
end

function Engine.get_license_text(): string
	return ""
end

---------------------------------------------------------------------------------------------
-- OS
---------------------------------------------------------------------------------------------
local OS = {}
S.OS = OS
OS.low_processor_usage_mode = false
OS._env = {}
-- Feature tags of this build, as OS.has_feature reports them. A game adds its own
-- (OS._features.demo = true) before Main.boot.
OS._features = {
	roblox = true,
	template = true,
	release = true,
}

function OS.has_feature(tag: string): boolean
	return OS._features[tag] == true
end

function OS.get_name(): string
	return "Roblox"
end

function OS.get_distribution_name(): string
	return "Roblox"
end

function OS.get_version(): string
	return ""
end

function OS.get_model_name(): string
	return "GenericDevice"
end

function OS.get_cmdline_args()
	return Array.new()
end

-- The arguments after "--" on a Godot command line: Platform.userArgs (a list of strings)
-- when the platform has any.
function OS.get_cmdline_user_args()
	local args = Platform.userArgs
	if args then
		return Array.from(args, #args)
	end
	return Array.new()
end

function OS.get_environment(name: string): string
	return OS._env[name] or ""
end

function OS.has_environment(name: string): boolean
	return OS._env[name] ~= nil
end

function OS.set_environment(name: string, value: string)
	OS._env[name] = value
end

function OS.unset_environment(name: string)
	OS._env[name] = nil
end

function OS.shell_open(uri: string): number
	local f = Platform.openUrl
	if f then
		f(uri)
		return 0
	end
	return 1
end

function OS.get_locale(): string
	return Platform.locale or "en"
end

function OS.get_locale_language(): string
	local l = Platform.locale or "en"
	return string.match(l, "^(%a+)") or "en"
end

function OS.is_debug_build(): boolean
	return Platform.studio == true
end

function OS.get_user_data_dir(): string
	return "user://"
end

function OS.get_executable_path(): string
	return ""
end

function OS.get_unique_id(): string
	return ""
end

function OS.get_processor_count(): number
	return 1
end

function OS.get_processor_name(): string
	return ""
end

function OS.get_static_memory_usage(): number
	return math.floor(gcinfo() * 1024)
end

function OS.get_ticks_msec(): number
	return math.floor(Platform.clock() * 1000)
end

function OS.get_ticks_usec(): number
	return math.floor(Platform.clock() * 1000000)
end

function OS.get_unix_time(): number
	return math.floor(Platform.unixTime())
end

function OS.delay_msec(_ms) end

function OS.delay_usec(_us) end

function OS.is_stdout_verbose(): boolean
	return false
end

function OS.is_userfs_persistent(): boolean
	return true
end

function OS.request_permissions(): boolean
	return true
end

function OS.alert(text: string, _title)
	Platform.warn(tostring(text))
end

function OS.crash(message: string)
	error(message, 2)
end

function OS.kill(_pid): number
	return 1
end

function OS.execute(_path, _args): number
	return -1
end

function OS.create_process(_path, _args): number
	return -1
end

-- [the pipes and the id of the process]: none, as when Godot cannot start it.
function OS.execute_with_pipe(_path, _args, _blocking: boolean?)
	return Dictionary.new()
end

function OS.is_process_running(_pid: number): boolean
	return false
end

function OS.get_process_exit_code(_pid: number): number
	return -1
end

-- The player's folders (OS.SystemDir) are out of a script's reach.
function OS.get_system_dir(_dir: number, _shared: boolean?): string
	return ""
end

function OS.get_process_id(): number
	return 0
end

function OS.is_keycode_unicode(code: number): boolean
	return code > 0 and code < 0x400000
end

-- OS.get_keycode_string / find_keycode_from_string are installed by scene/Input.luau

---------------------------------------------------------------------------------------------
-- Time
---------------------------------------------------------------------------------------------
local Time = {}
S.Time = Time
Time.MONTH_JANUARY = 1
Time.MONTH_DECEMBER = 12
Time.WEEKDAY_SUNDAY = 0
Time.WEEKDAY_SATURDAY = 6

function Time.get_ticks_msec(): number
	return math.floor(Platform.clock() * 1000)
end

function Time.get_ticks_usec(): number
	return math.floor(Platform.clock() * 1000000)
end

function Time.get_unix_time_from_system(): number
	return Platform.unixTime()
end

local function dateDict(t: number, withDate: boolean, withTime: boolean)
	local d = os.date("!*t", math.floor(t))
	local out = Dictionary.new()
	if withDate then
		out.year = d.year
		out.month = d.month
		out.day = d.day
		out.weekday = d.wday - 1
	end
	if withTime then
		out.hour = d.hour
		out.minute = d.min
		out.second = d.sec
	end
	return out
end

function Time.get_datetime_dict_from_unix_time(t: number)
	return dateDict(t, true, true)
end

function Time.get_date_dict_from_unix_time(t: number)
	return dateDict(t, true, false)
end

function Time.get_time_dict_from_unix_time(t: number)
	return dateDict(t, false, true)
end

function Time.get_datetime_dict_from_system(_utc: boolean?)
	return dateDict(Platform.unixTime(), true, true)
end

function Time.get_date_dict_from_system(_utc: boolean?)
	return dateDict(Platform.unixTime(), true, false)
end

function Time.get_time_dict_from_system(_utc: boolean?)
	return dateDict(Platform.unixTime(), false, true)
end

local function pad2(n: number): string
	return string.format("%02d", n)
end

function Time.get_datetime_string_from_unix_time(t: number, useSpace: boolean?): string
	local d = os.date("!*t", math.floor(t))
	return string.format("%04d-%s-%s%s%s:%s:%s", d.year, pad2(d.month), pad2(d.day), useSpace and " " or "T", pad2(d.hour), pad2(d.min), pad2(d.sec))
end

function Time.get_date_string_from_unix_time(t: number): string
	local d = os.date("!*t", math.floor(t))
	return string.format("%04d-%s-%s", d.year, pad2(d.month), pad2(d.day))
end

function Time.get_time_string_from_unix_time(t: number): string
	local d = os.date("!*t", math.floor(t))
	return string.format("%s:%s:%s", pad2(d.hour), pad2(d.min), pad2(d.sec))
end

function Time.get_datetime_string_from_system(_utc: boolean?, useSpace: boolean?): string
	return Time.get_datetime_string_from_unix_time(Platform.unixTime(), useSpace)
end

function Time.get_date_string_from_system(_utc: boolean?): string
	return Time.get_date_string_from_unix_time(Platform.unixTime())
end

function Time.get_time_string_from_system(_utc: boolean?): string
	return Time.get_time_string_from_unix_time(Platform.unixTime())
end

function Time.get_unix_time_from_datetime_dict(d): number
	return os.time({
		year = d.year or 1970,
		month = d.month or 1,
		day = d.day or 1,
		hour = d.hour or 0,
		min = d.minute or 0,
		sec = d.second or 0,
	})
end

function Time.get_time_zone_from_system()
	local d = Dictionary.new()
	d.bias = 0
	d.name = "UTC"
	return d
end

---------------------------------------------------------------------------------------------
-- DisplayServer / RenderingServer
---------------------------------------------------------------------------------------------
local DisplayServer = {}
S.DisplayServer = DisplayServer
DisplayServer.WINDOW_MODE_WINDOWED = 0
DisplayServer.WINDOW_MODE_MINIMIZED = 1
DisplayServer.WINDOW_MODE_MAXIMIZED = 2
DisplayServer.WINDOW_MODE_FULLSCREEN = 3
DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN = 4
DisplayServer.VSYNC_DISABLED = 0
DisplayServer.VSYNC_ENABLED = 1
DisplayServer.VSYNC_ADAPTIVE = 2
DisplayServer.VSYNC_MAILBOX = 3
DisplayServer.MOUSE_MODE_VISIBLE = 0
DisplayServer.MOUSE_MODE_HIDDEN = 1
DisplayServer.MOUSE_MODE_CAPTURED = 2
DisplayServer.MOUSE_MODE_CONFINED = 3
DisplayServer.MOUSE_MODE_CONFINED_HIDDEN = 4
DisplayServer.SCREEN_OF_MAIN_WINDOW = -1
DisplayServer._mode = 0
DisplayServer._vsync = 1
DisplayServer._screenSize = vcreate(1920, 1080, 0)
DisplayServer._windowSize = vcreate(1152, 648, 0)

function DisplayServer.screen_get_size(_screen: number?)
	local r = Platform.render
	if r and r.screenSize then
		return r.screenSize()
	end
	return DisplayServer._screenSize
end

function DisplayServer.screen_get_usable_rect(_screen: number?)
	return Types.Rect2.new(Types.V2.ZERO, DisplayServer.screen_get_size())
end

function DisplayServer.screen_get_refresh_rate(_screen: number?): number
	return 60
end

function DisplayServer.screen_get_dpi(_screen: number?): number
	return 96
end

function DisplayServer.screen_get_scale(_screen: number?): number
	return 1
end

function DisplayServer.get_screen_count(): number
	return 1
end

function DisplayServer.window_get_current_screen(_window: number?): number
	return 0
end

function DisplayServer.window_set_mode(mode: number, _window: number?)
	DisplayServer._mode = mode
	local r = Platform.render
	if r and r.setFullscreen then
		r.setFullscreen(mode == 3 or mode == 4)
	end
end

function DisplayServer.window_get_mode(_window: number?): number
	return DisplayServer._mode
end

function DisplayServer.window_set_size(size, _window: number?)
	DisplayServer._windowSize = size
end

function DisplayServer.window_get_size(_window: number?)
	local r = Platform.render
	if r and r.screenSize then
		return r.screenSize()
	end
	return DisplayServer._windowSize
end

function DisplayServer.window_set_position(_pos, _window: number?) end

function DisplayServer.window_get_position(_window: number?)
	return Types.V2.ZERO
end

function DisplayServer.window_set_title(_title: string, _window: number?) end

function DisplayServer.window_set_vsync_mode(mode: number, _window: number?)
	DisplayServer._vsync = mode
end

function DisplayServer.window_get_vsync_mode(_window: number?): number
	return DisplayServer._vsync
end

function DisplayServer.window_set_flag(_flag, _enabled, _window) end

function DisplayServer.window_get_flag(_flag, _window): boolean
	return false
end

function DisplayServer.window_is_focused(_window): boolean
	return true
end

function DisplayServer.window_can_draw(_window): boolean
	return true
end

function DisplayServer.mouse_set_mode(mode: number)
	local input = rawget(G, "Input")
	if input and input.set_mouse_mode then
		input.set_mouse_mode(mode)
	end
end

function DisplayServer.mouse_get_mode(): number
	local input = rawget(G, "Input")
	return input and input._mouseMode or 0
end

function DisplayServer.mouse_get_position()
	local input = rawget(G, "Input")
	return input and input._screenMouse or Types.V2.ZERO
end

function DisplayServer.get_name(): string
	return "roblox"
end

local FEATURE_CLIPBOARD, FEATURE_VIRTUAL_KEYBOARD = 5, 6
function DisplayServer.has_feature(feature: number): boolean
	if feature == FEATURE_VIRTUAL_KEYBOARD then
		local i = Platform.input
		return i ~= nil and i.showKeyboard ~= nil
	end
	return feature == FEATURE_CLIPBOARD
end

function DisplayServer.is_touchscreen_available(): boolean
	local i = Platform.input
	return i ~= nil and i.touch == true
end

-- A clipboard of the game's own: Roblox gives scripts no access to the player's.
local clipboard = ""

function DisplayServer.clipboard_set(text: string)
	clipboard = text
end

function DisplayServer.clipboard_get(): string
	return clipboard
end

function DisplayServer.clipboard_has(): boolean
	return clipboard ~= ""
end

-- virtual_keyboard_show(existing_text = "", position = Rect2(), type = DEFAULT, max_length = -1,
-- cursor_start = -1, cursor_end = -1)
function DisplayServer.virtual_keyboard_show(text: string?, rect: any?, kind: number?, maxLength: number?, from: number?, to: number?)
	local i = Platform.input
	if i and i.showKeyboard then
		i.showKeyboard(text or "", rect, kind or 0, maxLength or -1, from or -1, to or -1)
	end
end

function DisplayServer.virtual_keyboard_hide()
	local i = Platform.input
	if i and i.hideKeyboard then
		i.hideKeyboard()
	end
end

-- What the key at a place of a US keyboard gives on the player's own: the platform tells keys
-- apart by place alone, so the same one.
function DisplayServer.keyboard_get_keycode_from_physical(key: number): number
	return key
end
DisplayServer.keyboard_get_label_from_physical = DisplayServer.keyboard_get_keycode_from_physical

function DisplayServer.tts_is_speaking(): boolean
	return false
end

local RenderingServer = {}
S.RenderingServer = RenderingServer
RenderingServer._clearColor = Types.Color.new(0.3, 0.3, 0.3, 1)

function RenderingServer.set_default_clear_color(c)
	RenderingServer._clearColor = c
end

function RenderingServer.get_default_clear_color()
	return RenderingServer._clearColor
end

function RenderingServer.get_rendering_device()
	return nil
end

-- Emitted around the drawing of every frame (Main.frame), also when there is nothing to draw on.
RenderingServer.frame_pre_draw = Signal.new(RenderingServer, "frame_pre_draw")
RenderingServer.frame_post_draw = Signal.new(RenderingServer, "frame_post_draw")

-- There is one thread, as in a Godot project without a render thread of its own: what is meant
-- for that thread runs at once.
function RenderingServer.call_on_render_thread(callable)
	Signal.Callable.invoke(callable)
end

function RenderingServer.is_on_render_thread(): boolean
	return true
end

-- Times that no platform measures.
function RenderingServer.viewport_set_measure_render_time(_viewport, _on: boolean) end

function RenderingServer.viewport_get_measured_render_time_cpu(_viewport): number
	return 0
end

function RenderingServer.viewport_get_measured_render_time_gpu(_viewport): number
	return 0
end

function RenderingServer.get_frame_setup_time_cpu(): number
	return 0
end

function RenderingServer.force_draw(...) end

function RenderingServer.force_sync() end

function RenderingServer.get_video_adapter_name(): string
	return "Roblox"
end

function RenderingServer.get_video_adapter_vendor(): string
	return "Roblox"
end

function RenderingServer.get_current_rendering_driver_name(): string
	return ""
end

-- What scripts asked of an instance (what VisualInstance3D.get_instance gives) beyond its node's
-- properties: {[flag] = on} by instance, for a back end that has a use for one.
RenderingServer._instanceFlags = setmetatable({}, { __mode = "k" })

function RenderingServer.instance_geometry_set_flag(instance, flag: number, on: boolean)
	local flags = RenderingServer._instanceFlags[instance]
	if flags == nil then
		flags = {}
		RenderingServer._instanceFlags[instance] = flags
	end
	flags[flag] = on
end

function RenderingServer.get_rendering_info(_info): number
	return 0
end

function RenderingServer.global_shader_parameter_set(_name, _value) end

function RenderingServer.global_shader_parameter_get(_name)
	return nil
end

---------------------------------------------------------------------------------------------
-- ProjectSettings
---------------------------------------------------------------------------------------------
local ProjectSettings = {}
S.ProjectSettings = ProjectSettings
ProjectSettings._data = nil
ProjectSettings._overrides = {}
ProjectSettings._removed = {} -- settings that a script took away: { [name] = true }
ProjectSettings._initial = {} -- what they go back to: { [name] = value }

function ProjectSettings._load(data)
	ProjectSettings._data = data
end

local function lookup(name: string)
	local o = ProjectSettings._overrides[name]
	if o ~= nil then
		return o
	elseif ProjectSettings._removed[name] then
		return nil
	end
	local data = ProjectSettings._data
	if not data then
		return nil
	end
	local section, key = string.match(name, "^([^/]+)/(.+)$")
	if not section then
		local s = data.sections[""]
		return s and s[name]
	end
	local s = data.sections[section]
	return s and s[key]
end

function ProjectSettings.get_setting(name: string, default)
	local v = lookup(name)
	if v == nil then
		return default
	end
	return v
end

function ProjectSettings.get_setting_with_override(name: string)
	return lookup(name)
end

function ProjectSettings.has_setting(name: string): boolean
	return lookup(name) ~= nil
end

-- (null takes the setting away)
function ProjectSettings.set_setting(name: string, value)
	ProjectSettings._overrides[name] = value
	ProjectSettings._removed[name] = value == nil or nil
	if value == nil then
		ProjectSettings._initial[name] = nil
	end
end

local function exists(name: string): boolean
	if lookup(name) == nil then
		Signal.reportError("Request for nonexistent project setting: '" .. name .. "'.", "")
		return false
	end
	return true
end

function ProjectSettings.clear(name: string)
	if exists(name) then
		ProjectSettings.set_setting(name, nil)
	end
end

function ProjectSettings.set_initial_value(name: string, value)
	if exists(name) then
		ProjectSettings._initial[name] = Variant.duplicate(value)
	end
end

function ProjectSettings.property_can_revert(name: string): boolean
	return lookup(name) ~= nil
end

-- null for a setting that nobody gave an initial value.
function ProjectSettings.property_get_revert(name: string)
	return Variant.duplicate(ProjectSettings._initial[name])
end

-- What only the editor's list of settings is about.
function ProjectSettings.add_property_info(_hint) end

function ProjectSettings.set_as_basic(_name: string, _basic: boolean) end

function ProjectSettings.set_as_internal(_name: string, _internal: boolean) end

function ProjectSettings.set_restart_if_changed(_name: string, _restart: boolean) end

function ProjectSettings.globalize_path(path: string): string
	return path
end

function ProjectSettings.localize_path(path: string): string
	return path
end

function ProjectSettings.save(): number
	return 0
end

function ProjectSettings.get_global_class_list()
	return Array.new()
end

---------------------------------------------------------------------------------------------
-- ResourceSaver / IP
---------------------------------------------------------------------------------------------
local ResourceSaver = {}
S.ResourceSaver = ResourceSaver

-- There is no writer for Godot's resource files: says so rather than that it is done.
function ResourceSaver.save(resource, path: string?, _flags: number?): number
	Platform.warn(string.format("ResourceSaver.save: %s was not saved, resource files cannot be written",
		if path and path ~= "" then path else resource.resource_path))
	return ERR_UNAVAILABLE
end

function ResourceSaver.get_recognized_extensions(_resource)
	return Array.new()
end

local IP = {}
S.IP = IP

-- Scripts cannot see the network: only this machine's own address.
function IP.get_local_addresses()
	return Array.from({ LOCAL_ADDRESS })
end

---------------------------------------------------------------------------------------------
-- ClassDB / Performance
---------------------------------------------------------------------------------------------
local ClassDB = {}
S.ClassDB = ClassDB

function ClassDB.class_exists(name: string): boolean
	local c = Class.byName[name]
	return c ~= nil and rawget(c, "__native") == true
end

function ClassDB.can_instantiate(name: string): boolean
	return ClassDB.class_exists(name)
end

function ClassDB.instantiate(name: string)
	local c = Class.byName[name]
	if c == nil then
		return nil
	end
	return Class.instantiate(c)
end

function ClassDB.get_parent_class(name: string): string
	local c = Class.byName[name]
	local p = c and c.__parent
	return p and p.__name or ""
end

function ClassDB.is_parent_class(name: string, parent: string): boolean
	local c = Class.byName[name]
	local p = Class.byName[parent]
	if c == nil or p == nil then
		return false
	end
	return Class.inherits(c, p)
end

function ClassDB.get_class_list()
	local out = Array.new()
	for name, c in Class.byName do
		if rawget(c, "__native") then
			out:append(name)
		end
	end
	return out
end

-- class_has_integer_constant / class_get_integer_constant: a class's constants and enum
-- values (the class tables hold them by name).
function ClassDB.class_has_integer_constant(name: string, constant: string): boolean
	local c = Class.byName[name]
	return c ~= nil and type(c[constant]) == "number"
end

function ClassDB.class_get_integer_constant(name: string, constant: string): number
	local c = Class.byName[name]
	local value = c and c[constant]
	return if type(value) == "number" then value else 0
end

function ClassDB.class_has_method(name: string, method: string): boolean
	local c = Class.byName[name]
	return c ~= nil and type(c[method]) == "function"
end

function ClassDB.class_has_signal(name: string, signal: string): boolean
	local c = Class.byName[name]
	if c == nil then
		return false
	end
	Class.finalize(c)
	return c.__signals[signal] == true
end

local Performance = {}
S.Performance = Performance
Performance.TIME_FPS = 0
Performance.TIME_PROCESS = 1
Performance.TIME_PHYSICS_PROCESS = 2
Performance.MEMORY_STATIC = 4
Performance.OBJECT_COUNT = 8
Performance.OBJECT_NODE_COUNT = 10

function Performance.get_monitor(which: number): number
	if which == 0 then
		return Engine._fps
	elseif which == 4 then
		return math.floor(gcinfo() * 1024)
	elseif which == 10 then
		local t = Engine._tree
		return t and t._nodeCount or 0
	end
	return 0
end

---------------------------------------------------------------------------------------------
-- TranslationServer: the game's text by language, from generated/res/_translations.luau
-- (tools/gen_translations.py makes it from the project's translation CSV files)
---------------------------------------------------------------------------------------------
local TranslationServer = {}
S.TranslationServer = TranslationServer

-- MainLoop.NOTIFICATION_TRANSLATION_CHANGED, sent to every node when the language changes.
local NOTIFICATION_TRANSLATION_CHANGED = 2010

local translations -- { fallback, test, locales = { locale = { key = text } } }, read on first use
local locale -- the language in use, nil until one is asked for or set

local function data()
	if translations == nil then
		local loaded = Platform.loadModule and Platform.loadModule("res://_translations")
		translations = if type(loaded) == "table" then loaded else { fallback = "en", test = "", locales = {} }
	end
	return translations
end

-- "en-GB" -> "en_GB": Godot's spelling of a locale.
local function standardize(name: string): string
	return (string.gsub(name, "-", "_"))
end

-- The language part of a locale: "pt" of "pt_BR".
local function language(name: string): string
	return string.match(name, "^[^_]+") or name
end

local function current(): string
	if locale == nil then
		local d = data()
		locale = standardize(if d.test ~= "" then d.test else (Platform.locale or d.fallback))
	end
	return locale
end

-- The text of `key` in the locale `name`: that locale's, else one of the same language's.
local function lookup(tables, name: string, key: string)
	local exact = tables[name]
	local text = exact and exact[key]
	if text ~= nil then
		return text
	end
	local wanted = language(name)
	for other, texts in tables do
		if other ~= name and language(other) == wanted and texts[key] ~= nil then
			return texts[key]
		end
	end
	return nil
end

function TranslationServer.get_locale(): string
	return current()
end

function TranslationServer.set_locale(name: string)
	name = standardize(name)
	if name == current() then
		return
	end
	locale = name
	local tree = Engine._tree
	local root = tree and tree.root
	if root then
		root:propagate_notification(NOTIFICATION_TRANSLATION_CHANGED)
	end
end

function TranslationServer.get_fallback_locale(): string
	return data().fallback
end

-- translate(message, context = ""): the message's text in the language in use, else in the
-- fallback language, else the message itself.
local function found(message)
	if type(message) ~= "string" or message == "" then
		return nil
	end
	local d = data()
	return lookup(d.locales, current(), message) or lookup(d.locales, d.fallback, message)
end

function TranslationServer.translate(message, _context)
	return found(message) or message
end

-- A CSV file has one text per key, whatever the number; without one the message says itself.
function TranslationServer.translate_plural(message, plural, n: number, _context)
	return found(message) or if n == 1 then message else plural
end

function TranslationServer.get_loaded_locales()
	local names = {}
	for name in data().locales do
		table.insert(names, name)
	end
	table.sort(names)
	return Array.from(names)
end

-- Starts again from the generated data (tests).
function TranslationServer._reset()
	translations, locale = nil, nil
end

function S.install()
	G.TranslationServer = TranslationServer
	G.WorkerThreadPool = Threads.WorkerThreadPool
	ObjectModule.translation.translate = TranslationServer.translate
	ObjectModule.translation.plural = TranslationServer.translate_plural
	G.Engine = Engine
	G.OS = OS
	G.Time = Time
	G.DisplayServer = DisplayServer
	G.RenderingServer = RenderingServer
	G.ProjectSettings = ProjectSettings
	G.ResourceSaver = ResourceSaver
	G.IP = IP
	G.ClassDB = ClassDB
	G.Performance = Performance
	G.Geometry2D = Geometry2D
	G.Geometry3D = Geometry3D
end

return S

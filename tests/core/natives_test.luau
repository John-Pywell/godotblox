--!nonstrict
-- Methods of Godot's that the runtime does not implement (src/engine/scene/Natives.luau): the
-- setters and getters of properties work, the others exist, warn once and return the default
-- of their return type.
-- Run: lune run tests/core/natives_test.luau
local T = require("./testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
local Platform = require("../../src/engine/core/Platform")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")

local warnings = {}
Platform.warn = function(message)
	table.insert(warnings, tostring(message))
end

-- A class the runtime has no code for: every method of it is a stand-in.
local STUB = "HTTPClient"
local CALLS = 3

T.section("a method of a class that is only data")
T.ok(Natives.stubs[STUB] ~= nil or table.find(Natives.stubs, STUB) ~= nil, STUB .. " is a stub class")
local client = Class.instantiate(Class.byName[STUB])
for _ = 1, CALLS do
	T.eq(client:get_status(), 0, "a number: 0")
end
T.eq(#warnings, 1, "one warning for " .. CALLS .. " calls")
T.ok(string.find(warnings[1] or "", STUB .. ".get_status", 1, true) ~= nil, "the warning names the method")
T.eq(Natives.missing[STUB .. ".get_status"], CALLS, "the calls are counted")
T.eq(client:has_response(), false, "a bool: false")
T.ok(Array.is(client:get_response_headers()) and client:get_response_headers().n == 0, "an array: empty")
T.ok(getmetatable(client:get_response_headers_as_dictionary()) == Dictionary, "a dictionary: empty")
T.eq(client:get_connection(), nil, "an object: null")
T.eq(client:close(), nil, "nothing")
T.eq(#warnings, 5, "one warning for each method")

T.section("a method the runtime implements is left alone")
local before = #warnings
local node = Class.instantiate(Class.byName.Node)
node:set_name("Kept")
T.eq(node:get_name(), "Kept")
T.eq(#warnings, before, "no warning")

T.section("a method that sets or gets a property of another name")
before = #warnings
local shape = Class.instantiate(Class.byName.ConcavePolygonShape3D)
local faces = Array.from({ 1, 2, 3 })
shape:set_faces(faces)
T.eq(shape.data, faces, "set_faces writes data")
T.eq(shape:get_faces(), faces, "get_faces reads data")
shape:set_backface_collision_enabled(true)
T.eq(shape.backface_collision, true, "set_backface_collision_enabled writes backface_collision")
T.eq(shape:is_backface_collision_enabled(), true, "is_backface_collision_enabled reads it")

T.section("a method that sets or gets one of several properties by index")
local QUADRANT, SUBDIVISION = 2, 5
local viewport = Class.instantiate(Class.byName.Viewport)
local untouched = viewport.positional_shadow_atlas_quad_0
viewport:set_positional_shadow_atlas_quadrant_subdiv(QUADRANT, SUBDIVISION)
T.eq(viewport["positional_shadow_atlas_quad_" .. QUADRANT], SUBDIVISION, "the property with that index is written")
T.eq(viewport.positional_shadow_atlas_quad_0, untouched, "the others are not")
T.eq(viewport:get_positional_shadow_atlas_quadrant_subdiv(QUADRANT), SUBDIVISION, "and read back")
T.eq(viewport:get_positional_shadow_atlas_quadrant_subdiv(0), untouched, "each index reads its own property")
T.eq(#warnings, before, "none of them warns")

T.section("a singleton's missing method")
local GD = require("../../src/engine/core/GD")
local Singletons = require("../../src/engine/scene/Singletons")
Singletons.install()
Natives.singletons(GD.G)
before = #warnings
T.eq(GD.G.Marshalls.utf8_to_base64 ~= nil, true, "the method exists")
T.eq(#warnings, before, "reading it does not warn")

T.section("what scripts ask the RenderingServer of an instance")
local Rendering = GD.G.RenderingServer
local shown = Class.instantiate(Class.byName.MeshInstance3D)
local FLAG = 1
Rendering.instance_geometry_set_flag(shown:get_instance(), FLAG, true)
T.eq(Rendering._instanceFlags[shown][FLAG], true, "a flag is kept with the node")
Rendering.instance_geometry_set_flag(shown:get_instance(), FLAG, false)
T.eq(Rendering._instanceFlags[shown][FLAG], false, "and changed")
T.eq(Rendering.get_current_rendering_driver_name(), "", "no driver has a name")
T.eq(#warnings, before, "none of them warns")

T.finish("natives_test")

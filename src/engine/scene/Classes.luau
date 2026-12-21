--!nonstrict
-- Registry of the hand-written native classes and the per-frame server hooks.
-- `Classes.load()` requires every class module (so that they register with Class.byName before
-- Natives.install fills in the stubs). A module may export any of:
--     setup(project)            once, after project.godot was loaded (project may be nil)
--     attach(tree, root)        once, after the SceneTree and its root window exist
--     beginFrame(tree, dt)      every rendered frame before the tree iterates (input polling ...)
--     endFrame(tree, dt)        every rendered frame after the tree iterated (rendering, audio ...)

local Classes = {}

local loaded = false
local modules = {}
local order = {}

local function add(name, m)
	modules[name] = m
	order[#order + 1] = m
end

function Classes.load()
	if loaded then
		return
	end
	loaded = true
	-- order: bases first
	add("Object", require("./Object"))
	add("Random", require("./Random"))
	add("Crypto", require("./Crypto"))
	add("Threads", require("./Threads"))
	add("Node", require("./Node"))
	add("SceneTree", require("./SceneTree"))
	add("ResourceLoader", require("./ResourceLoader"))
	add("CanvasItem", require("./CanvasItem"))
	add("Node3D", require("./Node3D"))
	add("Timer", require("./Timer"))
	add("Multiplayer", require("./Multiplayer"))
	add("Replication", require("./Replication"))
	add("Files", require("./Files"))
	add("StreamPeer", require("./StreamPeer"))
	add("RegEx", require("./RegEx"))
	add("Input", require("./Input"))
	add("Sprite", require("./Sprite"))
	add("StyleBoxes", require("./StyleBoxes"))
	add("Graphics", require("./Graphics"))
	add("TriangleMesh", require("./TriangleMesh"))
	add("Mesh", require("./Mesh"))
	add("PrimitiveMeshes", require("./PrimitiveMeshes"))
	add("SurfaceTool", require("./SurfaceTool"))
	add("ImporterMesh", require("./ImporterMesh"))
	add("MeshInstance3D", require("./MeshInstance3D"))
	add("Lights3D", require("./Lights3D"))
	add("Skeleton3D", require("./Skeleton3D"))
	add("SkeletonModifier3D", require("./SkeletonModifier3D"))
	add("SkeletonIK3D", require("./SkeletonIK3D"))
	add("Path3D", require("./Path3D"))
	add("Visual2D", require("./Visual2D"))
	add("Animation", require("./Animation"))
	add("Tween", require("./Tween"))
	add("Physics2D", require("./Physics2D"))
	add("Shapes3D", require("./Shapes3D"))
	add("ShapeLines3D", require("./ShapeLines3D"))
	add("Physics3D", require("./Physics3D"))
	add("PhysicsQueries3D", require("./PhysicsQueries3D"))
	add("SpringArm3D", require("./SpringArm3D"))
	add("CharacterBody3D", require("./CharacterBody3D"))
	add("RigidBody3D", require("./RigidBody3D"))
	add("Vehicle3D", require("./Vehicle3D"))
	add("Joints3D", require("./Joints3D"))
	add("PhysicsServer3D", require("./PhysicsServer3D"))
	add("PhysicalBone3D", require("./PhysicalBone3D"))
	add("Area3D", require("./Area3D"))
	add("TileMap", require("./TileMap"))
	add("AStarGrid2D", require("./AStarGrid2D"))
	add("AStar", require("./AStar"))
	add("Noise", require("./Noise"))
	add("NoiseTexture2D", require("./NoiseTexture2D"))
	add("Fonts", require("./Fonts"))
	add("TextServer", require("./TextServer"))
	add("Theme", require("./Theme"))
	add("Label3D", require("./Label3D"))
	add("Control", require("./Control"))
	add("Windows", require("./gui/Windows"))
	add("Rects", require("./gui/Rects"))
	add("Containers", require("./gui/Containers"))
	add("Ranges", require("./gui/Ranges"))
	add("Scroll", require("./gui/Scroll"))
	add("Label", require("./gui/Label"))
	add("Buttons", require("./gui/Buttons"))
	add("LineEdit", require("./gui/LineEdit"))
	add("TextEdit", require("./gui/TextEdit"))
	add("SpinBox", require("./gui/SpinBox"))
	add("Popups", require("./gui/Popups"))
	add("Tooltips", require("./gui/Tooltips"))
	add("PopupMenu", require("./gui/PopupMenu"))
	add("OptionButton", require("./gui/OptionButton"))
	add("Text", require("./Text"))
	add("Particles", require("./Particles"))
	add("Particles3D", require("./Particles3D"))
	add("Decal", require("./Decal"))
	add("Sprite3D", require("./Sprite3D"))
	add("Audio", require("./Audio"))
	add("Audio3D", require("./Audio3D"))
	add("Renderer", require("../render/Renderer"))
end

local function each(fn, ...)
	for _, m in order do
		if type(m) == "table" then
			local f = rawget(m, fn)
			if type(f) == "function" then
				f(...)
			end
		end
	end
end

function Classes.setup(project)
	each("setup", project)
end

function Classes.attach(tree, root)
	each("attach", tree, root)
end

function Classes.beginFrame(tree, dt)
	each("beginFrame", tree, dt)
end

function Classes.endFrame(tree, dt)
	each("endFrame", tree, dt)
end

Classes.modules = modules

return Classes

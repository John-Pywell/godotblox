--!nonstrict
--!native
-- MultiMeshes whose instances a shader moves (from their custom data, say) on the stage: a part of
-- Stage.luau, which calls it.
--
-- A platform without shaders has a part for each instance, and nothing moves them. A look with
-- `crowd`, a table of the game's, has the game do it:
--
--   crowd.most                                  parts there are at most
--   crowd:step(node, multimesh, show, hide)     called every frame in which the node is seen
--       show(i, x, y, z, origin) -> boolean     has instance `i` there, with these axes and origin in
--                                               the node's space: false if there are `most` already
--       hide(i)                                 and away again
--
-- An instance stays as it was last shown, and goes with the node when that moves, so only what
-- changes needs to be told. Parts are kept and used again. Of the mesh the first surface shows.

local Node3D = require("../scene/Node3D").Node3D

local Crowds = {}

-- What Stage.luau gives: see Particles.luau.
local stage = nil
local live = {} -- states whose instances are seen

function Crowds.setup(given)
	stage, live = given, {}
end

local function drawn(piece, on: boolean)
	if piece.drawn ~= on and piece.part then
		piece.drawn = on
		stage.driver().show(piece.part, on)
	end
end

local function put(state, crowd, piece)
	local t = crowd.transform
	local X, Y, Z = t.basis.x, t.basis.y, t.basis.z
	local x, y, z, o = piece.x, piece.y, piece.z, piece.origin
	local frame = stage.put(state, piece, X * x.x + Y * x.y + Z * x.z, X * y.x + Y * y.y + Z * y.z, X * z.x + Y * z.y + Z * z.z,
		t.origin + X * o.x + Y * o.y + Z * o.z)
	if frame then
		stage.moved(piece.part, frame)
	end
	drawn(piece, frame ~= nil and crowd.alpha > 0 and not crowd.look.hidden)
end

local function paint(crowd, piece)
	if piece.look ~= crowd.look or piece.alpha ~= crowd.alpha or piece.shadow ~= crowd.shadow then
		piece.look, piece.alpha, piece.shadow = crowd.look, crowd.alpha, crowd.shadow
		stage.driver().look(piece.part, crowd.look, crowd.alpha, crowd.shadow, 1)
	end
end

local function begin(state, shape)
	local crowd = { source = shape.source, shape = shape, shown = {}, free = {}, count = 0 }
	stage.hold(shape.source)
	state.crowd = crowd
	crowd.show = function(i: number, x, y, z, origin): boolean
		local piece = crowd.shown[i]
		if piece == nil then
			piece = table.remove(crowd.free)
			if piece == nil then
				if crowd.count >= crowd.look.crowd.most then
					return false
				end
				piece = stage.addPiece(state, crowd.source, 0, i, shape.middle, shape.size, shape.density)
				piece.coarse = true
				crowd.count += 1
			end
			crowd.shown[i] = piece
			paint(crowd, piece)
		end
		piece.x, piece.y, piece.z, piece.origin = x, y, z, origin
		put(state, crowd, piece)
		return true
	end
	crowd.hide = function(i: number)
		local piece = crowd.shown[i]
		if piece then
			crowd.shown[i] = nil
			drawn(piece, false)
			table.insert(crowd.free, piece)
		end
	end
	return crowd
end

function Crowds.gone(state)
	live[state] = nil
	if state.crowd then
		stage.clear(state)
		stage.release(state.crowd.source)
		state.crowd = nil
	end
end

-- The node is seen, and something about it is not as it was.
function Crowds.update(state, mesh, look, alpha: number, shadow: boolean)
	local shape = stage.shapes(mesh, 0, look, false)[1]
	local crowd = state.crowd
	if crowd and (shape == nil or shape.source ~= crowd.source or crowd.unready) then
		Crowds.gone(state)
		crowd = nil
	end
	if shape == nil then
		return
	end
	if crowd == nil then
		stage.clear(state)
		crowd = begin(state, shape)
		if shape.source.ready == false then
			crowd.unready = true
			stage.addPiece(state, shape.source, 0, 0, shape.middle, shape.size, shape.density) -- (so that the stage hears when it is)
		end
	end
	crowd.look, crowd.alpha, crowd.shadow = look, alpha, shadow
	for _, piece in crowd.shown do
		paint(crowd, piece)
		drawn(piece, alpha > 0 and not look.hidden)
	end
	live[state] = if crowd.unready then nil else true
end

function Crowds.frame()
	for state in live do
		if not state.shown then
			live[state] = nil
			continue
		end
		local crowd, node = state.crowd, state.node
		local t, last = Node3D.get_global_transform(node), crowd.transform
		crowd.transform = t
		if last and (t.origin ~= last.origin or t.basis.x ~= last.basis.x or t.basis.y ~= last.basis.y or t.basis.z ~= last.basis.z) then
			for _, piece in crowd.shown do
				put(state, crowd, piece)
			end
		end
		crowd.look.crowd:step(node, node:get_base(), crowd.show, crowd.hide)
	end
end

return Crowds

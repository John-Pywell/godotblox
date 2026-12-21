--!nonstrict
-- See harness.luau.
--
-- A character comes to rest somewhere within its safe margin (1 mm) of what it touches, and
-- where, and by how many small pushes, the last bits of Godot's 32-bit floats decide. So its
-- place is compared to 3 mm, and get_real_velocity, which is what is left of that times 60, to
-- 0.25 m/s.
local H = require("./harness")
local except = {
	-- The length of the last push off the slope, not the place it leads to.
	"down 47[14][8]",
	"constant speed up[14][8]",
	-- One slide more or less, and the floor touched beside the wall or not.
	"down 47[16]",
	"wall aslant[16][13]",
	"wall aslant[17][13]",
	"wall aslant[19][13]",
	"wall aslant[20][13]",
	"wall, any angle slides[13][13]",
	"wall, any angle slides[14][13]",
	"wall, any angle slides[16][13]",
	"wall, any angle slides[18][13]",
	"wall, any angle slides[20][13]",
	"leaning wall climbed[17][13]",
}
-- Held fast between two walls, it touches both alike, and one more contact may be of either.
for row = 14, 23 do
	table.insert(except, `sharp corner[{row}][13]`)
end
H.scenario("characters", {
	tolerance = 0.003,
	fields = { [9] = 0.25, [10] = 0.005 },
	-- In these frames Jolt's answer is the same as this one, and Godot Physics has or has not a
	-- floor contact of less than the margin beside the wall.
	jolt = 10,
	except = except,
})
H.T.finish("characters_test")

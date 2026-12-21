--!nonstrict
-- Tiny assertion helper shared by the core tests (run with `lune run <test>.luau`).
--
--     local T = require("./testkit")
--     T.section("find")
--     T.eq(Str.find("abc", "c"), 2)
--     T.finish("str_test")      -- prints the totals, exits with code 1 on failure

local process = require("@lune/process")

local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")
local Dictionary = require("../../src/engine/core/Dictionary")

local T = {}

local passed, failed = 0, 0
local current = ""
local counter = 0

-- Readable rendering of a value (strings quoted and escaped, Arrays as [..]).
local function show(v, depth: number?): string
	local d = depth or 0
	local t = type(v)
	if t == "string" then
		return '"' .. string.gsub(v, "[%z\1-\31\127\"\\]", function(c)
			return string.format("\\%d", string.byte(c))
		end) .. '"'
	elseif t == "number" then
		if v ~= v then
			return "nan"
		elseif v == 0 and 1 / v < 0 then
			return "-0"
		end
		return string.format("%.17g", v)
	elseif t == "table" and d < 4 then
		v = ByteArray.plain(v)
		local mt = getmetatable(v)
		if mt == Array then
			local parts = {}
			for i = 0, rawget(v, "n") - 1 do
				parts[i + 1] = show(rawget(v, i), d + 1)
			end
			return "[" .. table.concat(parts, ", ") .. "]"
		elseif mt == Dictionary then
			local parts = {}
			for i, k in Dictionary.rawkeys(v) do
				parts[i] = show(k, d + 1) .. ": " .. show(Dictionary.rawget(v, k), d + 1)
			end
			return "{" .. table.concat(parts, ", ") .. "}"
		elseif mt == nil then
			local parts = {}
			for i, x in ipairs(v) do
				parts[i] = show(x, d + 1)
			end
			return "{" .. table.concat(parts, ", ") .. "}"
		end
	end
	return tostring(v)
end
T.show = show

-- Structural equality: Arrays (a ByteArray as one) element by element, plain lists likewise, NaN == NaN,
-- 0 and -0 are different.
local function same(a, b): boolean
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return false
	end
	if ta == "number" then
		if a ~= a then
			return b ~= b
		end
		if a == 0 and b == 0 then
			return 1 / a == 1 / b
		end
		return a == b
	elseif ta == "table" then
		a, b = ByteArray.plain(a), ByteArray.plain(b)
		local ma, mb = getmetatable(a), getmetatable(b)
		if ma ~= mb then
			return false
		end
		if ma == Array then
			local n = rawget(a, "n")
			if n ~= rawget(b, "n") then
				return false
			end
			for i = 0, n - 1 do
				if not same(rawget(a, i), rawget(b, i)) then
					return false
				end
			end
			return true
		elseif ma == nil then
			if #a ~= #b then
				return false
			end
			for i = 1, #a do
				if not same(a[i], b[i]) then
					return false
				end
			end
			return true
		end
	end
	return a == b
end
T.same = same

local function record(ok: boolean, message: string)
	counter += 1
	if ok then
		passed += 1
	else
		failed += 1
		print(string.format("FAIL [%s #%d] %s", current, counter, message))
	end
end

function T.section(name: string)
	current = name
	counter = 0
end

function T.eq(actual, expected, label: string?)
	record(same(actual, expected), (label and (label .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual))
end

function T.ok(cond, label: string?)
	record(cond == true, (label or "condition") .. " is not true (" .. show(cond) .. ")")
end

function T.no(cond, label: string?)
	record(cond == false, (label or "condition") .. " is not false (" .. show(cond) .. ")")
end

-- Numbers equal within `eps` (default 1e-9, relative for large magnitudes).
function T.near(actual, expected, eps: number?, label: string?)
	local e = eps or 1e-9
	local ok = type(actual) == "number"
		and (actual == expected or math.abs(actual - expected) <= e * math.max(1, math.abs(expected)))
	record(ok, (label and (label .. ": ") or "") .. "expected ~" .. show(expected) .. ", got " .. show(actual))
end

-- `fn` must raise an error whose message contains `fragment` (plain text).
function T.raises(fn, fragment: string?, label: string?)
	local ok, err = pcall(fn)
	if ok then
		record(false, (label or "call") .. " did not raise an error")
	elseif fragment and not string.find(tostring(err), fragment, 1, true) then
		record(false, (label or "call") .. " raised " .. show(tostring(err)) .. ", expected it to contain " .. show(fragment))
	else
		record(true, "")
	end
end

-- Build an Array from the arguments.
function T.arr(...)
	return Array.from(table.pack(...), select("#", ...))
end

function T.finish(name: string)
	print(string.format("%s: %d passed, %d failed", name, passed, failed))
	if failed > 0 then
		process.exit(1)
	end
end

return T

--!nonstrict
-- File system and data classes: FileAccess, DirAccess, JSON, HTTPRequest, Marshalls and the
-- var_to_bytes / bytes_to_var globals.
--
-- Virtual file system
--   res://   read only. Existence and listings come from `Platform.files` (the manifest of the
--            original project). The content of a data file (tools/gen_files.py) is what its
--            generated module returns; `Platform.readResFile(path) -> string?` is asked first,
--            where a platform sets it. Any other res:// file reads as empty, with a warning.
--   user://  in-memory tree persisted by the platform:
--              Platform.storageLoad() -> { [path] = contentString } | nil   (first use)
--              Platform.storageSave(store, changedPath)                     (after every change)
--            `store` is the complete table: "user://dir/file" -> binary content string, and
--            "user://dir/" -> "" for every directory (directories exist explicitly, as on disk).
--            Writes become visible (and are saved) on FileAccess.close() / flush(), and at the
--            end of every frame for handles that were written and not closed (`endFrame`),
--            because Godot closes a file when its last reference dies.
--
-- Encrypted files (open_encrypted / open_encrypted_with_pass) are stored unencrypted behind a
-- "GDEC" + 4-byte key hash header: they can only be read back with the same key (a missing
-- header gives ERR_FILE_UNRECOGNIZED, a wrong key ERR_FILE_CORRUPT, like Godot), and a plain
-- open() of such a file sees the header bytes.
--
-- Ported from core/io/file_access.cpp, core/io/dir_access.cpp, core/io/json.cpp (see
-- core/Json.luau), scene/main/http_request.cpp.

local Class = require("../core/Class")
local Array = require("../core/Array")
local ByteArray = require("../core/ByteArray")
local Dictionary = require("../core/Dictionary")
local Variant = require("../core/Variant")
local Signal = require("../core/Signal")
local Platform = require("../core/Platform")
local GD = require("../core/GD")
local Json = require("../core/Json")
local Marshal = require("../core/Marshal")
local Base64 = require("../core/Base64")
local ObjectMod = require("./Object")
local Node = require("./Node")

local Object, RefCounted, Resource = ObjectMod.Object, ObjectMod.RefCounted, ObjectMod.Resource
local G = GD.G

local bcreate, blen, bcopy = buffer.create, buffer.len, buffer.copy
local readu8, writeu8 = buffer.readu8, buffer.writeu8
local ssub, sfind, sbyte = string.sub, string.find, string.byte

local Files = {}

-- core/error/error_list.h
local OK = 0
local FAILED = 1
local ERR_UNAVAILABLE = 2
local ERR_UNCONFIGURED = 3
local ERR_FILE_NOT_FOUND = 7
local ERR_FILE_BAD_PATH = 9
local ERR_FILE_CANT_OPEN = 12
local ERR_FILE_CANT_WRITE = 13
local ERR_FILE_UNRECOGNIZED = 15
local ERR_FILE_CORRUPT = 16
local ERR_FILE_EOF = 18
local ERR_CANT_CREATE = 20
local ERR_INVALID_DATA = 30
local ERR_INVALID_PARAMETER = 31
local ERR_ALREADY_EXISTS = 32
local ERR_BUSY = 44

---------------------------------------------------------------------------------------------
-- paths
---------------------------------------------------------------------------------------------
-- Normalise `path` (relative paths resolve against `cwd`, default res://).
-- Returns scheme ("res://" / "user://" or nil for unsupported absolute paths), full path
-- without trailing slash ("user://" for the root).
local function normalize(path: string, cwd: string?)
	path = string.gsub(tostring(path), "\\", "/")
	local scheme, rest
	if ssub(path, 1, 6) == "res://" then
		scheme, rest = "res://", ssub(path, 7)
	elseif ssub(path, 1, 7) == "user://" then
		scheme, rest = "user://", ssub(path, 8)
	elseif sfind(path, "^%a[%w+.-]*:") or ssub(path, 1, 1) == "/" then
		return nil, path
	else
		local base = cwd or "res://"
		if ssub(base, 1, 6) == "res://" then
			scheme, rest = "res://", ssub(base, 7) .. "/" .. path
		else
			scheme, rest = "user://", ssub(base, 8) .. "/" .. path
		end
	end
	local out = {}
	local n = 0
	for part in string.gmatch(rest, "[^/]+") do
		if part == ".." then
			if n > 0 then
				out[n] = nil
				n -= 1
			end
		elseif part ~= "." then
			n += 1
			out[n] = part
		end
	end
	return scheme, scheme .. table.concat(out, "/", 1, n)
end
Files.normalize = normalize

local function parentOf(full: string): string
	local p = string.match(full, "^(.*)/[^/]+$")
	if p == nil then
		return full
	end
	if p == "user:/" then
		return "user://"
	elseif p == "res:/" then
		return "res://"
	end
	return p
end

local function baseName(full: string): string
	return string.match(full, "([^/]+)$") or ""
end

---------------------------------------------------------------------------------------------
-- user:// store
---------------------------------------------------------------------------------------------
local store = nil -- path -> content; "dir/" -> "" for directories

local function dirKey(full: string): string
	if full == "user://" then
		return full
	end
	return full .. "/"
end

local function ensureStore()
	if store then
		return store
	end
	store = {}
	local data = Platform.storageLoad and Platform.storageLoad() or nil
	if type(data) == "table" then
		for k, v in data do
			if type(k) == "string" and ssub(k, 1, 7) == "user://" then
				store[k] = type(v) == "string" and v or tostring(v)
			end
		end
	end
	-- every ancestor of a stored entry is a directory
	local implied = {}
	for k in store do
		local full = ssub(k, -1) == "/" and ssub(k, 1, -2) or k
		local p = parentOf(full)
		while p ~= "user://" and p ~= full and implied[p] == nil do
			implied[p] = true
			full = p
			p = parentOf(p)
		end
	end
	for p in implied do
		store[p .. "/"] = store[p .. "/"] or ""
	end
	store["user://"] = nil
	return store
end

local function persist(changedPath: string)
	local f = Platform.storageSave
	if f then
		f(store, changedPath)
	end
end

local function userFileExists(full: string): boolean
	if full == "user://" then
		return false
	end
	return ensureStore()[full] ~= nil
end

local function userDirExists(full: string): boolean
	if full == "user://" then
		return true
	end
	return ensureStore()[full .. "/"] ~= nil
end

local function fileExists(full: string, scheme): boolean
	if scheme == "res://" then
		return Platform.fileExists(full)
	elseif scheme == "user://" then
		return userFileExists(full)
	end
	return false
end

local function dirExists(full: string, scheme): boolean
	if scheme == "res://" then
		return Platform.dirExists(full)
	elseif scheme == "user://" then
		return userDirExists(full)
	end
	return false
end

local unread = {} -- the res:// files that were asked for and are not in the build, each once
-- raw content of a file (nil when missing)
local function readFile(full: string, scheme): string?
	if scheme == "user://" then
		return ensureStore()[full]
	elseif scheme == "res://" then
		if not Platform.fileExists(full) then
			return nil
		end
		local f = Platform.readResFile
		local s = f and f(full)
		if type(s) ~= "string" then
			s = Platform.loadModule(full)
		end
		if type(s) ~= "string" then
			if not unread[full] then
				unread[full] = true
				Platform.warn(full .. " is not in the build as a data file: it reads as empty (`data` in godotblox.json)")
			end
			return ""
		end
		return s
	end
	return nil
end

local function writeUserFile(full: string, content: string)
	ensureStore()[full] = content
	persist(full)
end

-- list a directory: names (1-based list) and a name -> isDir map
local function listDir(full: string, scheme)
	local names, isDir = {}, {}
	if scheme == "res://" then
		local key = full == "res://" and full or full .. "/"
		local list = Platform.files[key]
		if list then
			for _, entry in list do
				if ssub(entry, -1) == "/" then
					local n = ssub(entry, 1, -2)
					table.insert(names, n)
					isDir[n] = true
				else
					table.insert(names, entry)
					isDir[entry] = false
				end
			end
		end
	elseif scheme == "user://" then
		local prefix = full == "user://" and full or full .. "/"
		local plen = #prefix
		for k in ensureStore() do
			if #k > plen and ssub(k, 1, plen) == prefix then
				local rest = ssub(k, plen + 1)
				local slash = sfind(rest, "/", 1, true)
				if slash == nil then
					table.insert(names, rest)
					isDir[rest] = false
				elseif slash == #rest then
					local n = ssub(rest, 1, -2)
					table.insert(names, n)
					isDir[n] = true
				end
			end
		end
	end
	-- Windows desktop order: case-insensitive name order
	table.sort(names, function(a, b)
		local la, lb = string.lower(a), string.lower(b)
		if la ~= lb then
			return la < lb
		end
		return a < b
	end)
	return names, isDir
end

---------------------------------------------------------------------------------------------
-- small helpers
---------------------------------------------------------------------------------------------
local function utf8Text(s: string, skipCr: boolean?): string
	if ssub(s, 1, 3) == "\xEF\xBB\xBF" then
		s = ssub(s, 4)
	end
	if skipCr then
		s = string.gsub(s, "\r", "")
	end
	return s
end

local function fnv(s: string): string
	local h = 2166136261
	for i = 1, #s do
		h = bit32.bxor(h, sbyte(s, i))
		h = (h * 16777619) % 4294967296
	end
	local b = bcreate(4)
	buffer.writeu32(b, 0, h)
	return buffer.tostring(b)
end

local ENC_MAGIC = "GDEC"

local function toByteString(v): string
	if type(v) == "string" then
		return v
	elseif type(v) == "table" and (getmetatable(v) == ByteArray or getmetatable(v) == Array) then
		return Marshal.bytesToString(v)
	end
	return ""
end

---------------------------------------------------------------------------------------------
-- FileAccess (core/io/file_access.cpp)
---------------------------------------------------------------------------------------------
local FileAccess = Class.native("FileAccess", RefCounted)
FileAccess.READ = 1
FileAccess.WRITE = 2
FileAccess.READ_WRITE = 3
FileAccess.WRITE_READ = 7
FileAccess.COMPRESSION_FASTLZ = 0
FileAccess.COMPRESSION_DEFLATE = 1
FileAccess.COMPRESSION_ZSTD = 2
FileAccess.COMPRESSION_GZIP = 3
FileAccess.COMPRESSION_BROTLI = 4
Class.prop(FileAccess, "big_endian", false)

FileAccess._open = false
FileAccess._len = 0
FileAccess._pos = 0
FileAccess._eof = false
FileAccess._err = OK
FileAccess._dirty = false
FileAccess._mode = 0

local lastOpenError = OK
local pendingFlush = {} -- written, unclosed handles: committed by endFrame

local function setOpenError(e: number)
	lastOpenError = e
end

local function newHandle(full: string, mode: number, content: string, key: string?)
	local f = Class.instantiate(FileAccess)
	local n = #content
	local cap = n < 64 and 64 or n
	local buf = bcreate(cap)
	if n > 0 then
		buffer.writestring(buf, 0, content)
	end
	f._buf = buf
	f._len = n
	f._pos = 0
	f._path = full
	f._mode = mode
	f._open = true
	f._key = key
	return f
end

local function commit(self)
	if not self._dirty then
		return
	end
	self._dirty = false
	pendingFlush[self] = nil
	local content = buffer.readstring(self._buf, 0, self._len)
	if self._key then
		content = ENC_MAGIC .. self._key .. content
	end
	writeUserFile(self._path, content)
end

local function openRaw(path: string, flags: number)
	flags = flags or 1
	local scheme, full = normalize(path)
	if scheme == nil then
		setOpenError(ERR_FILE_BAD_PATH)
		return nil
	end
	local wants = bit32.band(flags, 2) ~= 0
	local reads = bit32.band(flags, 1) ~= 0
	if scheme == "res://" then
		if wants then
			setOpenError(ERR_FILE_CANT_OPEN)
			return nil
		end
		local content = readFile(full, scheme)
		if content == nil then
			setOpenError(dirExists(full, scheme) and ERR_FILE_CANT_OPEN or ERR_FILE_NOT_FOUND)
			return nil
		end
		setOpenError(OK)
		return newHandle(full, flags, content), full
	end
	if userDirExists(full) then
		setOpenError(ERR_FILE_CANT_OPEN)
		return nil
	end
	local existing = ensureStore()[full]
	if flags == 1 or flags == 3 then
		if existing == nil then
			setOpenError(ERR_FILE_NOT_FOUND)
			return nil
		end
		setOpenError(OK)
		return newHandle(full, flags, existing), full
	end
	if not (wants or reads) then
		setOpenError(ERR_INVALID_PARAMETER)
		return nil
	end
	-- WRITE / WRITE_READ: truncate (visible on close)
	if not userDirExists(parentOf(full)) then
		setOpenError(ERR_FILE_NOT_FOUND)
		return nil
	end
	setOpenError(OK)
	local f = newHandle(full, flags, "")
	f._dirty = true
	pendingFlush[f] = true
	return f, full
end

-- FileAccess.open(path, flags) -> FileAccess | null
function FileAccess.open(path: string, flags: number)
	return (openRaw(path, flags))
end

local function openEncrypted(path: string, flags: number, key: string)
	flags = flags or 1
	local writing = flags == 2 or flags == 7
	local f = openRaw(path, writing and 2 or 1)
	if f == nil then
		return nil
	end
	f._key = key
	if writing then
		return f
	end
	local raw = buffer.readstring(f._buf, 0, f._len)
	if ssub(raw, 1, 4) ~= ENC_MAGIC then
		setOpenError(ERR_FILE_UNRECOGNIZED)
		return nil
	end
	if ssub(raw, 5, 8) ~= key then
		setOpenError(ERR_FILE_CORRUPT)
		return nil
	end
	local body = ssub(raw, 9)
	local g = newHandle(f._path, 1, body, key)
	setOpenError(OK)
	return g
end

function FileAccess.open_encrypted_with_pass(path: string, flags: number, pass: string)
	return openEncrypted(path, flags, fnv("pass:" .. tostring(pass)))
end

function FileAccess.open_encrypted(path: string, flags: number, key, _iv)
	return openEncrypted(path, flags, fnv("key:" .. toByteString(key)))
end

function FileAccess.open_compressed(path: string, flags: number, _compression)
	return (openRaw(path, flags))
end

function FileAccess.get_open_error(): number
	return lastOpenError
end

function FileAccess.file_exists(path: string): boolean
	local scheme, full = normalize(path)
	return fileExists(full, scheme)
end

function FileAccess.get_file_as_string(path: string): string
	local f = openRaw(path, 1)
	if f == nil then
		return ""
	end
	return utf8Text(buffer.readstring(f._buf, 0, f._len))
end

function FileAccess.get_file_as_bytes(path: string)
	local f = openRaw(path, 1)
	if f == nil then
		return ByteArray.new()
	end
	return Marshal.stringToBytes(buffer.readstring(f._buf, 0, f._len))
end

function FileAccess.get_modified_time(_path: string): number
	return 0
end

function FileAccess.get_access_time(_path: string): number
	return 0
end

function FileAccess.get_size(path: string): number
	local scheme, full = normalize(path)
	local s = readFile(full, scheme)
	return s and #s or -1
end

function FileAccess.get_md5(_path: string): string
	return ""
end

function FileAccess.get_sha256(_path: string): string
	return ""
end

function FileAccess.get_hidden_attribute(_path: string): boolean
	return false
end

function FileAccess.get_read_only_attribute(path: string): boolean
	return ssub(tostring(path), 1, 6) == "res://"
end

function FileAccess.get_unix_permissions(_path: string): number
	return 0
end

-- instance --------------------------------------------------------------------------------
function FileAccess.is_open(self): boolean
	return self._open == true
end

function FileAccess.close(self)
	if not self._open then
		return
	end
	commit(self)
	self._open = false
	pendingFlush[self] = nil
end

function FileAccess.flush(self)
	if self._open then
		commit(self)
	end
end

function FileAccess.get_path(self): string
	return self._path or ""
end

function FileAccess.get_path_absolute(self): string
	return self._path or ""
end

function FileAccess.get_length(self): number
	return self._len
end

function FileAccess.get_position(self): number
	return self._pos
end

function FileAccess.seek(self, pos: number)
	if pos < 0 then
		pos = 0
	end
	self._pos = pos
	self._eof = false
	self._err = OK
end

function FileAccess.seek_end(self, pos: number?)
	FileAccess.seek(self, self._len + (pos or 0))
end

function FileAccess.eof_reached(self): boolean
	return self._eof
end

function FileAccess.get_error(self): number
	return self._err
end

function FileAccess.resize(self, length: number): number
	if bit32.band(self._mode, 2) == 0 then
		return ERR_FILE_CANT_WRITE
	end
	local buf = self._buf
	if length > blen(buf) then
		local nb = bcreate(length)
		bcopy(nb, 0, buf, 0, self._len)
		self._buf = nb
	elseif length > self._len then
		buffer.fill(buf, self._len, 0, length - self._len)
	end
	self._len = length
	if self._pos > length then
		self._pos = length
	end
	self._dirty = true
	pendingFlush[self] = true
	return OK
end

local tmp8 = bcreate(8)

-- read `n` bytes at the position into tmp8 (zero padded); flips them for big endian
local function readN(self, n: number): boolean
	local pos, len = self._pos, self._len
	if not self._open or bit32.band(self._mode, 1) == 0 then
		buffer.fill(tmp8, 0, 0, 8)
		return false
	end
	local avail = len - pos
	if avail < 0 then
		avail = 0
	end
	if avail >= n then
		bcopy(tmp8, 0, self._buf, pos, n)
		self._pos = pos + n
	else
		buffer.fill(tmp8, 0, 0, 8)
		if avail > 0 then
			bcopy(tmp8, 0, self._buf, pos, avail)
		end
		self._pos = pos + avail
		self._eof = true
		self._err = ERR_FILE_EOF
	end
	if self.big_endian and n > 1 then
		for i = 0, n // 2 - 1 do
			local a, b = readu8(tmp8, i), readu8(tmp8, n - 1 - i)
			writeu8(tmp8, i, b)
			writeu8(tmp8, n - 1 - i, a)
		end
	end
	return true
end

local function ensureWrite(self, n: number): boolean
	if not self._open or bit32.band(self._mode, 2) == 0 then
		self._err = ERR_FILE_CANT_WRITE
		return false
	end
	local need = self._pos + n
	local buf = self._buf
	local cap = blen(buf)
	if need > cap then
		while cap < need do
			cap *= 2
		end
		local nb = bcreate(cap)
		bcopy(nb, 0, buf, 0, self._len)
		self._buf = nb
	end
	if self._pos > self._len then
		buffer.fill(self._buf, self._len, 0, self._pos - self._len)
	end
	return true
end

local function wrote(self, n: number)
	local p = self._pos + n
	self._pos = p
	if p > self._len then
		self._len = p
	end
	if not self._dirty then
		self._dirty = true
	end
	pendingFlush[self] = true
end

-- write tmp8[0..n-1] (flipped for big endian)
local function writeN(self, n: number): boolean
	if not ensureWrite(self, n) then
		return false
	end
	if self.big_endian and n > 1 then
		for i = 0, n - 1 do
			writeu8(self._buf, self._pos + i, readu8(tmp8, n - 1 - i))
		end
	else
		bcopy(self._buf, self._pos, tmp8, 0, n)
	end
	wrote(self, n)
	return true
end

local function writeBytes(self, s: string): boolean
	local n = #s
	if not ensureWrite(self, n) then
		return false
	end
	if n > 0 then
		buffer.writestring(self._buf, self._pos, s)
	end
	wrote(self, n)
	return true
end

local function readBytes(self, n: number): string
	if not self._open or bit32.band(self._mode, 1) == 0 or n <= 0 then
		return ""
	end
	local pos = self._pos
	local avail = self._len - pos
	if avail < 0 then
		avail = 0
	end
	if n > avail then
		n = avail
		self._eof = true
		self._err = ERR_FILE_EOF
	end
	self._pos = pos + n
	if n == 0 then
		return ""
	end
	return buffer.readstring(self._buf, pos, n)
end

function FileAccess.get_8(self): number
	readN(self, 1)
	return readu8(tmp8, 0)
end

function FileAccess.get_16(self): number
	readN(self, 2)
	return buffer.readu16(tmp8, 0)
end

function FileAccess.get_32(self): number
	readN(self, 4)
	return buffer.readu32(tmp8, 0)
end

function FileAccess.get_64(self): number
	readN(self, 8)
	local lo, hi = buffer.readu32(tmp8, 0), buffer.readi32(tmp8, 4)
	return hi * 4294967296 + lo
end

function FileAccess.get_half(self): number
	readN(self, 2)
	local h = buffer.readu16(tmp8, 0)
	local sign = h >= 0x8000 and -1 or 1
	local e = bit32.band(bit32.rshift(h, 10), 0x1F)
	local m = bit32.band(h, 0x3FF)
	if e == 0 then
		return sign * m * 2 ^ -24
	elseif e == 31 then
		return m == 0 and sign * math.huge or 0 / 0
	end
	return sign * (1 + m / 1024) * 2 ^ (e - 15)
end

function FileAccess.get_float(self): number
	readN(self, 4)
	return buffer.readf32(tmp8, 0)
end

FileAccess.get_real = FileAccess.get_float

function FileAccess.get_double(self): number
	readN(self, 8)
	return buffer.readf64(tmp8, 0)
end

function FileAccess.get_buffer(self, length: number)
	return Marshal.stringToBytes(readBytes(self, length))
end

function FileAccess.get_as_text(self, skipCr: boolean?): string
	return utf8Text(buffer.readstring(self._buf, 0, self._len), skipCr)
end

function FileAccess.get_as_utf8_string(self, skipCr: boolean?): string
	return FileAccess.get_as_text(self, skipCr)
end

function FileAccess.get_line(self): string
	if not self._open or bit32.band(self._mode, 1) == 0 then
		return ""
	end
	local pos, len = self._pos, self._len
	if pos >= len then
		self._pos = pos + 0
		self._eof = true
		self._err = ERR_FILE_EOF
		return ""
	end
	local s = buffer.readstring(self._buf, pos, len - pos)
	local stop = sfind(s, "[\n%z]")
	local lineStr
	if stop then
		lineStr = ssub(s, 1, stop - 1)
		self._pos = pos + stop
	else
		lineStr = s
		self._pos = len
		-- the read that hit the end sets eof
		self._eof = true
		self._err = ERR_FILE_EOF
	end
	if sfind(lineStr, "\r", 1, true) then
		lineStr = string.gsub(lineStr, "\r", "")
	end
	return lineStr
end

function FileAccess.get_csv_line(self, delim: string?)
	delim = delim or ","
	local d = sbyte(delim, 1)
	local lineStr = ""
	repeat
		if self._eof then
			break
		end
		lineStr ..= FileAccess.get_line(self) .. "\n"
		local _, qc = string.gsub(lineStr, '"', '"')
	until qc % 2 == 0
	lineStr = ssub(lineStr, 1, -2)
	local out = Array.new()
	local inQuote = false
	local cur = {}
	local i = 1
	local n = #lineStr
	while i <= n do
		local c = sbyte(lineStr, i)
		if not inQuote and c == d then
			out:append(table.concat(cur))
			cur = {}
		elseif c == 34 then
			if inQuote and sbyte(lineStr, i + 1) == 34 then
				table.insert(cur, '"')
				i += 1
			else
				inQuote = not inQuote
			end
		else
			table.insert(cur, string.char(c))
		end
		i += 1
	end
	out:append(table.concat(cur))
	return out
end

function FileAccess.get_pascal_string(self): string
	local n = FileAccess.get_32(self)
	return readBytes(self, n)
end

function FileAccess.get_var(self, _allowObjects: boolean?)
	local n = FileAccess.get_32(self)
	local pos = self._pos
	if pos + n > self._len then
		self._pos = self._len
		self._eof = true
		self._err = ERR_FILE_EOF
		return nil
	end
	self._pos = pos + n
	local ok, v = Marshal.decodeBuffer(self._buf, pos, pos + n)
	if not ok then
		Platform.warn("FileAccess.get_var: Error when trying to decode Variant (" .. tostring(v) .. ")")
		return nil
	end
	return v
end

function FileAccess.store_8(self, v: number): boolean
	writeu8(tmp8, 0, v % 256)
	return writeN(self, 1)
end

function FileAccess.store_16(self, v: number): boolean
	buffer.writeu16(tmp8, 0, v % 65536)
	return writeN(self, 2)
end

function FileAccess.store_32(self, v: number): boolean
	buffer.writeu32(tmp8, 0, v % 4294967296)
	return writeN(self, 4)
end

function FileAccess.store_64(self, v: number): boolean
	local lo = v % 4294967296
	local hi = math.floor(v / 4294967296) % 4294967296
	buffer.writeu32(tmp8, 0, lo)
	buffer.writeu32(tmp8, 4, hi)
	return writeN(self, 8)
end

function FileAccess.store_half(self, v: number): boolean
	-- round to the nearest half float
	local h
	if v ~= v then
		h = 0x7E00
	else
		local sign = (v < 0 or (v == 0 and 1 / v < 0)) and 0x8000 or 0
		local a = math.abs(v)
		if a >= 65520 then
			h = sign + 0x7C00
		elseif a < 2 ^ -14 then
			h = sign + math.floor(a / 2 ^ -24 + 0.5)
		else
			local e = math.floor(math.log(a, 2))
			local m = math.floor((a / 2 ^ e - 1) * 1024 + 0.5)
			if m == 1024 then
				m = 0
				e += 1
			end
			h = sign + (e + 15) * 1024 + m
		end
	end
	buffer.writeu16(tmp8, 0, h)
	return writeN(self, 2)
end

function FileAccess.store_float(self, v: number): boolean
	buffer.writef32(tmp8, 0, v)
	return writeN(self, 4)
end

FileAccess.store_real = FileAccess.store_float

function FileAccess.store_double(self, v: number): boolean
	buffer.writef64(tmp8, 0, v)
	return writeN(self, 8)
end

function FileAccess.store_buffer(self, data): boolean
	return writeBytes(self, toByteString(data))
end

function FileAccess.store_string(self, s: string): boolean
	return writeBytes(self, Variant.str(s))
end

function FileAccess.store_line(self, s: string): boolean
	return writeBytes(self, Variant.str(s) .. "\n")
end

function FileAccess.store_pascal_string(self, s: string): boolean
	s = Variant.str(s)
	return FileAccess.store_32(self, #s) and writeBytes(self, s)
end

function FileAccess.store_csv_line(self, values, delim: string?): boolean
	delim = delim or ","
	local parts = {}
	local n = values and values.n or 0
	for i = 0, n - 1 do
		local v = Variant.str(values[i])
		if sfind(v, '"', 1, true) or sfind(v, delim, 1, true) or sfind(v, "\n", 1, true) then
			v = '"' .. string.gsub(v, '"', '""') .. '"'
		end
		parts[i + 1] = v
	end
	return FileAccess.store_line(self, table.concat(parts, delim))
end

function FileAccess.store_var(self, value, _fullObjects: boolean?): boolean
	local ok, bytes = pcall(Marshal.encode, value)
	if not ok then
		Platform.warn("FileAccess.store_var: Error when trying to encode Variant (" .. tostring(bytes) .. ")")
		return false
	end
	return FileAccess.store_32(self, #bytes) and writeBytes(self, bytes)
end

function FileAccess.is_big_endian(self): boolean
	return self.big_endian
end

---------------------------------------------------------------------------------------------
-- DirAccess (core/io/dir_access.cpp)
---------------------------------------------------------------------------------------------
local DirAccess = Class.native("DirAccess", RefCounted)
Class.prop(DirAccess, "include_navigational", false)
Class.prop(DirAccess, "include_hidden", false)
DirAccess._cwd = "res://"
DirAccess._curDir = false

local lastDirError = OK

local function resolve(self, path: string)
	return normalize(path, self and self._cwd or nil)
end

function DirAccess.open(path: string)
	local scheme, full = normalize(path)
	if scheme == nil or not dirExists(full, scheme) then
		lastDirError = ERR_INVALID_PARAMETER
		return nil
	end
	lastDirError = OK
	local d = Class.instantiate(DirAccess)
	d._cwd = full
	return d
end

function DirAccess.get_open_error(): number
	return lastDirError
end

function DirAccess.dir_exists_absolute(path: string): boolean
	local scheme, full = normalize(path)
	return dirExists(full, scheme)
end

local function makeDir(full: string, scheme): number
	if scheme ~= "user://" then
		return ERR_UNAVAILABLE
	end
	if userDirExists(full) or userFileExists(full) then
		return ERR_ALREADY_EXISTS
	end
	if not userDirExists(parentOf(full)) then
		return ERR_CANT_CREATE
	end
	ensureStore()[full .. "/"] = ""
	persist(full .. "/")
	return OK
end

local function makeDirRecursive(full: string, scheme): number
	if scheme == nil then
		return ERR_INVALID_PARAMETER
	end
	local root = scheme
	local rest = ssub(full, #root + 1)
	local cur = root
	for part in string.gmatch(rest, "[^/]+") do
		cur = cur == root and (root .. part) or (cur .. "/" .. part)
		local err = makeDir(cur, scheme)
		if err ~= OK and err ~= ERR_ALREADY_EXISTS then
			return err
		end
	end
	return OK
end

local function removePath(full: string, scheme): number
	if scheme ~= "user://" then
		return FAILED
	end
	local s = ensureStore()
	if s[full] ~= nil then
		s[full] = nil
		persist(full)
		return OK
	end
	if full ~= "user://" and s[full .. "/"] ~= nil then
		local names = listDir(full, scheme)
		if #names > 0 then
			return FAILED
		end
		s[full .. "/"] = nil
		persist(full .. "/")
		return OK
	end
	return FAILED
end

local function renamePath(fromFull: string, fromScheme, toFull: string, toScheme): number
	if fromScheme ~= "user://" or toScheme ~= "user://" then
		return FAILED
	end
	local s = ensureStore()
	if fromFull == toFull then
		return OK
	end
	if not userDirExists(parentOf(toFull)) then
		return FAILED
	end
	if s[fromFull] ~= nil then
		if s[toFull .. "/"] ~= nil then
			return FAILED
		end
		s[toFull] = s[fromFull]
		s[fromFull] = nil
		persist(fromFull)
		persist(toFull)
		return OK
	end
	if fromFull ~= "user://" and s[fromFull .. "/"] ~= nil then
		if s[toFull] ~= nil or s[toFull .. "/"] ~= nil then
			return FAILED
		end
		if ssub(toFull, 1, #fromFull + 1) == fromFull .. "/" then
			return FAILED
		end
		local prefix = fromFull .. "/"
		local moves = {}
		for k, v in s do
			if ssub(k, 1, #prefix) == prefix then
				moves[k] = v
			end
		end
		for k, v in moves do
			s[k] = nil
			s[toFull .. "/" .. ssub(k, #prefix + 1)] = v
		end
		persist(fromFull .. "/")
		persist(toFull .. "/")
		return OK
	end
	return FAILED
end

local function copyPath(fromFull: string, fromScheme, toFull: string, toScheme): number
	local content = readFile(fromFull, fromScheme)
	if content == nil then
		return ERR_FILE_NOT_FOUND
	end
	if toScheme ~= "user://" then
		return ERR_FILE_CANT_OPEN
	end
	if not userDirExists(parentOf(toFull)) or userDirExists(toFull) then
		return ERR_FILE_CANT_OPEN
	end
	writeUserFile(toFull, content)
	return OK
end

function DirAccess.make_dir_absolute(path: string): number
	local scheme, full = normalize(path)
	if scheme == nil then
		return ERR_INVALID_PARAMETER
	end
	return makeDir(full, scheme)
end

function DirAccess.make_dir_recursive_absolute(path: string): number
	local scheme, full = normalize(path)
	return makeDirRecursive(full, scheme)
end

function DirAccess.remove_absolute(path: string): number
	local scheme, full = normalize(path)
	return removePath(full, scheme)
end

function DirAccess.rename_absolute(from: string, to: string): number
	local s1, f1 = normalize(from)
	local s2, f2 = normalize(to)
	return renamePath(f1, s1, f2, s2)
end

function DirAccess.copy_absolute(from: string, to: string, _chmod): number
	local s1, f1 = normalize(from)
	local s2, f2 = normalize(to)
	return copyPath(f1, s1, f2, s2)
end

local function contents(full: string, scheme, wantDirs: boolean, hidden: boolean)
	local out = {}
	if dirExists(full, scheme) then
		local names, isDir = listDir(full, scheme)
		for _, n in names do
			if isDir[n] == wantDirs and (hidden or ssub(n, 1, 1) ~= ".") then
				table.insert(out, n)
			end
		end
	end
	table.sort(out) -- PackedStringArray::sort
	return Array.from(out)
end

function DirAccess.get_files_at(path: string)
	local scheme, full = normalize(path)
	if not dirExists(full, scheme) then
		return Array.new()
	end
	return contents(full, scheme, false, false)
end

function DirAccess.get_directories_at(path: string)
	local scheme, full = normalize(path)
	if not dirExists(full, scheme) then
		return Array.new()
	end
	return contents(full, scheme, true, false)
end

function DirAccess.get_drive_count(): number
	return 0
end

function DirAccess.get_drive_name(_idx: number): string
	return ""
end

function DirAccess.create_temp(_prefix, _keep)
	return nil
end

-- instance --------------------------------------------------------------------------------
function DirAccess.list_dir_begin(self): number
	local scheme = ssub(self._cwd, 1, 6) == "res://" and "res://" or "user://"
	local names, isDir = listDir(self._cwd, scheme)
	local list = { ".", ".." }
	local dirs = { ["."] = true, [".."] = true }
	for _, n in names do
		table.insert(list, n)
		dirs[n] = isDir[n]
	end
	self._list = list
	self._listDirs = dirs
	self._listIdx = 0
	self._curDir = false
	return OK
end

function DirAccess.get_next(self): string
	local list = self._list
	if list == nil then
		return ""
	end
	while true do
		local i = self._listIdx + 1
		self._listIdx = i
		local n = list[i]
		if n == nil then
			self._curDir = false
			self._list = nil
			return ""
		end
		self._curDir = self._listDirs[n] == true
		local nav = n == "." or n == ".."
		if (self.include_navigational or not nav) and (self.include_hidden or nav or ssub(n, 1, 1) ~= ".") then
			return n
		end
	end
end

function DirAccess.current_is_dir(self): boolean
	return self._curDir == true
end

function DirAccess.current_is_hidden(self): boolean
	local list = self._list
	local n = list and list[self._listIdx]
	return n ~= nil and n ~= "." and n ~= ".." and ssub(n, 1, 1) == "."
end

function DirAccess.list_dir_end(self)
	self._list = nil
	self._curDir = false
end

function DirAccess.get_files(self)
	local scheme = ssub(self._cwd, 1, 6) == "res://" and "res://" or "user://"
	return contents(self._cwd, scheme, false, self.include_hidden)
end

function DirAccess.get_directories(self)
	local scheme = ssub(self._cwd, 1, 6) == "res://" and "res://" or "user://"
	return contents(self._cwd, scheme, true, self.include_hidden)
end

function DirAccess.get_current_dir(self, _includeDrive: boolean?): string
	return self._cwd
end

function DirAccess.get_current_drive(_self): number
	return 0
end

function DirAccess.change_dir(self, to: string): number
	local scheme, full = resolve(self, to)
	if scheme == nil or not dirExists(full, scheme) then
		return ERR_INVALID_PARAMETER
	end
	self._cwd = full
	return OK
end

function DirAccess.dir_exists(self, path: string): boolean
	local scheme, full = resolve(self, path)
	return dirExists(full, scheme)
end

function DirAccess.file_exists(self, path: string): boolean
	local scheme, full = resolve(self, path)
	return fileExists(full, scheme)
end

function DirAccess.make_dir(self, path: string): number
	local scheme, full = resolve(self, path)
	if scheme == nil then
		return ERR_INVALID_PARAMETER
	end
	return makeDir(full, scheme)
end

function DirAccess.make_dir_recursive(self, path: string): number
	local scheme, full = resolve(self, path)
	return makeDirRecursive(full, scheme)
end

function DirAccess.remove(self, path: string): number
	local scheme, full = resolve(self, path)
	return removePath(full, scheme)
end

function DirAccess.rename(self, from: string, to: string): number
	local s1, f1 = resolve(self, from)
	local s2, f2 = resolve(self, to)
	return renamePath(f1, s1, f2, s2)
end

function DirAccess.copy(self, from: string, to: string, _chmod): number
	local s1, f1 = resolve(self, from)
	local s2, f2 = resolve(self, to)
	return copyPath(f1, s1, f2, s2)
end

function DirAccess.get_space_left(_self): number
	return 1073741824
end

function DirAccess.is_link(_self, _path): boolean
	return false
end

function DirAccess.read_link(_self, path: string): string
	return path
end

function DirAccess.create_link(_self, _source, _target): number
	return FAILED
end

function DirAccess.is_bundle(_self, _path): boolean
	return false
end

function DirAccess.is_case_sensitive(_self, _path): boolean
	return true
end

function DirAccess.get_filesystem_type(_self): string
	return "VIRTUAL"
end

function DirAccess.erase_contents_recursive(self): number
	local scheme = ssub(self._cwd, 1, 6) == "res://" and "res://" or "user://"
	if scheme ~= "user://" then
		return FAILED
	end
	local prefix = self._cwd == "user://" and "user://" or self._cwd .. "/"
	local s = ensureStore()
	local victims = {}
	for k in s do
		if #k > #prefix and ssub(k, 1, #prefix) == prefix then
			table.insert(victims, k)
		end
	end
	for _, k in victims do
		s[k] = nil
	end
	persist(prefix)
	return OK
end

---------------------------------------------------------------------------------------------
-- JSON (core/io/json.cpp; the codec is core/Json.luau)
---------------------------------------------------------------------------------------------
local JSON = Class.native("JSON", Resource)
JSON._errLine = 0
JSON._errMsg = ""
JSON._text = ""

function JSON.parse(self, text: string, keepText: boolean?): number
	text = text == nil and "" or Variant.str(text)
	local err, value, msg, ln = Json.parse(text)
	if err == OK then
		self.data = value
		self._errLine = 0
	else
		self._errMsg = msg
		self._errLine = ln
	end
	if keepText then
		self._text = text
	end
	return err
end

function JSON.get_data(self)
	return self.data
end

-- (no Class.prop setter on purpose: "data" is a common script member name)
function JSON.set_data(self, v)
	self.data = v
	self._text = ""
end

function JSON.get_parsed_text(self): string
	return self._text
end

function JSON.get_error_line(self): number
	return self._errLine
end

function JSON.get_error_message(self): string
	return self._errMsg
end

function JSON.stringify(data, indent: string?, sortKeys: boolean?, fullPrecision: boolean?): string
	return Json.stringify(data, indent, sortKeys, fullPrecision)
end

function JSON.parse_string(text: string)
	local err, value, msg, ln = Json.parse(text == nil and "" or Variant.str(text))
	if err ~= OK then
		Platform.warn(string.format("Parse JSON failed. Error at line %d: %s", ln, msg))
		return nil
	end
	return value
end

-- JSON.from_native / to_native: values this runtime stores are already JSON-compatible
-- containers; full Godot type tagging is not supported.
function JSON.from_native(v, _fullObjects)
	return Variant.duplicate(v, true)
end

function JSON.to_native(v, _allowObjects)
	return Variant.duplicate(v, true)
end

---------------------------------------------------------------------------------------------
-- HTTPRequest (scene/main/http_request.cpp)
-- Game scripts on Roblox cannot reach arbitrary hosts: unless the platform provides
-- `Platform.httpRequest(url, method, headers, body, callback(result, code, headers, body))`
-- every request completes (deferred) with RESULT_CANT_CONNECT.
---------------------------------------------------------------------------------------------
local HTTPRequest = Class.native("HTTPRequest", Node)
HTTPRequest.RESULT_SUCCESS = 0
HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH = 1
HTTPRequest.RESULT_CANT_CONNECT = 2
HTTPRequest.RESULT_CANT_RESOLVE = 3
HTTPRequest.RESULT_CONNECTION_ERROR = 4
HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR = 5
HTTPRequest.RESULT_NO_RESPONSE = 6
HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED = 7
HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED = 8
HTTPRequest.RESULT_REQUEST_FAILED = 9
HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN = 10
HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR = 11
HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED = 12
HTTPRequest.RESULT_TIMEOUT = 13
Class.signal(HTTPRequest, "request_completed")
HTTPRequest._busy = false

local METHOD_NAMES = { [0] = "GET", "HEAD", "POST", "PUT", "DELETE", "OPTIONS", "TRACE", "CONNECT", "PATCH" }

local function finishRequest(self, result: number, code: number, headers, body)
	if self._freed then
		return
	end
	self._busy = false
	Object._emit(self, "request_completed", result, code, headers, body)
end

function HTTPRequest.request(self, url: string, headers, method: number?, body: string?): number
	return HTTPRequest.request_raw(self, url, headers, method, Marshal.stringToBytes(body and Variant.str(body) or ""))
end

function HTTPRequest.request_raw(self, url: string, headers, method: number?, bodyBytes): number
	if not self._tree then
		return ERR_UNCONFIGURED
	end
	if self._busy then
		return ERR_BUSY
	end
	if type(url) ~= "string" or not sfind(url, "^https?://") then
		return ERR_INVALID_PARAMETER
	end
	self._busy = true
	local f = Platform.httpRequest
	if f then
		local hs = {}
		if headers then
			for i = 0, headers.n - 1 do
				hs[i + 1] = Variant.str(headers[i])
			end
		end
		f(url, METHOD_NAMES[method or 0] or "GET", hs, toByteString(bodyBytes), function(result, code, respHeaders, respBody)
			local ha = Array.new()
			for _, h in respHeaders or {} do
				ha:append(h)
			end
			Signal.defer(finishRequest, self, result or 0, code or 0, ha, Marshal.stringToBytes(respBody or ""))
		end)
	else
		Signal.defer(finishRequest, self, HTTPRequest.RESULT_CANT_CONNECT, 0, Array.new(), Array.new())
	end
	return OK
end

function HTTPRequest.cancel_request(self)
	self._busy = false
end

function HTTPRequest.get_http_client_status(self): number
	return self._busy and 6 or 0
end

function HTTPRequest.get_downloaded_bytes(_self): number
	return 0
end

function HTTPRequest.get_body_size(_self): number
	return -1
end

function HTTPRequest.set_tls_options(_self, _options) end

function HTTPRequest.set_http_proxy(_self, _host, _port) end

function HTTPRequest.set_https_proxy(_self, _host, _port) end

---------------------------------------------------------------------------------------------
-- Marshalls (core/core_bind.cpp) and var_to_bytes / bytes_to_var
---------------------------------------------------------------------------------------------
local Marshalls = Class.native("Marshalls", Object)

local function varToBytes(v)
	return Marshal.stringToBytes(Marshal.encode(v))
end

local function bytesToVar(bytes)
	local ok, v = Marshal.decode(toByteString(bytes))
	if not ok then
		return nil
	end
	return v
end

function Marshalls.variant_to_base64(v, _fullObjects): string
	return Base64.encodeString(Marshal.encode(v))
end

function Marshalls.base64_to_variant(s: string, _allowObjects)
	local ok, v = Marshal.decode(Base64.decodeString(s))
	if not ok then
		return nil
	end
	return v
end

function Marshalls.raw_to_base64(bytes): string
	return Base64.encodeString(toByteString(bytes))
end

function Marshalls.base64_to_raw(s: string)
	return Marshal.stringToBytes(Base64.decodeString(s))
end

function Marshalls.utf8_to_base64(s: string): string
	return Base64.encodeString(s)
end

function Marshalls.base64_to_utf8(s: string): string
	return Base64.decodeString(s)
end

G.var_to_bytes = varToBytes
G.var_to_bytes_with_objects = varToBytes
G.bytes_to_var = bytesToVar
G.bytes_to_var_with_objects = bytesToVar

---------------------------------------------------------------------------------------------
-- module hooks
---------------------------------------------------------------------------------------------
-- Commit files written this frame but not closed (Godot closes them when the last reference
-- goes away, i.e. normally within the frame).
function Files.endFrame(_tree, _dt)
	if next(pendingFlush) == nil then
		return
	end
	local list = {}
	for f in pendingFlush do
		table.insert(list, f)
	end
	for _, f in list do
		if f._open then
			commit(f)
		end
		pendingFlush[f] = nil
	end
end

-- test helpers
function Files._reset()
	store = nil
	pendingFlush = {}
	lastOpenError = OK
	lastDirError = OK
end

function Files._store()
	return ensureStore()
end

Files.FileAccess = FileAccess
Files.DirAccess = DirAccess
Files.JSON = JSON
Files.HTTPRequest = HTTPRequest
Files.Marshalls = Marshalls
Files.ERR_FILE_NOT_FOUND = ERR_FILE_NOT_FOUND
Files.ERR_FILE_UNRECOGNIZED = ERR_FILE_UNRECOGNIZED
Files.ERR_FILE_CORRUPT = ERR_FILE_CORRUPT
Files.ERR_INVALID_DATA = ERR_INVALID_DATA

return Files

-- A gear-menu pick saves only BetterChat's lines of ModOptions.ini. The
-- stand-in PZAPI below has the option shapes of the game's
-- PZAPI/ModOptions.lua (value, selected, values[i].value, getValue,
-- setValue); its own save fails the test if anything calls it. Expected lines
-- are written by hand in the format that file's save writes: type|mod|id|value,
-- a list of ticks as each value followed by a space, "\r\n" line ends.
UIFont = UIFont or { Small = 1, Medium = 2, Code = 3, Large = 4 }

local function add(page, o)
	page.data[#page.data + 1] = o
	if o.id then
		page.dict[o.id] = o
	end
	return o
end

local function plain(kind, id, value)
	return {
		type = kind,
		id = id,
		value = value,
		getValue = function(s)
			return s.value
		end,
		setValue = function(s, v)
			s.value = v
		end,
	}
end

PZAPI = { ModOptions = {} }
function PZAPI.ModOptions:create(_, _)
	local page = { data = {}, dict = {} }
	function page:getOption(id)
		return self.dict[id]
	end
	function page:addTitle(name)
		add(self, { type = "title", name = name })
	end
	function page:addDescription(text)
		add(self, { type = "description", text = text })
	end
	function page:addTickBox(id, _, value)
		return add(self, plain("tickbox", id, value))
	end
	function page:addTextEntry(id, _, value)
		return add(self, plain("textentry", id, value))
	end
	function page:addComboBox(id)
		return add(self, {
			type = "combobox",
			id = id,
			values = {},
			selected = 1,
			addItem = function(s, name, isSelected)
				s.values[#s.values + 1] = name
				if isSelected then
					s.selected = #s.values
				end
			end,
			getValue = function(s)
				return s.selected
			end,
			setValue = function(s, v)
				s.selected = v
			end,
		})
	end
	function page:addMultipleTickBox(id)
		return add(self, {
			type = "multipletickbox",
			id = id,
			values = {},
			addTickBox = function(s, name, v)
				s.values[#s.values + 1] = { name = name, value = v }
			end,
			getValue = function(s, i)
				return s.values[i].value
			end,
			setValue = function(s, i, v)
				s.values[i].value = v
			end,
		})
	end
	function page:addButton(id)
		return add(self, { type = "button", id = id })
	end
	return page
end
function PZAPI.ModOptions:save()
	error("the game's whole-file save was used")
end

-- The file, as the game's reader and writer see it.
local fileLines, written, writable, halo = {}, nil, true, nil
function getFileReader(name, _)
	assert(name == "ModOptions.ini")
	local i = 0
	return {
		readLine = function()
			i = i + 1
			return fileLines[i]
		end,
		close = function() end,
	}
end
function getFileWriter(name, _, append)
	assert(name == "ModOptions.ini" and append == false, "the file is rewritten, not appended to")
	if not writable then
		return nil
	end
	written = {}
	return {
		write = function(_, s)
			written[#written + 1] = s
		end,
		close = function() end,
	}
end
function getPlayer()
	return {
		setHaloNote = function(_, text)
			halo = text
		end,
	}
end

local Settings = require("BetterChat/UI/Settings")
local page = Settings.register()
local applied = 0
Settings.onChange(function()
	applied = applied + 1
end)

-- Another mod's text with a "|" in it, a line written by a mod after the game
-- last loaded the file, a stale second layout line (the game's load would
-- read it last), and a BetterChat line for an option this build no longer has.
fileLines = {
	"textentry|OtherMod|note|before|after",
	"tickbox|BetterChat|scrollBar|false",
	"combobox|LateMod|x|2",
	"combobox|BetterChat|layout|1",
	"combobox|BetterChat|layout|3",
	"tickbox|BetterChat|oldOption|true",
}
-- Vanilla's load leaves an emptied text entry as nil.
page:getOption("mentionWords").value = nil

assert(Settings.set({ id = "layout", value = 4 }))
assert(page:getOption("layout"):getValue() == 4 and applied == 1, "the change applies")
local expected = {
	"textentry|OtherMod|note|before|after\r\n",
	"tickbox|BetterChat|scrollBar|false\r\n",
	"combobox|LateMod|x|2\r\n",
	"combobox|BetterChat|layout|4\r\n",
	"tickbox|BetterChat|oldOption|true\r\n",
	"combobox|BetterChat|theme|1\r\n",
	"combobox|BetterChat|jumpButtons|1\r\n",
	"combobox|BetterChat|keptLines|1\r\n",
	"tickbox|BetterChat|tabsFollow|true\r\n",
	"multipletickbox|BetterChat|tabsShown|true true true true true true true true \r\n",
	"textentry|BetterChat|tabsOrder|Everything, All, Say, Shout, Whisper, Faction, Safehouse, Admin\r\n",
	"combobox|BetterChat|afterSend|1\r\n",
	"tickbox|BetterChat|toastMentions|true\r\n",
	"tickbox|BetterChat|mentionSound|true\r\n",
	"textentry|BetterChat|mentionWords|\r\n",
	"multipletickbox|BetterChat|relayStreams2|false false false false false \r\n",
	"tickbox|BetterChat|relayNotifyOnly|false\r\n",
	"tickbox|BetterChat|relayReply|false\r\n",
}
assert(table.concat(written) == table.concat(expected), "written:\n" .. table.concat(written))
assert(halo == nil)

-- One tick of a list: only that tick changes in BetterChat's line.
fileLines = expected
for i, line in ipairs(fileLines) do
	fileLines[i] = string.gsub(line, "\r\n$", "")
end
assert(Settings.set({ id = "tabsShown", index = 2, value = false }))
assert(written[10] == "multipletickbox|BetterChat|tabsShown|true false true true true true true true \r\n", written[10])
assert(written[1] == "textentry|OtherMod|note|before|after\r\n" and #written == 18)

-- The stream tabs' right-click menu saves the same way: Say moved first is written as the full
-- list (Say, then the rest in the default order), every other line as it was.
fileLines = {}
for i, line in ipairs(written) do
	fileLines[i] = string.gsub(line, "\r\n$", "")
end
Settings.setTabsOrder({ "say", "all", "general", "yell", "whisper", "faction", "safehouse", "admin" })
assert(
	written[11] == "textentry|BetterChat|tabsOrder|Say, Everything, All, Shout, Whisper, Faction, Safehouse, Admin\r\n",
	written[11]
)
local changed = 0
for i, line in ipairs(written) do
	if line ~= fileLines[i] .. "\r\n" then
		changed = changed + 1
	end
end
assert(changed == 1 and written[1] == "textentry|OtherMod|note|before|after\r\n" and #written == 18)
-- Showing two hidden tabs at once (Show hidden tabs) sets both ticks in one save.
Settings.setTabsShown({ say = true, yell = false })
assert(written[10] == "multipletickbox|BetterChat|tabsShown|true true false true true true true true \r\n", written[10])

-- A file that cannot be written: the change still applies, nothing is
-- written, and the player is told it is for this session only.
writable, written = false, nil
assert(Settings.set({ id = "scrollBar", value = true }))
assert(page:getOption("scrollBar"):getValue() == true and applied == 5, "applied again (two tab saves came before)")
assert(written == nil)
assert(halo and string.find(halo, "this session only", 1, true), tostring(halo))

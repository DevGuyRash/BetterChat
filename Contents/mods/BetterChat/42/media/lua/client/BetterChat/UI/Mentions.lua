-- Highlights chat lines that mention the player: a coloured "@" before the
-- line, so a mention stands out while scrolling back. The match itself is the
-- engine's (BetterChat.mentionsPlayer: literal, case-insensitive, whole-word).
--
-- No vanilla function is replaced. Event listeners run in the order they were
-- added, and install() runs after ISChat.createChat registered vanilla's
-- addLineInChat, so this listener sees each line right after vanilla appended
-- it. That keeps working alongside other mods that wrap addLineInChat.
local Theme = require("BetterChat/UI/Theme")

local Mentions = {}

local installed = false
-- Messages marked as mentions, so a vanilla rebuild of the lines (timestamp,
-- tag or font toggles) can mark them again. The game's Lua ignores weak
-- tables, so the set is capped by hand: the oldest marks are forgotten once
-- more are kept than any chat tab can show.
local MAX_MARKS = 256
-- A ring of the marked messages in arrival order: slots head..tail are live.
local marked, ring, head, tail = {}, {}, 1, 0

local function remember(message)
	if marked[message] then
		return
	end
	marked[message] = true
	tail = tail + 1
	ring[tail] = message
	if tail - head + 1 > MAX_MARKS then
		marked[ring[head]] = nil
		ring[head] = nil
		head = head + 1
	end
end

local function marker()
	return Theme.rgbTag(Theme.get().warn) .. "@ "
end

-- Same result as vanilla's rebuild loop (ISChat), but joined once: appending
-- line by line copies the growing text for every line.
local function rebuild(chatText)
	local text = table.concat(chatText.chatTextLines)
	chatText.text = string.gsub(text, " <LINE> $", "")
	chatText:paginate()
end

local function mentionsMe(message)
	local player = getPlayer()
	if not player or not message or not BetterChat.mentionsPlayer then
		return false
	end
	local author = message:getAuthor()
	if author == nil or author == player:getUsername() or message:isServerAlert() then
		return false
	end
	return BetterChat.mentionsPlayer(message:getText(), player:getUsername(), player:getFullName())
end

local function onMessage(message, tabID)
	local chat = ISChat.instance
	if not chat or not mentionsMe(message) then
		return
	end
	for _, tab in ipairs(chat.tabs or {}) do
		-- Only when vanilla actually added this message (it skips muted
		-- authors, and then there is nothing to mark).
		if tab.tabID == tabID and tab.chatMessages[#tab.chatMessages] == message then
			local lines = tab.chatTextLines
			local last = lines[#lines]
			if last then
				local vscroll = tab.vscroll
				local atBottom = tab:getScrollHeight() <= tab:getHeight() or (vscroll and vscroll.pos == 1)
				lines[#lines] = marker() .. last
				remember(message)
				rebuild(tab)
				if atBottom then
					tab:setYScroll(-10000)
				end
			end
			return
		end
	end
end

-- Vanilla's rebuild writes one line per retained message, in order; mark the
-- ones that were mentions again. This runs only when the player toggles a
-- chat display option.
local function remark(chat)
	for _, tab in ipairs(chat.tabs or {}) do
		local any = false
		local lines, messages = tab.chatTextLines, tab.chatMessages
		if #lines == #messages then
			for i = 1, #messages do
				if marked[messages[i]] then
					lines[i] = marker() .. lines[i]
					any = true
				end
			end
		end
		if any then
			rebuild(tab)
		end
	end
end

function Mentions.install()
	if installed then
		return
	end
	installed = true
	Events.OnAddMessage.Add(onMessage)
	local updatePrefixes = ISChat.updateChatPrefixSettings
	ISChat.updateChatPrefixSettings = function(self, ...)
		updatePrefixes(self, ...)
		remark(self)
	end
end

return Mentions

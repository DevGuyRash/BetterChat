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
-- Vanilla's chat text keeps at most this many lines, so a rebuild never
-- shows older messages than the newest this many of a tab.
local REMARK_MAX = 500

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

-- Whether a message mentions the player (the engine's match; never the
-- player's own lines or server alerts).
Mentions.mentions = mentionsMe

-- A line as it should read: marked when its message was a mention. For the
-- history window, which lays older lines out again from their messages.
function Mentions.decorate(message, line)
	if mentionsMe(message) then
		return marker() .. line
	end
	return line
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
-- mentions again by the same match rather than remembering marks (the game's
-- Lua ignores weak tables, so remembered marks need a cap that can evict a
-- line still shown). This runs only when the player toggles a chat display
-- option, over at most REMARK_MAX messages per tab. The chat history may
-- paint fewer lines than it holds messages (the newest ones), so lines are
-- matched to messages from the end.
local function remark(chat)
	for _, tab in ipairs(chat.tabs or {}) do
		local any = false
		local lines, messages = tab.chatTextLines, tab.chatMessages
		local skip = #messages - #lines
		if skip >= 0 then
			for i = math.max(1, #lines - REMARK_MAX + 1), #lines do
				if mentionsMe(messages[skip + i]) then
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
		-- Whoever remembers rows (the chat history) takes them as marked.
		if Mentions.afterRemark then
			Mentions.afterRemark(self)
		end
	end
end

return Mentions

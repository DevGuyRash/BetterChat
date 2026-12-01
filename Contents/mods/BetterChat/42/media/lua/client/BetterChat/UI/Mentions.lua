-- Highlights chat lines that mention the player: an accent-coloured "@"
-- before the line, so a mention stands out while scrolling back. The match
-- itself is the engine's (BetterChat.mentionsPlayer: literal, whole-word).
--
-- Vanilla registers ISChat.addLineInChat with OnAddMessage by function
-- identity inside ISChat.createChat, so the decorator replaces the global
-- before the chat exists and swaps the registration when it already does.
local Theme = require("BetterChat/UI/Theme")

local Mentions = {}

local vanillaAdd = nil

local function rebuild(chatText)
	local text = ""
	local lines = chatText.chatTextLines
	for i = 1, #lines do
		local line = lines[i]
		if i == #lines then
			line = string.gsub(line, " <LINE> $", "")
		end
		text = text .. line
	end
	chatText.text = text
	chatText:paginate()
end

local function decorate(message, tabID)
	vanillaAdd(message, tabID)
	local chat = ISChat.instance
	local player = getPlayer()
	if not chat or not player or not message or not BetterChat.mentionsPlayer then
		return
	end
	local author = message:getAuthor()
	if author == nil or author == player:getUsername() or message:isServerAlert() then
		return
	end
	if not BetterChat.mentionsPlayer(message:getText(), player:getUsername(), player:getFullName()) then
		return
	end
	for _, tab in ipairs(chat.tabs or {}) do
		-- Only when vanilla actually added this message (a muted author is
		-- skipped by vanilla, and then there is nothing to mark).
		if tab.tabID == tabID and tab.chatMessages[#tab.chatMessages] == message then
			local lines = tab.chatTextLines
			local last = lines[#lines]
			if last then
				local vscroll = tab.vscroll
				local atBottom = tab:getScrollHeight() <= tab:getHeight() or (vscroll and vscroll.pos == 1)
				lines[#lines] = Theme.rgbTag(Theme.get().accent) .. "@ " .. last
				rebuild(tab)
				if atBottom then
					tab:setYScroll(-10000)
				end
			end
			return
		end
	end
end

function Mentions.install()
	if vanillaAdd then
		return
	end
	vanillaAdd = ISChat.addLineInChat
	ISChat.addLineInChat = decorate
	if ISChat.instance then
		Events.OnAddMessage.Remove(vanillaAdd)
		Events.OnAddMessage.Add(decorate)
	end
end

return Mentions

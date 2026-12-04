-- The UI's only doorway into the engine. Widgets call these functions and
-- never reach into engine modules directly, so the engine can change shape
-- without touching any widget. Each function is bound in Port.bind() once the
-- engine is available; until then the UI shows nothing it cannot back up.
local Port = {}

local engine = nil
local listeners = {}

-- Bound by the integration layer with the engine's real interface.
function Port.bind(api)
	engine = api
end

function Port.ready()
	return engine ~= nil
end

local function call(name, ...)
	if not engine or not engine[name] then
		return nil
	end
	return engine[name](...)
end

-- Streams the player could pick, in display order:
-- { id, label, command, available = bool, reason = string|nil }
function Port.streams()
	return call("streams") or {}
end

-- The streams Tab may land on, in the order it goes through them: all of
-- them, or fewer and in the strip's order while the stream tabs say so (see
-- UI/StreamTabs.lua). Same rows as streams().
local cycleFilter, cycleRing = nil, nil
function Port.setCycleFilter(fn, ring)
	cycleFilter, cycleRing = fn, ring
end
function Port.cycleStreams()
	local all = Port.streams()
	if cycleRing then
		all = cycleRing(all, "id")
	end
	if not cycleFilter then
		return all
	end
	local rows = {}
	for i = 1, #all do
		if cycleFilter(all[i].id) then
			rows[#rows + 1] = all[i]
		end
	end
	return rows
end

-- The current composition: { stream = id, recipient = username|nil, text = string }
function Port.composition()
	return call("composition") or { text = "" }
end
function Port.setStream(id)
	return call("setStream", id)
end
function Port.setRecipient(username)
	return call("setRecipient", username)
end
-- Resolve an ambiguous /w line: raw is the text the choices were shown for.
function Port.chooseRecipient(raw, name)
	return call("chooseRecipient", raw, name)
end
function Port.setText(text)
	return call("setText", text)
end

function Port.onChange(fn)
	listeners[#listeners + 1] = fn
end

-- Called by the integration layer when the engine reports a change.
function Port.changed(what)
	for i = 1, #listeners do
		listeners[i](what)
	end
end

function Port.confirmedCount()
	return call("confirmedCount") or 0
end
-- Whether a typed name is "online", "offline" (a fresh full roster lacks it) or
-- "unknown"; nothing bound is unknown.
function Port.presence(username)
	return call("presence", username) or "unknown"
end
-- The suggestion for a fragment: name, and true when it only starts a word.
function Port.suggest(fragment)
	return call("suggest", fragment)
end
-- All completion candidates for a fragment, and whether the first is exact.
function Port.candidates(fragment)
	return call("candidates", fragment)
end
-- Refresh who is online (throttled by the engine); returns a number that
-- changes whenever the set of known names does.
function Port.rosterTick()
	return call("rosterTick") or 0
end
function Port.resetCompletion()
	return call("resetCompletion")
end

-- Roster entries matching `query` ("" for all), already ranked:
-- { username, displayName, source, seenAgo, pinned, recent }
function Port.roster(query)
	return call("roster", query or "") or {}
end
function Port.setPinned(username, pinned)
	return call("setPinned", username, pinned)
end

-- Whether the composition can be sent now, and why not.
function Port.canSend()
	return call("canSend")
end
function Port.send()
	return call("send")
end
function Port.slowModeRemainingMs()
	return call("slowModeRemainingMs") or 0
end
function Port.characterLimit()
	return call("characterLimit")
end

-- Whether a username can be represented on the wire, and why not.
function Port.recipientProblem(username)
	return call("recipientProblem", username)
end

function Port.historyStep(step)
	return call("historyStep", step)
end

-- Whisper conversations, newest first:
-- { partner, last, at, outgoing = bool, unread = n }
function Port.conversations()
	return call("conversations") or {}
end
function Port.markConversationsRead()
	return call("markConversationsRead")
end
-- Turn the composer into a whisper to `username` and focus the message.
function Port.whisperTo(username)
	return call("whisperTo", username)
end

return Port

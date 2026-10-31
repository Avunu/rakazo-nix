--!nonstrict

-- Bar button for meeting-record. Click to start or stop a recording; a red dot
-- and timer show while it records, and a document icon while a transcript is
-- being written. Right click opens the transcripts folder (or failed/, when a
-- recording couldn't be transcribed). State comes from meeting-record-status,
-- one line: "<idle|recording|saving> <seconds> <queued> <failed> <folder>".

local status = { state = "missing", elapsed = 0, queued = 0, failed = 0, base = nil }
-- Seconds left showing a spinner after a click, until the status changes
-- (or a start that failed, e.g. no microphone, times out).
local pending = 0

local function clock(seconds)
	local h = seconds // 3600
	local m = seconds % 3600 // 60
	local s = seconds % 60
	if h > 0 then
		return string.format("%d:%02d:%02d", h, m, s)
	end
	return string.format("%d:%02d", m, s)
end

local function plural(n, word)
	return n == 1 and ("1 " .. word) or (tostring(n) .. " " .. word .. "s")
end

local function render()
	barWidget.setText("")
	if pending > 0 then
		barWidget.setGlyph("loader-2")
		barWidget.setGlyphColor("on_surface_variant")
		barWidget.setTooltip("One moment…")
	elseif status.state == "recording" then
		barWidget.setGlyph("player-record-filled")
		barWidget.setGlyphColor("error")
		barWidget.setText(clock(status.elapsed))
		barWidget.setTooltip("Recording. Click to stop.")
	elseif status.state == "saving" then
		barWidget.setGlyph("loader-2")
		barWidget.setGlyphColor("on_surface_variant")
		barWidget.setText("Saving")
		barWidget.setTooltip("Saving the recording. Name it in the box that opened.")
	elseif status.state == "missing" then
		barWidget.setGlyph("microphone-off")
		barWidget.setGlyphColor("on_surface_variant")
		barWidget.setTooltip("Meeting recorder isn't installed yet. Rebuild the system.")
	elseif status.failed > 0 then
		barWidget.setGlyph("alert-triangle")
		barWidget.setGlyphColor("error")
		barWidget.setTooltip(
			plural(status.failed, "recording") .. " couldn't be transcribed. Right-click to see why. Click to record."
		)
	elseif status.queued > 0 then
		barWidget.setGlyph("file-text")
		barWidget.setGlyphColor("primary")
		barWidget.setTooltip(
			"Writing the transcript ("
				.. plural(status.queued, "recording")
				.. " waiting). You'll get a notification. Click to record another."
		)
	else
		barWidget.setGlyph("microphone")
		barWidget.setGlyphColor("on_surface")
		barWidget.setTooltip("Click to record a meeting. Right-click for your transcripts.")
	end
end

local function refresh()
	noctalia.runAsync({ "meeting-record-status" }, function(result)
		local state, elapsed, queued, failed, base =
			string.match(result.stdout or "", "^(%a+) (%d+) (%d+) (%d+) (.-)%s*$")
		local previous = status.state
		if result.exitCode ~= 0 or state == nil then
			status = { state = "missing", elapsed = 0, queued = 0, failed = 0, base = nil }
		else
			status = {
				state = state,
				elapsed = tonumber(elapsed),
				queued = tonumber(queued),
				failed = tonumber(failed),
				base = base,
			}
		end
		if status.state ~= previous then
			pending = 0
		elseif pending > 0 then
			pending -= 1
		end
		render()
	end)
end

function update()
	refresh()
end

function onClick()
	if status.state == "missing" or status.state == "saving" then
		return
	end
	pending = 5
	render()
	noctalia.runAsync({ "meeting-record" })
end

function onRightClick()
	if status.base == nil then
		return
	end
	local folder = status.failed > 0 and "/failed" or "/transcripts"
	noctalia.runAsync({ "xdg-open", status.base .. folder })
end

noctalia.setUpdateInterval(1000)
render()
refresh()

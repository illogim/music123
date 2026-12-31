-- chat.lua - чат с ассистентом (GLM)
-- Соло-мир: мост на ПК (START_CHAT.bat, 127.0.0.1:7331)
-- Сервер SvinSMP: через GitHub issue #1 (нужен файл gh_token с токеном)
local LOCAL = "http://127.0.0.1:7331"
local REPO = "illogim/music123"
local ISSUE = 1

local GH_TOKEN = ""
do
  local tf = fs.open("gh_token", "r")
  if tf then
    GH_TOKEN = ((tf.readLine() or ""):gsub("%s+", ""))
    tf.close()
  end
end

local mode = "gh"
do
  local r = http.get(LOCAL .. "/ping")
  if r then
    r.close()
    mode = "local"
  end
end

term.clear()
term.setCursorPos(1, 1)
print("CHAT s GLM | mode: " .. mode)
if mode == "gh" then
  print("novye soobshcheniya prihodyat cherez 5-15 sek")
end
print("Enter - otpravit, pustaya stroka - vyhod")
print("")

local lastSeen = 0 -- id последнего прочитанного коммента (gh)

local function ghSend(text)
  local body = textutils.serialiseJSON({ body = "ME: " .. text })
  local h, err = http.post(
    "https://api.github.com/repos/" .. REPO .. "/issues/" .. ISSUE .. "/comments",
    body, {
      ["Authorization"] = "token " .. GH_TOKEN,
      ["Accept"] = "application/vnd.github+json",
      ["User-Agent"] = "cc-chat",
      ["Content-Type"] = "application/json",
    })
  if not h then return false, err end
  local code = h.getResponseCode and h.getResponseCode() or 0
  h.close()
  return code == 201, code
end

local function ghPoll()
  local url = "https://api.github.com/repos/" .. REPO .. "/issues/" .. ISSUE
    .. "/comments?per_page=100"
  local h = http.get(url, { ["Authorization"] = "token " .. GH_TOKEN,
                            ["User-Agent"] = "cc-chat" })
  if not h then return nil end
  local body = h.readAll()
  h.close()
  local ok, list = pcall(textutils.unserialiseJSON, body)
  if not ok or type(list) ~= "table" then return nil end
  local out = {}
  for _, c in ipairs(list) do
    c.id = tonumber(c.id) or 0
    if c.id > lastSeen and type(c.body) == "string" and c.body:sub(1, 4) == "GLM:" then
      lastSeen = math.max(lastSeen, c.id)
      out[#out + 1] = c.body:sub(6)
    elseif c.id > lastSeen then
      lastSeen = math.max(lastSeen, c.id)
    end
  end
  return out
end

local function send(text)
  if mode == "local" then
    local h = http.post(LOCAL .. "/msg", text)
    if h then h.close() return true end
    return false
  end
  local ok, err = ghSend(text)
  if not ok then
    printError("github send fail: " .. tostring(err))
  end
  return ok
end

local function pollReply()
  if mode == "local" then
    local r = http.get(LOCAL .. "/reply")
    if not r then return nil end
    local body = r.readAll()
    r.close()
    if body ~= "" then return body end
    return nil
  end
  local msgs = ghPoll()
  if type(msgs) == "table" then
    for _, m in ipairs(msgs) do
      print(m)
    end
    if #msgs > 0 then return "" end -- уже напечатано
  end
  return nil
end

-- снимок данных радара для ассистента
local function radarSnapshot()
  local names = { "create_radar:radar_bearing_2", "create_radar:monitor_2" }
  local r
  for _, nm in ipairs(names) do r = r or peripheral.wrap(nm) end
  if not r then
    for _, n in ipairs(peripheral.getNames()) do
      local p = peripheral.wrap(n)
      if p and p.getTracks then r = p break end
    end
  end
  if not r or not r.getTracks then return "radar not found (net ustroystva s getTracks)" end
  local ok, tracks = pcall(r.getTracks)
  if not ok or type(tracks) ~= "table" then return "getTracks failed" end
  local known = {}
  do
    local f = fs.open("known.lua", "r")
    if f then
      f.close()
      local ok2, t = pcall(dofile, "known.lua")
      if ok2 and type(t) == "table" then known = t end
    end
  end
  local out = { "radar data:" }
  local n = 0
  for _, t in pairs(tracks) do
    if type(t) == "table" then
      n = n + 1
      if n <= 20 then
        local p = t.position or t.pos or {}
        local id = tostring(t.id or "?")
        local nick = known[id:lower()] or known[id:gsub("%-", "")] or ""
        out[#out + 1] = string.format("%d %s %s x=%d y=%d z=%d %s",
          n, tostring(t.category or "?"), tostring(t.entityType or "?"),
          math.floor((p.x or 0) + 0.5), math.floor((p.y or 0) + 0.5),
          math.floor((p.z or 0) + 0.5), nick ~= "" and ("nick=" .. nick) or "")
      end
    end
  end
  if n == 0 then out[#out + 1] = "targets: 0" end
  out[#out + 1] = "total: " .. n
  return table.concat(out, "\n")
end

while true do
  term.write("> ")
  local msg = read()
  if not msg or msg:gsub("%s+", "") == "" then break end

  local text = msg
  if msg:sub(1, 6) == "!radar" then
    local data = radarSnapshot()
    local q = msg:sub(7)
    if q and q:gsub("%s+", "") ~= "" then
      text = data .. "\nquestion: " .. q
    else
      text = data
    end
  end

  if not send(text) then
    printError("Most/auth nedostupen. Prover START_CHAT.bat ili gh_token")
  else
    term.write("...")
    local deadline = os.clock() + 300
    while os.clock() < deadline do
      local r = pollReply()
      if r ~= nil then
        if r ~= "" then print(r) end
        break
      end
      sleep(mode == "gh" and 3 or 1)
      term.write(".")
    end
    if os.clock() >= deadline then print("timeout") end
  end
  print("")
end
print("chat closed")

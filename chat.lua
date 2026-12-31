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

while true do
  term.write("> ")
  local msg = read()
  if not msg or msg:gsub("%s+", "") == "" then break end

  if not send(msg) then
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

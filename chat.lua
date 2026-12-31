-- chat.lua - чат с GLM (Z.ai) прямо из терминала CC:Tweaked
-- Настройка: файл ai_key рядом с программой:
--   строка 1: API ключ (xxxx...)
--   строка 2: модель (напр. glm-4.5-air / glm-4.6)   [опционально]
--   строка 3: endpoint (если ключ от GLM Coding Plan:
--             https://api.z.ai/api/coding/paas/v4/chat/completions) [опционально]
-- Команды: /clear - очистить память, /quit - выход

local CFG_FILE = "ai_key"
local API = "https://api.z.ai/api/paas/v4/chat/completions"
local KEY, MODEL = "", "glm-4.5-air"
do
  local f = fs.open(CFG_FILE, "r")
  if f then
    KEY = (f.readLine() or ""):gsub("%s+", "")
    local m = f.readLine()
    if m and #m:gsub("%s+", "") > 0 then MODEL = m:gsub("%s+", "") end
    local e = f.readLine()
    if e and #e:gsub("%s+", "") > 0 then API = e:gsub("%s+", "") end
    f.close()
  end
end
if KEY == "" then
  printError("Нет файла ai_key:")
  print("  строка 1 - API ключ Z.ai")
  print("  строка 2 - модель (glm-4.5-air)")
  print("  строка 3 - endpoint (для Coding Plan)")
  return
end

local SYSTEM = "Ты — помощник игрока в Minecraft с модом ComputerCraft (Lua). "
    .. "Отвечай на русском, кратко и по делу. Если просят код на Lua для CC:Tweaked — давай готовый код."

local history = { { role = "system", content = SYSTEM } }
local MAX_CTX = 24      -- сколько сообщений помнить
local LOGFILE = "chat_log.txt"
local w, h = term.getSize()

local function saveLog(role, text)
  local f = fs.open(LOGFILE, "a")
  if f then
    f.writeLine("[" .. role .. "] " .. text:gsub("\n", " "))
    f.close()
  end
end

local function wrap(text, width)
  local out = {}
  local first = true
  for para in text:gmatch("[^\n]+") do
    if not first then out[#out + 1] = "" end
    first = false
    local line = ""
    for word in para:gmatch("%S+") do
      local cand = line == "" and word or line .. " " .. word
      if #cand <= width then
        line = cand
      else
        if line ~= "" then out[#out + 1] = line end
        while #word > width do
          out[#out + 1] = word:sub(1, width)
          word = word:sub(width + 1)
        end
        line = word
      end
    end
    if line ~= "" then out[#out + 1] = line end
  end
  return out
end

local function header()
  local old = term.getTextColor()
  term.setTextColor(colours.white)
  term.setBackgroundColor(colours.blue)
  term.setCursorPos(1, 1)
  term.write(" GLM CHAT " .. string.rep(" ", math.max(0, w - 10)) .. "/clear /quit ")
  term.setBackgroundColor(colours.black)
  term.setTextColor(old)
  print("")
end

local function spinner(done)
  local chars = { "|", "/", "-", "\\" }
  local i = 0
  while not done() do
    i = i + 1
    local x, y = term.getCursorPos()
    term.setTextColor(colours.yellow)
    term.write(chars[(i % 4) + 1])
    term.setTextColor(colours.white)
    term.setCursorPos(x, y)
    sleep(0.15)
  end
  local x, y = term.getCursorPos()
  term.clearLine()
  term.setCursorPos(x, y)
end

local function ask(userText)
  history[#history + 1] = { role = "user", content = userText }
  saveLog("ТЫ", userText)
  while #history > MAX_CTX + 1 do table.remove(history, 2) end

  local body = textutils.serialiseJSON({
    model = MODEL,
    messages = history,
    temperature = 0.6,
    stream = false,
  })

  local result, err
  local finished = false
  local function doRequest()
    local h, e = http.post(API, body, {
      ["Authorization"] = "Bearer " .. KEY,
      ["Content-Type"] = "application/json",
    })
    if not h then
      err = tostring(e or "нет соединения с " .. API)
      finished = true
      return
    end
    local code = h.getResponseCode and h.getResponseCode() or 0
    local resp = h.readAll()
    h.close()
    if code ~= 200 then
      err = "HTTP " .. code .. ": " .. resp:sub(1, 160)
      finished = true
      return
    end
    local ok, data = pcall(textutils.unserialiseJSON, resp)
    if not ok or type(data) ~= "table" then
      err = "битый ответ от API"
      finished = true
      return
    end
    local msg = data.choices and data.choices[1]
        and data.choices[1].message and data.choices[1].message.content
    if not msg then
      err = "в ответе нет сообщения: " .. resp:sub(1, 120)
      finished = true
      return
    end
    result = msg
    finished = true
  end

  parallel.waitForAny(doRequest, function() spinner(function() return finished end) end)

  term.setTextColor(colours.orange)
  if err then
    print("ОШИБКА: " .. err)
    print("(проверь ai_key / модель / интернет)")
    term.setTextColor(colours.white)
    return nil
  end
  term.setTextColor(colours.aqua)
  print("")
  for _, ln in ipairs(wrap(result, w - 1)) do
    print(" " .. ln)
  end
  term.setTextColor(colours.white)
  print("")
  history[#history + 1] = { role = "assistant", content = result }
  saveLog("GLM", result)
  return result
end

-- старт
term.clear()
term.setCursorPos(1, 1)
header()
print(" модель: " .. MODEL)
print(" /clear - забыть разговор, /quit - выход")
print("")
local inputs = {}

while true do
  term.setTextColor(colours.lime)
  term.write("> ")
  term.setTextColor(colours.white)
  local msg = read(nil, inputs)
  if msg and msg ~= "" then
    inputs[#inputs + 1] = msg
    msg = msg:gsub("^%s+", ""):gsub("%s+$", "")
    local low = msg:lower()
    if low == "/quit" or low == "/exit" then
      term.clear()
      term.setCursorPos(1, 1)
      return
    elseif low == "/clear" then
      history = { { role = "system", content = SYSTEM } }
      term.clear()
      term.setCursorPos(1, 1)
      header()
      term.setTextColor(colours.yellow)
      print(" память очищена")
      print("")
    else
      ask(msg)
    end
  end
end

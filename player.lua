-- player.lua - DFPWM-плеер для CC: Tweaked
-- Локальные .dfpwm файлы + YouTube через GitHub Actions!
-- Жмёшь U, кидаешь ссылку на ютуб (или название песни) - через 2-4 минуты
-- трек сконвертируется на GitHub и заиграет + сохранится в репозиторий.
--
-- Меню:     Up/Down - выбор, Enter - играть, U - YouTube/ссылка, Q - выход
-- При игре: Left/Right - перемотка +-10 сек, Up/Down - пред./след. трек
--           +/- - громкость, Space - пауза, Esc - меню, Q - выход
-- Запуск:   player <youtube-ссылка или ссылка на .dfpwm>

local dfpwm = require "cc.audio.dfpwm"

local CHUNK = 2048        -- байт DFPWM за один вызов playAudio (~0.34 сек)
local BPS = 48000 / 8     -- 6000 байт DFPWM в секунду
local BPMILLI = 6         -- байт DFPWM в миллисекунду
local SEEK = BPS * 10     -- 10 секунд перемотки
local START_QUEUE = 8192  -- стартовая глубина очереди, калибруется по факту

local GH_REPO = "illogim/music123"
-- токен лежит в файле gh_token рядом с плеером (первая строка - ghp_...)
local GH_TOKEN = ""
do
  local tf = fs.open("gh_token", "r")
  if tf then
    GH_TOKEN = ((tf.readLine() or ""):gsub("%s+", ""))
    tf.close()
  end
end

local ACCENT = colours.red

local speaker = peripheral.find("speaker")
if not speaker then
  printError("No speaker attached! Put a Speaker block next to this computer.")
  return
end

local files = {}
for _, name in ipairs(fs.list("/")) do
  if not fs.isDir(name) and name:lower():sub(-6) == ".dfpwm" then
    files[#files + 1] = name
  end
end
table.sort(files, function(a, b) return a:lower() < b:lower() end)

-- Сохранённые ссылки (плейлист): файл links.txt, строки "имя|url"
local LINKFILE = "links.txt"
local links = {}
do
  local lf = fs.open(LINKFILE, "r")
  if lf then
    while true do
      local line = lf.readLine()
      if not line then break end
      line = line:gsub("^%s+", ""):gsub("%s+$", "")
      if line ~= "" then
        local name, url = line:match("^(.-)|(.+)$")
        if not url then url, name = line, urlBaseName(line) end
        links[#links + 1] = { name = name, url = url }
      end
    end
    lf.close()
  end
end
local function saveLinks()
  local lf = fs.open(LINKFILE, "w")
  if not lf then return end
  for _, l in ipairs(links) do
    lf.writeLine(l.name .. "|" .. l.url)
  end
  lf.close()
end

local hasColor = term.isColor()
local w, h = term.getSize()
local volume = 1.0

local function setColors(back, fore)
  if not hasColor then
    if back == colours.black then
      back, fore = colours.black, colours.white
    else
      back, fore = colours.white, colours.black
    end
  end
  term.setBackgroundColour(back)
  term.setTextColour(fore)
end

local function fit(text, width)
  if #text <= width then return text end
  if width < 4 then return text:sub(1, width) end
  return text:sub(1, width - 3) .. "..."
end

local function urlBaseName(url)
  local name = url:match("/([^/?#]+)$") or url
  name = name:gsub("%%(%x%x)", function(hx) return string.char(tonumber(hx, 16)) end)
  return (name:gsub("%.dfpwm$", ""))
end

-- "исполнитель - название" -> название, исполнитель
local function splitName(name)
  local dash = name:find(" %- ")
  if dash then
    return name:sub(dash + 3), name:sub(1, dash - 1)
  end
  return name, nil
end

local function fmtTime(sec)
  sec = math.max(0, math.floor(sec))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

local function wrapText(text, width, maxLines)
  local lines, cur = {}, ""
  for word in text:gmatch("%S+") do
    local cand = cur == "" and word or cur .. " " .. word
    if #cand <= width then
      cur = cand
    else
      lines[#lines + 1] = cur ~= "" and cur or word:sub(1, width)
      cur = word
      if #lines >= maxLines then break end
    end
  end
  if #lines < maxLines and cur ~= "" then
    lines[#lines + 1] = fit(cur, width)
  end
  return lines
end

local function drawCentered(y, text, back, fore)
  setColors(back, fore)
  term.setCursorPos(math.floor((w - #text) / 2) + 1, y)
  term.write(text)
end

local function fillLine(y, text, back, fore)
  setColors(back, fore)
  term.setCursorPos(1, y)
  term.write(string.rep(" ", w))
  term.setCursorPos(1, y)
  term.write(" " .. fit(text, w - 2))
end

local function entryCount()
  return #files + #links + 1
end

local function drawMenu(sel)
  term.clear()
  local count = (#files + #links) .. " TRK"
  fillLine(1, "MUSIC PLAYER" .. string.rep(" ", math.max(1, w - 14 - #count)) .. count, ACCENT, colours.white)

  local listH = h - 3
  local total = entryCount()
  local top = math.min(math.max(1, sel - listH + 1), math.max(1, total - listH + 1))
  for row = 1, listH do
    local i = top + row - 1
    local y = row + 2
    if i == total then -- строка добавления ссылки
      setColors(colours.black, colours.yellow)
      term.setCursorPos(1, y)
      term.write(string.rep(" ", w))
      setColors(i == sel and ACCENT or colours.black, colours.yellow)
      term.setCursorPos(1, y)
      term.write(" N " .. fit("+ YouTube / raw URL", w - 6))
    elseif i <= #files then
      local dur = fmtTime(fs.getSize(files[i]) / BPS)
      if i == sel then
        setColors(ACCENT, colours.white)
        term.setCursorPos(1, y)
        term.write(" > " .. fit(files[i]:gsub("%.dfpwm$", ""), w - 9))
      else
        setColors(colours.black, colours.lightGrey)
        term.setCursorPos(1, y)
        term.write("   " .. fit(files[i]:gsub("%.dfpwm$", ""), w - 10))
      end
      setColors(i == sel and ACCENT or colours.black, colours.white)
      term.setCursorPos(w - 1 - #dur, y)
      term.write(dur)
    elseif i < total then
      local li = links[i - #files]
      if li then
        local nm = fit(li.name, w - 10)
        if i == sel then
          setColors(ACCENT, colours.white)
        else
          setColors(colours.black, colours.cyan)
        end
        term.setCursorPos(1, y)
        term.write(" » " .. nm)
        setColors(colours.black, colours.lightGrey)
        term.setCursorPos(w - 4, y)
        term.write("URL")
      end
    else
      setColors(colours.black, colours.lightGrey)
      term.setCursorPos(1, y)
      term.write(string.rep(" ", w))
    end
  end

  local freeK = math.floor(fs.getFreeSpace("/") / 1024)
  fillLine(h, ("U/D pick  Enter play  N add  X del  Q quit  Free:%dK  Vol:%.2f"):format(freeK, volume), colours.black, colours.lightGrey)
  term.setCursorBlink(false)
end

local function drawPlay(label, title, artist, pos, total, paused)
  term.clear()
  fillLine(1, "NOW PLAYING" .. string.rep(" ", math.max(1, w - 13 - #label)) .. label, ACCENT, colours.white)

  local y = 3
  for _, ln in ipairs(wrapText(title, w - 6, 2)) do
    drawCentered(y, ln, colours.black, colours.white)
    y = y + 1
  end
  if artist then
    drawCentered(y, fit(artist, w - 6), colours.black, colours.lightGrey)
    y = y + 1
  end

  local volY = h - 8
  local barY = h - 6
  local timesY = h - 5
  local transY = h - 3

  if paused then
    drawCentered(math.min(y + 1, volY - 1), "[ PAUSED ]", colours.black, colours.yellow)
  end

  if volY > y then
    local vbw = 8
    local vfill = math.floor(volume / 3 * vbw + 0.5)
    setColors(colours.black, colours.lightGrey)
    term.setCursorPos(3, volY)
    term.write("VOL ")
    setColors(ACCENT, colours.white)
    term.write(string.rep(" ", vfill))
    setColors(colours.grey, colours.white)
    term.write(string.rep(" ", vbw - vfill))
    setColors(colours.black, colours.lightGrey)
    term.write(string.format(" %.2f", volume))
  end

  -- прогресс-бар
  local bw = w - 4
  local frac = total and math.min(1, pos / total) or 0
  local fill = math.max(0, math.min(bw, math.floor(bw * frac + 0.5)))
  term.setCursorPos(3, barY)
  setColors(ACCENT, colours.white)
  term.write(string.rep(" ", fill))
  setColors(colours.white, colours.black)
  if fill < bw then term.write(" ") end
  setColors(colours.grey, colours.white)
  term.write(string.rep(" ", bw - fill - (fill < bw and 1 or 0)))

  -- время
  term.setCursorPos(3, timesY)
  setColors(colours.black, colours.white)
  term.write(fmtTime(pos / BPS))
  local rem = total and ("-" .. fmtTime((total - pos) / BPS)) or " LIVE"
  setColors(colours.black, colours.lightGrey)
  term.setCursorPos(w - 1 - #rem, timesY)
  term.write(rem)

  -- кнопки плеера
  local segs = {
    { "|<", false },                          -- Up    : пред. трек
    { "<<", false },                          -- Left  : -10 сек
    { paused and "[ > ]" or "[ || ]", true }, -- Space : пауза
    { ">>", false },                          -- Right : +10 сек
    { ">|", false },                          -- Down  : след. трек
  }
  local tw = 0
  for i, s in ipairs(segs) do tw = tw + #s[1] + (i < #segs and 3 or 0) end
  local x = math.floor((w - tw) / 2) + 1
  for _, s in ipairs(segs) do
    if s[2] then setColors(ACCENT, colours.white) else setColors(colours.black, colours.lightGrey) end
    term.setCursorPos(x, transY)
    term.write(s[1])
    x = x + #s[1] + 3
  end

  fillLine(h, "L/R 10s   U/D track   +/- vol   SPC pause   Esc menu", colours.black, colours.lightGrey)
  term.setCursorBlink(false)
end

-- любое событие с таймаутом: ev,p1,p2 или nil
local function pullEvent(timeout)
  local t = os.startTimer(timeout)
  while true do
    local ev, p1, p2 = os.pullEvent()
    if ev == "timer" and p1 == t then
      return nil
    elseif ev ~= "timer" then
      os.cancelTimer(t)
      return ev, p1, p2
    end
  end
end

-- открыть файл и встать на позицию target (байты)
local function reopenAt(idx, target)
  local hnd = fs.open(files[idx], "rb")
  if not hnd then return nil end
  local ok = target == 0
  if not ok and hnd.seek then
    ok = hnd.seek("set", target) ~= nil
  end
  if not ok then -- запасной путь: читаем в никуда
    local left = target
    while left > 0 do
      local c = hnd.read(math.min(16384, left))
      if not c then break end
      left = left - #c
    end
    ok = left <= 0
  end
  if not ok then
    hnd.close()
    return nil
  end
  return hnd
end

-- открыть источник (файл или URL) на позиции pos
local function openSource(src, pos)
  if src.kind == "file" then
    return reopenAt(src.idx, pos)
  end
  if not http then return nil, "HTTP is disabled on this server" end
  local headers = nil
  if pos > 0 then headers = { Range = "bytes=" .. pos .. "-" } end
  local hnd, err = http.get(src.url, headers, true)
  if not hnd then return nil, err end
  local code = hnd.getResponseCode and hnd.getResponseCode() or 200
  if pos > 0 and code ~= 206 then -- сервер не поддержал Range: мотаем чтением
    local left = pos
    while left > 0 do
      local c = hnd.read(math.min(16384, left))
      if not c then break end
      left = left - #c
    end
    if left > 0 then
      hnd.close()
      return nil, "Cannot seek in stream"
    end
  end
  return hnd
end

-- полный размер источника в байтах или nil
local function sourceSize(src, hnd)
  if src.kind == "file" then return fs.getSize(files[src.idx]) end
  local headers = hnd.getResponseHeaders and hnd.getResponseHeaders() or {}
  for k, v in pairs(headers) do
    if k:lower() == "content-length" then return tonumber(v) end
  end
  return nil
end

-- общий движок воспроизведения для файла/прямой ссылки
local function playStream(src)
  local handle, err = openSource(src, 0)
  if not handle then
    printError(tostring(err or "Cannot open source"))
    sleep(1.5)
    return "stopped"
  end

  local total = sourceSize(src, handle)
  local name = src.kind == "file" and (files[src.idx]:gsub("%.dfpwm$", "")) or urlBaseName(src.url)
  local label = src.kind == "file" and ("TRACK " .. src.idx .. "/" .. #files) or "STREAM"

  local decoder = dfpwm.make_decoder()
  local pos = 0          -- байт отправлено в динамик
  local queued = 0       -- оценка байт в очереди динамика
  local audible = 0      -- байт, которые реально прозвучали (= pos - queued)
  local target = START_QUEUE / 2   -- держим очередь примерно на этом уровне
  local nextBuffer = nil -- уже декодированный кусок, ждущий своей очереди
  local nextBytes = 0
  local srcEof = false   -- источник дочитан до конца
  local paused = false
  local request = nil
  local pendingSeek = nil
  local lastT = os.epoch("utc")
  local lastSec = -1

  local function decodeNext()
    if nextBuffer then return true end
    if srcEof then return false end
    local chunk = handle.read(CHUNK)
    if not chunk then
      srcEof = true
      return false
    end
    nextBuffer = decoder(chunk)
    nextBytes = #chunk
    return true
  end

  local function push()
    if not decodeNext() then return "eof" end
    if speaker.playAudio(nextBuffer, volume) then
      pos = pos + nextBytes
      queued = queued + nextBytes
      audible = pos - queued
      nextBuffer, nextBytes = nil, 0
      decodeNext() -- декодируем следующий кусок, пока играет текущий
      return "ok"
    end
    -- очередь полна: узнаём её реальную ёмкость и ждём опустошения
    if queued > 512 then
      target = math.max(CHUNK * 2, math.min(8192, math.floor(queued / 2)))
    end
    return "full"
  end

  local function syncClock()
    local now = os.epoch("utc")
    local consumed = math.min(math.max(0, now - lastT) * BPMILLI, queued)
    lastT = now
    queued = queued - consumed
    audible = pos - queued
  end

  local function draw(force)
    local sec = math.floor(audible / BPS)
    if force or sec ~= lastSec then
      lastSec = sec
      local title, artist = splitName(name)
      drawPlay(label, title, artist, audible, total, paused)
    end
  end

  local function restartAt(p)
    pcall(speaker.stop)
    queued = 0
    audible = p
    pos = p
    nextBuffer, nextBytes = nil, 0
    srcEof = false
    pcall(handle.close)
    local hnd, oerr = openSource(src, p)
    if not hnd then
      printError(tostring(oerr or "Cannot reopen source"))
      request = "stopped"
      return false
    end
    handle = hnd
    if total == nil then total = sourceSize(src, hnd) end
    decoder = dfpwm.make_decoder()
    lastT = os.epoch("utc")
    lastSec = -1
    return true
  end

  local function onKey(k)
    if k == keys.space then
      if paused then
        paused = false
        lastT = os.epoch("utc")
      else
        syncClock()
        restartAt(audible)
        paused = true
      end
      draw(true)
    elseif k == keys.escape then
      request = "stopped"
    elseif k == keys.left then
      pendingSeek = math.max(0, audible - SEEK)
    elseif k == keys.right then
      pendingSeek = audible + SEEK
    elseif k == keys.up then
      request = "prev"
    elseif k == keys.down then
      request = "next"
    elseif k == keys.q or k == keys.x then
      request = "quit"
    elseif k == keys.equals then
      volume = math.min(3, volume + 0.25)
      draw(true)
    elseif k == keys.minus then
      volume = math.max(0, volume - 0.25)
      draw(true)
    end
  end

  draw(true)

  while request == nil do
    if pendingSeek then
      local targetPos = pendingSeek
      if total then targetPos = math.min(targetPos, total) end
      pendingSeek = nil
      restartAt(targetPos)
      draw(true)
    end
    if request ~= nil then break end

    if paused then
      local ev, p1 = pullEvent(0.2)
      if ev == "key" then
        onKey(p1)
      elseif ev == "terminate" then
        request = "quit"
      end
    else
      syncClock()

      -- держим очередь около target: подаём по чуть-чуть, никогда
      -- не даём ей опустеть и не переполнять
      while queued < target and request == nil do
        local st = push()
        if st ~= "ok" then break end
      end

      if srcEof and queued <= 0 and not nextBuffer then
        request = "done"
      else
        local ev, p1 = pullEvent(0.02)
        if ev == "key" then
          onKey(p1)
        elseif ev == "terminate" then
          request = "quit"
        elseif ev == "speaker_audio_empty" then
          -- очередь всё-таки опустела (лаг сервера и т.п.):
          -- синхронизируемся с фактом, дальше снова держим глубину
          queued = 0
          audible = pos
          lastT = os.epoch("utc")
          lastSec = -1
        end
        draw()
      end
    end
  end

  pcall(handle.close)
  pcall(speaker.stop)
  return request or "done"
end

-- играем источник циклично, пока не остановят (Esc) или не выйдут (Q)
local function playStreamLoop(src)
  while true do
    local r = playStream(src)
    if r == "quit" then return "quit" end
    if r == "stopped" then return "stopped" end
    -- done: трек циклично повторяется
  end
end

--------------------------------------------------------------------------------
-- YouTube через GitHub Actions: dispatch -> конвертация -> ссылка через ntfy
--------------------------------------------------------------------------------

local function jsonEncode(t)
  return textutils.serialiseJSON(t)
end

local function jsonDecode(str)
  local ok, res = pcall(textutils.unserialiseJSON, str)
  if ok and type(res) == "table" then return res end
  return nil
end

-- запустить конвертацию на GitHub: true = принято
local function ghDispatch(jobid, query)
  local body = jsonEncode({
    event_type = "convert",
    client_payload = { jobid = jobid, query = query },
  })
  local h, err = http.post(
    "https://api.github.com/repos/" .. GH_REPO .. "/dispatches", body, {
      ["Authorization"] = "token " .. GH_TOKEN,
      ["Accept"] = "application/vnd.github+json",
      ["User-Agent"] = "cc-music-player",
      ["Content-Type"] = "application/json",
    })
  if not h then
    printError(tostring(err or "Cannot reach api.github.com"))
    return false
  end
  local code = h.getResponseCode and h.getResponseCode() or 0
  pcall(h.close)
  if code == 204 then return true end
  if code == 401 or code == 403 then
    printError("GitHub " .. code .. ": bad token (GH_TOKEN in player.lua)")
  elseif code == 404 then
    printError("GitHub 404: repo " .. GH_REPO .. " not found")
  else
    printError("GitHub returned " .. code)
  end
  return false
end

-- запрос на GitHub: ждём ссылку через ntfy и играем
local function playRelay(input)
  if not http then
    printError("HTTP is disabled on this server")
    sleep(1.5)
    return "stopped"
  end
  if GH_TOKEN == "" then
    printError("Нет файла gh_token - создай его и вставь токен (ghp_)")
    sleep(2)
    return "stopped"
  end

  local jobid = string.format("%x%04x", os.time(), math.random(1, 65535))
  local resTopic = "svinyt-res-" .. jobid
  drawPlay("RELAY", "Sending to GitHub...", nil, 0, nil, false)

  if not ghDispatch(jobid, input) then
    sleep(2)
    return "stopped"
  end

  local since = tostring(math.floor(os.epoch("utc") / 1000))
  local started = os.epoch("local")
  local tries = 0
  while true do
    tries = tries + 1
    drawPlay("RELAY", "Converting" .. string.rep(".", (tries % 4) + 1) .. " 2-4 min", nil, 0, nil, false)

    local resp = http.get("https://ntfy.sh/" .. resTopic .. "/json?poll=1&since=" .. since)
    if resp then
      local body = resp.readAll()
      pcall(resp.close)
      for line in body:gmatch("[^\r\n]+") do
        local ev = jsonDecode(line)
        if ev and ev.event == "message" and type(ev.message) == "string" then
          local msg = ev.message
          if msg:sub(1, 6) == "ERROR:" then
            if msg:find("bot", 1, true) then
              -- воркфлоу сам перезапускается на новом раннере - ждём дальше
            else
              printError(msg)
              sleep(2.5)
              return "stopped"
            end
          elseif msg:match("^https?://") then
            -- готово: играем прямую ссылку циклично
            return playStreamLoop({ kind = "url", url = msg })
          end
        end
      end
    end

    if (os.epoch("local") - started) / 1000 > 600 then
      printError("Timeout: GitHub did not answer in 10 min")
      sleep(2)
      return "stopped"
    end

    local ev, p1 = pullEvent(3)
    if ev == "key" and (p1 == keys.escape or p1 == keys.q) then
      return "stopped"
    elseif ev == "terminate" then
      return "quit"
    end
  end
end

-- выбор способа: локальный файл или YouTube/прямая ссылка
local function playInput(text)
  if text:match("^https?://") then
    if text:lower():sub(-6) == ".dfpwm" then
      return playStreamLoop({ kind = "url", url = text })
    end
  end
  return playRelay(text)
end

-- запрос URL/поиска в меню
local function askUrl()
  setColors(colours.black, colours.white)
  term.setCursorPos(1, h)
  term.write(string.rep(" ", w))
  term.setCursorPos(1, h)
  term.write("URL / search: ")
  term.setCursorBlink(true)
  local url = read()
  term.setCursorBlink(false)
  url = url and url:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if url == "" then return nil end
  return url
end

-- Главный цикл
local function quitNow()
  setColors(colours.black, colours.white)
  term.clear()
  term.setCursorPos(1, 1)
end

-- диалог добавления ссылки в плейлист; возвращает индекс новой записи
local function addLinkDialog()
  local text = askUrl()
  if not text then return nil end
  local def = urlBaseName(text)
  setColors(colours.black, colours.white)
  term.setCursorPos(1, h)
  term.write(string.rep(" ", w))
  term.setCursorPos(1, h)
  term.write("Name [" .. fit(def, w - 14) .. "]: ")
  term.setCursorBlink(true)
  local name = read()
  term.setCursorBlink(false)
  name = name and name:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if name == "" then name = def end
  links[#links + 1] = { name = name, url = text }
  saveLinks()
  return #files + #links
end

local sel = 1
local argInput = ...
if argInput and argInput ~= "" then
  playInput(argInput)
end

while true do
  drawMenu(sel)
  local _, key = os.pullEvent("key")
  local total = entryCount()
  if key == keys.up then
    sel = sel > 1 and sel - 1 or total
  elseif key == keys.down then
    sel = sel < total and sel + 1 or 1
  elseif key == keys.n or ((key == keys.enter or key == keys.space) and sel == total) then
    local idx = addLinkDialog()
    if idx then sel = idx end
  elseif key == keys.x and sel > #files and sel < total then
    table.remove(links, sel - #files)
    saveLinks()
    sel = math.min(sel, entryCount())
  elseif key == keys.u then
    local text = askUrl()
    if text and playInput(text) == "quit" then
      quitNow()
      return
    end
  elseif key == keys.enter or key == keys.space then
    if sel <= #files then
      local cur = sel
      while true do
        local r = playStream({ kind = "file", idx = cur })
        sel = cur
        if r == "quit" then
          quitNow()
          return
        elseif r == "next" then
          cur = cur % #files + 1
        elseif r == "prev" then
          cur = (cur - 2) % #files + 1
        elseif r == "stopped" then
          break
        else
          cur = cur -- трек доиграл до конца: циклично повторяем
        end
      end
    else
      local li = links[sel - #files]
      if li and playInput(li.url) == "quit" then
        quitNow()
        return
      end
    end
  elseif key == keys.q then
    quitNow()
    return
  end
end

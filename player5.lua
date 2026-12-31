-- player.lua - DFPWM-плеер для CC: Tweaked
-- Сам находит все .dfpwm файлы в корне компьютера.
--
-- Меню:     Up/Down - выбор, Enter - играть, Q - выход
-- При игре: Left/Right - перемотка +-10 сек (мгновенно)
--           Up/Down   - пред./след. трек
--           +/-       - громкость
--           Space     - пауза / продолжить (без задержки, с того же места)
--           Esc       - стоп в меню,  Q - выход

local dfpwm = require "cc.audio.dfpwm"

local CHUNK = 2048        -- байт DFPWM за один вызов playAudio (~0.34 сек)
local BPS = 48000 / 8     -- 6000 байт DFPWM в секунду
local BPMILLI = 6         -- байт DFPWM в миллисекунду
local SEEK = BPS * 10     -- 10 секунд перемотки
local START_QUEUE = 8192  -- стартовая глубина очереди, калибруется по факту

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

if #files == 0 then
  printError("No .dfpwm files found. Drop .dfpwm files into this computer's folder.")
  return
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

local function trackName(i)
  return (files[i]:gsub("%.dfpwm$", ""))
end

-- имя файла -> "название", "исполнитель" (без тега "(...)" в конце)
local function splitTrack(i)
  local name = (trackName(i):gsub("%s*%b()$", ""))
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

local function drawMenu(sel)
  term.clear()
  local count = ("%d TRACKS"):format(#files)
  fillLine(1, "MUSIC PLAYER" .. string.rep(" ", math.max(1, w - 14 - #count)) .. count, ACCENT, colours.white)

  local listH = h - 3
  local top = math.min(math.max(1, sel - listH + 1), math.max(1, #files - listH + 1))
  for row = 1, listH do
    local i = top + row - 1
    if i > #files then break end
    local y = row + 2
    setColors(colours.black, colours.lightGrey)
    term.setCursorPos(1, y)
    term.write(string.rep(" ", w))
    local dur = fmtTime(fs.getSize(files[i]) / BPS)
    if i == sel then
      setColors(ACCENT, colours.white)
      term.setCursorPos(1, y)
      term.write(" > " .. fit(trackName(i), w - 9))
    else
      setColors(colours.black, colours.lightGrey)
      term.setCursorPos(1, y)
      term.write("   " .. fit(trackName(i), w - 10))
    end
    setColors(i == sel and ACCENT or colours.black, colours.white)
    term.setCursorPos(w - 1 - #dur, y)
    term.write(dur)
  end

  fillLine(h, ("Up/Down pick   Enter play   Q quit   Vol: %.2f"):format(volume), colours.black, colours.lightGrey)
  term.setCursorBlink(false)
end

local function drawPlay(idx, pos, total, paused)
  term.clear()
  local right = ("TRACK %d/%d"):format(idx, #files)
  fillLine(1, "NOW PLAYING" .. string.rep(" ", math.max(1, w - 13 - #right)) .. right, ACCENT, colours.white)

  local title, artist = splitTrack(idx)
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
  local fill = math.max(0, math.min(bw, math.floor(bw * math.min(1, pos / total) + 0.5)))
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
  local rem = "-" .. fmtTime((total - pos) / BPS)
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

-- любое событие с таймаутом: ev,p1 или nil
local function pullEvent(timeout)
  local t = os.startTimer(timeout)
  while true do
    local ev, p1 = os.pullEvent()
    if ev == "timer" and p1 == t then
      return nil
    elseif ev ~= "timer" then
      os.cancelTimer(t)
      return ev, p1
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

local function playFile(idx)
  local total = fs.getSize(files[idx])
  local handle = fs.open(files[idx], "rb")
  if not handle then return "stopped" end

  local decoder = dfpwm.make_decoder()
  local pos = 0          -- байт отправлено в динамик
  local queued = 0       -- оценка байт в очереди динамика
  local audible = 0      -- байт, которые реально прозвучали (= pos - queued)
  local capacity = START_QUEUE -- реальная ёмкость очереди, узнаем по первому "full"
  local target = START_QUEUE / 2   -- держим очередь примерно на этом уровне
  local nextBuffer = nil -- уже декодированный кусок, ждущий своей очереди
  local nextBytes = 0
  local paused = false
  local request = nil
  local pendingSeek = nil
  local lastT = os.epoch("utc")
  local lastSec = -1

  local function decodeNext()
    if nextBuffer then return true end
    if pos >= total then return false end
    local chunk = handle.read(CHUNK)
    if not chunk then return false end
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
      capacity = queued
      target = math.max(CHUNK * 2, math.min(8192, math.floor(capacity / 2)))
    end
    return "full"
  end

  -- очередь играет в реальном времени: пересчитываем, что уже прозвучало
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
      drawPlay(idx, audible, total, paused)
    end
  end

  -- стоп звука + переоткрытие файла/декодера на позиции p
  local function restartAt(p)
    pcall(speaker.stop)
    queued = 0
    audible = p
    pos = p
    nextBuffer, nextBytes = nil, 0
    pcall(handle.close)
    local hnd = reopenAt(idx, p)
    if not hnd then
      request = "stopped"
      return false
    end
    handle = hnd
    decoder = dfpwm.make_decoder()
    lastT = os.epoch("utc")
    lastSec = -1
    return true
  end

  local function onPause()
    if paused then
      paused = false
      lastT = os.epoch("utc")
    else
      -- мгновенная пауза: сбрасываем очередь и запоминаем позицию,
      -- на которой реально остановился звук
      syncClock()
      restartAt(audible)
      paused = true
    end
    draw(true)
  end

  local function onKey(k)
    if k == keys.space then
      onPause()
    elseif k == keys.escape then
      request = "stopped"
    elseif k == keys.left then
      pendingSeek = audible - SEEK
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
      local targetPos = math.max(0, math.min(pendingSeek, total))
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

      if pos >= total and queued <= 0 and not nextBuffer then
        request = "done" -- всё доиграло до конца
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

-- Главный цикл
local sel = 1
while true do
  drawMenu(sel)
  local _, key = os.pullEvent("key")
  if key == keys.up then
    sel = sel > 1 and sel - 1 or #files
  elseif key == keys.down then
    sel = sel < #files and sel + 1 or 1
  elseif key == keys.enter or key == keys.space then
    local cur = sel
    while true do
      local r = playFile(cur)
      sel = cur
      if r == "quit" then
        setColors(colours.black, colours.white)
        term.clear()
        term.setCursorPos(1, 1)
        return
      elseif r == "next" then
        cur = cur % #files + 1
      elseif r == "prev" then
        cur = (cur - 2) % #files + 1
      elseif r == "stopped" then
        break
      else
        cur = cur % #files + 1 -- трек доиграл до конца
      end
    end
  elseif key == keys.q then
    setColors(colours.black, colours.white)
    term.clear()
    term.setCursorPos(1, 1)
    return
  end
end

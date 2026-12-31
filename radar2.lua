-- PC 1 / ground: radar_station check, then radar_station
-- Attach an Ender Modem to the PC and a wired modem to Radar Bearing.
local RADAR_NAMES = { "create_radar:radar_bearing_2", "create_radar:monitor_2" }
local role="TX"
local TRAVEL_SPEED = 9
local TRACK_TTL = 15
local SCAN_TIMEOUT = 6   -- seconds without a new scannedTime
local center_x, center_z, scale = -3206, -2768, 32
local autoFit, radarRange, radarName = true, nil, nil
local targets, cache, selected = {}, {}, nil
local flight, armed, message = nil, false, ""
local powers, dirty = {0,0,0,0}, true
local function clamp(x, lo, hi) return math.min(hi, math.max(lo, x)) end
local function finite(x) return type(x)=="number" and x==x and math.abs(x)<1e10 end
local function xyz(v) return v and finite(v.x) and finite(v.y) and finite(v.z) end

-- Wireless map link between two CC:Tweaked computers.
local CHANNEL=42817
local PROTOCOL="create_radar/scope/1"
local modem,side,openedHere
local function wireless()
    for _,name in ipairs({"top","bottom","front","back","left","right"}) do
        local p=peripheral.wrap(name)
        if p and p.isWireless and p.isWireless() then return p,name end
    end
end
local function devices()
    print("Computer #"..os.getComputerID())
    for _,n in ipairs(peripheral.getNames()) do
        local p=peripheral.wrap(n)
        local kind=peripheral.getType(n) or "?"
        if p and p.isWireless then kind=p.isWireless() and "Wireless modem" or "Wired modem" end
        if p and p.getTracks then kind="RADAR" end
        print(n.." = "..kind)
    end
    if modem then print("TX: "..side.." / channel "..CHANNEL)
    else print("NO RADIO: attach Ender Modem to computer") end
end
local function listen()
    if not modem.isOpen(CHANNEL) then
        modem.open(CHANNEL)
        openedHere=true
    end
end
local function closeRadio()
    if openedHere then pcall(modem.close,CHANNEL) end
end

local demo, external = false, false
for _,arg in ipairs({...}) do
    if arg=="demo" then demo=true elseif arg=="monitor" then external=true end
end
local display, monitorName = term.current(), nil
if external then
    display = peripheral.find("monitor",function(_,m) return m.isColor() end)
    if not display then printError("Attach an advanced monitor"); return end
    monitorName = peripheral.getName(display)
end
local oldScale = external and display.getTextScale()
local palette = {0xEDEDED,0xB26836,0xC46FC4,0x9FB2B8,0xD9C25A,0x599E4E,0xD8A6C2,0x8C8C8C,
                 0x55606B,0x3E6FA8,0x74589E,0x24406B,0x5C4432,0x2F5230,0x9E3B3B,0x101018}
local saved = {}
local function setup()
    if external then display.setTextScale(0.5) end
    if display.isColor() then
        for i,rgb in ipairs(palette) do
            local key=2^(i-1)
            saved[key]={display.getPaletteColor(key)}
            display.setPaletteColor(key,rgb)
        end
    end
end
local function restore()
    for key,c in pairs(saved) do display.setPaletteColor(key,c[1],c[2],c[3]) end
    if external then display.setTextScale(oldScale) end
    display.setBackgroundColor(colors.black)
    display.setTextColor(colors.white)
    display.clear()
    display.setCursorPos(1,1)
end
local fmt, floor, abs, sqrt = string.format,math.floor,math.abs,math.sqrt
local origin, online, bearing, previous, hit = nil,false,nil,{},{}
local filter, follow, trailOn, page, lastFrame = 1,true,true,1,{}
local padOn = true
local hudOn = true
local filters={"ALL","AIR","PEOPLE","MOBS"}
local function visible(t)
    return filter==1 or (filter==2 and t.kind=="aero") or
        (filter==3 and t.kind=="player") or (filter==4 and t.kind~="aero" and t.kind~="player")
end
local function sizes()
    local width,height=display.getSize()
    local side=width>=44 and height>=13 and math.min(24,math.floor(width/3)) or 0
    return width,height,width-side,height-3
end
local w,h,mw,mh = sizes()

-- Карта из JourneyMap (map.bin, строится build_map.ps1 на ПК) + ники игроков (known.lua)
local mapRows, mapW, mapH, mapOX, mapOZ, mapStep
local knownById = {}
do
    local kf = fs.open("known.lua", "r")
    if kf then
        kf.close()
        local ok, t = pcall(dofile, "known.lua")
        if ok and type(t) == "table" then
            for k, v in pairs(t) do
                local key = tostring(k):lower():gsub("%-", "")
                knownById[key] = tostring(v)
                knownById[tostring(k):lower()] = tostring(v)
            end
        end
    end
    local fh = fs.open("map.bin", "rb")
    if fh then
        local head = fh.read(19)
        if head and #head == 19 and head:sub(1, 6) == "CCMAP1" then
            local function u16(a, b) return a * 256 + b end
            local function s32(a, b, c, d)
                local v = a * 16777216 + b * 65536 + c * 256 + d
                if v >= 2147483648 then v = v - 4294967296 end
                return v
            end
            mapW = u16(head:byte(7), head:byte(8))
            mapH = u16(head:byte(9), head:byte(10))
            mapOX = s32(head:byte(11), head:byte(12), head:byte(13), head:byte(14))
            mapOZ = s32(head:byte(15), head:byte(16), head:byte(17), head:byte(18))
            mapStep = head:byte(19)
            local rowBytes = math.floor((mapW + 1) / 2)
            local total = rowBytes * mapH
            local chunks = {}
            while total > 0 do
                local n = math.min(total, 16384)
                local c = fh.read(n)
                if not c then break end
                chunks[#chunks + 1] = c
                total = total - #c
            end
            local all = table.concat(chunks)
            mapRows = {}
            for row = 1, mapH do
                mapRows[row] = all:sub((row - 1) * rowBytes + 1, row * rowBytes)
            end
        end
        fh.close()
    end
end
local PALCHAR = "0123456789abcdef"
local function mapDot(X, Y)
    if not mapRows then return nil end
    local wx = center_x + (X - (mw - 0.5)) * scale / 2
    local wz = center_z + (Y - (mh * 1.5 - 0.5)) * scale / 2
    local mx = math.floor((wx - mapOX) / mapStep)
    local mz = math.floor((wz - mapOZ) / mapStep)
    if mx < 0 or mx >= mapW or mz < 0 or mz >= mapH then return nil end
    local row = mapRows[mz + 1]
    if not row then return nil end
    local byte = row:byte(math.floor(mx / 2) + 1)
    if not byte then return nil end
    local nib = (mx % 2 == 0) and (math.floor(byte / 16)) or (byte % 16)
    return PALCHAR:sub(nib + 1, nib + 1)
end
local function nickOf(t)
    if not t or t.kind ~= "player" then return nil end
    local id = tostring(t.id or ""):lower()
    return knownById[id] or knownById[id:gsub("%-", "")]
end
local function radius()
    return math.max(2,math.floor(math.min(mw-4,(mh*3-6)/2)))
end
local function px(x,z)
    return (mw-0.5)+(x-center_x)*2/scale, (mh*1.5-0.5)+(z-center_z)*2/scale
end
local function project(x,z)
    local a,b=px(x,z)
    return floor((a+0.5)/2)+1,floor((b+0.5)/3)+2
end
local function locate()
    follow=true
    if origin then center_x,center_z=origin.x,origin.z end
end
local function readSite(radar)
    if radar.getPosition then
        local ok,p=pcall(radar.getPosition)
        if ok and xyz(p) then
            origin=p
            if follow then locate() end
        end
    end
    bearing=nil
    if radar.getRotation then
        local ok,a=pcall(radar.getRotation)
        if ok and finite(a) then bearing=math.rad(a) end
    end
end

local function remember(t,old)
    local points=old and old.points or {}
    if old and (abs(old.x-t.x)+abs(old.z-t.z)>0.05) then
        points[#points+1]={x=old.x,z=old.z,time=old.time}
        if #points>14 then table.remove(points,1) end
    end
    t.points=points
end
local function classify_track(t)
    local cat = tostring(t.category or ""):upper()
    local etype = tostring(t.entityType or t.type or ""):lower()

    if cat == "PLAYER" or etype:find("player") then
        return "player", "P", colors.magenta, colors.white
    end

    if etype:find("aeronautics") or etype:find("airship") or etype:find("contraption")
       or etype:find("create%.") or etype:find("create:") or etype:find("sable")
       or etype:find("ship") or cat:find("SHIP") or cat:find("SABLE")
       or cat:find("CONTRAPTION") or cat:find("VEHICLE") then
        return "aero", "A", colors.cyan, colors.black
    end

    if cat == "HOSTILE" or cat == "MONSTER" or etype:find("zombie") or etype:find("skeleton")
       or etype:find("creeper") or etype:find("spider") or etype:find("enderman")
       or etype:find("witch") or etype:find("pillager") or etype:find("blaze") then
        return "hostile", "v", colors.red, colors.white
    end

    if cat == "ANIMAL" or cat == "PASSIVE" or etype:find("sheep") or etype:find("cow")
       or etype:find("pig") or etype:find("chicken") or etype:find("villager")
       or etype:find("horse") or etype:find("cat") or etype:find("wolf") then
        return "peaceful", "m", colors.lime, colors.black
    end

    if cat == "NEUTRAL" or etype:find("golem") or etype:find("bee")
       or etype:find("llama") or etype:find("polar_bear") or etype:find("panda") then
        return "neutral", "n", colors.orange, colors.black
    end

    if cat == "MOB" or cat == "ENTITY" or cat == "LIVING" then
        return "mob", "M", colors.yellow, colors.black
    end

    return "neutral", "n", colors.lightGray, colors.black
end

local function findRadar()
    for _, nm in ipairs(RADAR_NAMES) do
        local p = peripheral.wrap(nm)
        if p and p.getTracks then return p, nm end
    end
    local one, name
    for _, n in ipairs(peripheral.getNames()) do
        local p = peripheral.wrap(n)
        if p and p.getTracks then
            if one then return one, "Multiple radar devices" end
            one, name = p, n
        end
    end
    return one, name or "Radar missing: check wired modem"
end


local function fit()
    if not radarRange then message="Range unavailable"; return end
    scale=clamp(radarRange*2/radius(),0.5,16384)
end

local function updateTracks(raw)
    local now, seen, list = os.clock(), {}, {}
    for _, t in pairs(raw) do
        if type(t) == "table" then
            local p, key = t.position or t.pos, t.id or t.uuid
            if key and xyz(p) then
                local id = tostring(key)
                local old = cache[id]
                local stamp = tonumber(t.scannedTime)
                seen[id] = true
                if not old or not stamp or stamp ~= old.stamp then
                    local kind, mark, bg, fg = classify_track(t)
                    local label = tostring(t.entityType or t.type or id)
                    label = label:gsub("^entity%.",""):gsub("^minecraft[.:]","")
                    local speed, horizontal, vx, vz = 0, 0, 0, 0
                    if old then
                        local dt = now - old.time
                        if stamp and old.stamp then dt = (stamp-old.stamp)/20 end
                        if dt > 0 and dt < 10 then
                            local r2 = (p.x-old.x)^2 + (p.z-old.z)^2
                            horizontal = math.sqrt(r2)/dt
                            speed = math.sqrt(r2+(p.y-old.y)^2)/dt
                            if horizontal < TRAVEL_SPEED then
                                vx,vz = (p.x-old.x)/dt,(p.z-old.z)/dt
                            end
                        end
                    end
                    cache[id] = {id=id, x=p.x,y=p.y,z=p.z, stamp=stamp,time=now,
                        label=label,kind=kind,mark=mark,bg=bg,fg=fg,speed=speed,horiz=horizontal,
                        vx=vx,vz=vz}
                    remember(cache[id],old)
                end
            end
        end
    end
    for id,t in pairs(cache) do
        local age = now-t.time
        if age > TRACK_TTL then cache[id] = nil
        else
            t.stale = not seen[id] or age > SCAN_TIMEOUT
            list[#list+1] = t
        end
    end
    table.sort(list, function(a,b) return a.id < b.id end)
    targets = list
    if selected and not cache[selected] then selected = nil end
    dirty = true
end


local function demoLoop()
    local data={
        {"airship","SHIP",106,-88,137,5,-2},{"player","PLAYER",-87,51,74,-2,3},
        {"zombie","HOSTILE",68,111,65,1,-1},{"sheep","ANIMAL",-138,-112,69,0,1},
        {"golem","NEUTRAL",196,26,64,-1,0},{"player","PLAYER",15,-182,93,2,1},
        {"airship","SHIP",-58,168,149,4,1},{"spider","HOSTILE",-210,12,70,1,-1}}
    origin={x=-3206,y=75,z=-2768}
    radarRange,radarName,online=256,"DEMO",true
    locate(); fit()
    local start=os.clock()
    local function sample(time)
        local raw={}
        for i,d in ipairs(data) do
            local a=math.sin(time*0.12)*8
            raw[i]={id=tostring(i),category=d[2],entityType=d[1],
                position={x=origin.x+d[3]+a*d[6],y=d[5],z=origin.z+d[4]+a*d[7]},
                scannedTime=math.floor((time+10)*20)}
        end
        bearing=0.97+time*0.66
        updateTracks(raw)
    end
    for i=-14,0 do sample(i/2) end
    selected="1"
    while true do sleep(0.15); sample(os.clock()-start) end
end

local stationId=os.getComputerID()
local function broadcast(raw)
    -- Copy only the fields used on the map, never a peripheral or a closure.
    local tracks={}
    for _,t in pairs(raw or {}) do
        if type(t)=="table" then
            local p,key=t.position or t.pos,t.id or t.uuid
            if key and xyz(p) then
                tracks[#tracks+1]={id=tostring(key),position={x=p.x,y=p.y,z=p.z},
                    entityType=tostring(t.entityType or t.type or ""),
                    category=tostring(t.category or ""),scannedTime=tonumber(t.scannedTime)}
            end
        end
    end
    local packet={protocol=PROTOCOL,station=stationId,live=online,tracks=tracks,
        position=origin,angle=bearing,range=radarRange,selected=selected or false}
    modem.transmit(CHANNEL,CHANNEL,packet)
end

local function scanLoop()
    if demo then return demoLoop() end
    local radar,nextRange=nil,0
    while true do
        local raw
        if not radar then radar,radarName=findRadar() end
        if radar then
            local ok,data=pcall(radar.getTracks)
            if ok and type(data)=="table" then
                raw=data
                readSite(radar)
                if radar.getRange and os.clock()>=nextRange then
                    nextRange=os.clock()+4
                    local valid,r=pcall(radar.getRange)
                    if valid and finite(r) and r>0 then
                        radarRange=r
                        if autoFit then fit() end
                    end
                end
            else
                radar,radarName,nextRange=nil,"Radar disconnected",0
            end
        end
        online=raw~=nil
        updateTracks(raw or {})
        broadcast(raw)
        if not origin and targets[1] and follow then
            center_x,center_z=targets[1].x,targets[1].z
        end
        sleep(online and 0.3 or 1)
    end
end

-- Each terminal character holds a 2 by 3 mosaic. The bottom right dot
-- determines which colour is the background of a CC graphics character.
local function scope()
    local width,height=mw*2,mh*3
    local screen={}
    for y=0,height-1 do screen[y]={} end
    local function dot(x,y,c)
        x,y=floor(x+0.5),floor(y+0.5)
        if x>=0 and x<width and y>=0 and y<height then screen[y][x]=c end
    end
    local ox,oy=px(origin and origin.x or center_x,origin and origin.z or center_z)
    local r=radarRange and radarRange*2/scale or radius()
    local a=bearing or 0
    local cs,sn=math.cos(a),math.sin(a)
    local step=math.max(6,2^floor(math.log(math.max(1,r/2))/math.log(2)))
    local sweep=online and bearing and origin
    for y=0,height-1 do
        local dy=y-oy
        local line=screen[y]
        local mapRow
        if mapRows then
            local wz=center_z+(y-(mh*1.5-0.5))*scale/2
            local mzi=math.floor((wz-mapOZ)/mapStep)
            mapRow=(mzi>=0 and mzi<mapH) and mapRows[mzi+1] or nil
        end
        for x=0,width-1 do
            local dx=x-ox
            local d=sqrt(dx*dx+dy*dy)
            local c
            if mapRow then
                local wx=center_x+(x-(mw-0.5))*scale/2
                local mxi=math.floor((wx-mapOX)/mapStep)
                if mxi>=0 and mxi<mapW then
                    local byte=mapRow:byte(math.floor(mxi/2)+1)
                    if byte then
                        local nib=(mxi%2==0) and (math.floor(byte/16)) or (byte%16)
                        c=PALCHAR:sub(nib+1,nib+1)
                    end
                end
            end
            local onMap = c ~= nil
            if not c then
                c="f"
                if origin and d<r then c="b" end
            end
            if origin and d<r and sweep then
                local u,v=dx*sn-dy*cs,dx*cs+dy*sn
                if u>0 and v<0 and -v<u then
                    c=(-v<u*0.16 and "a" or "c")
                end
            end
            if not onMap and abs(dx%step-step/2)<0.55 and abs(dy%step-step/2)<0.55 then c="7" end
            if origin and d<=r+1 then
                if (abs(dx)<0.6 or abs(dy)<0.6) and floor(d)%3~=0 then c="8" end
                if abs(d-r/3)<0.45 or abs(d-2*r/3)<0.45 then c="8" end
                if abs(d-r)<0.54 then c=online and "d" or "8" end
            end
            line[x]=c
        end
    end
    local function ray(angle,lo,hi,color)
        local sx,sy=math.sin(angle),-math.cos(angle)
        -- Work only on the section which can cross this viewport.
        local len=sqrt(width^2+height^2)
        local mid=(width/2-ox)*sx+(height/2-oy)*sy
        for t=math.max(lo,mid-len/2),math.min(hi,mid+len/2),0.75 do
            dot(ox+t*sx,oy+t*sy,color)
        end
    end
    if origin then
        for i=0,35 do
            local major=i%9==0
            ray(math.rad(i*10),r-0.4,r+(major and 2 or 0.8),major and "0" or "d")
        end
        if sweep then ray(a,0,r,"5") end
        if trailOn then
            for _,t in ipairs(targets) do
                if visible(t) then
                    for i,p in ipairs(t.points) do
                        if os.clock()-p.time<12 then
                            local x,y=px(p.x,p.z)
                            dot(x,y,i>#t.points/2 and "9" or "8")
                        end
                    end
                end
            end
        end
    end
    local chars,fg,bg={},{},{}
    local priority={f=0,b=1,["7"]=2,c=3,a=4,["8"]=5,d=6,["9"]=7,["5"]=8,["0"]=9}
    local dots={}
    for y=0,height-1,3 do
        for x=0,width-1,2 do
            local back=screen[y+2][x+1]
            dots[1],dots[2]=screen[y][x],screen[y][x+1]
            dots[3],dots[4]=screen[y+1][x],screen[y+1][x+1]
            dots[5]=screen[y+2][x]
            local ink,rank=back,-1
            for i=1,5 do
                local col=dots[i]
                local pr=priority[col] or 0
                if col~=back and pr>rank then ink,rank=col,pr end
            end
            local mask=0
            local backRank=priority[back] or 0
            for i=1,5 do
                if dots[i]==ink or (rank<backRank and dots[i]~=back) then mask=mask+2^(i-1) end
            end
            local idx=x/2+1
            chars[idx],fg[idx],bg[idx]=ink==back and " " or string.char(128+mask),ink,back
        end
        local row=y/3+2
        previous[row]={table.concat(chars)..string.rep(" ",w-mw),
            table.concat(fg)..string.rep("0",w-mw),table.concat(bg)..string.rep("b",w-mw)}
    end
end

local function put(x,y,s,ink,back,action)
    if y<1 or y>h or x>w then return end
    if x<1 then s=s:sub(2-x); x=1 end
    s=s:sub(1,w-x+1)
    local row=previous[y]
    local function write(i,data)
        row[i]=row[i]:sub(1,x-1)..data..row[i]:sub(x+#s)
    end
    write(1,s)
    write(2,string.rep(ink or "0",#s))
    write(3,string.rep(back or "f",#s))
    if action then
        for k=x,x+#s-1 do hit[y*w+k]=action end
    end
end
local function fill(y,s,ink,back)
    put(1,y,s..string.rep(" ",w),ink,back)
end
local function dist(t)
    return sqrt((t.x-(origin and origin.x or center_x))^2+(t.z-(origin and origin.z or center_z))^2)
end
local function label(t)
    if t.kind == "player" then
        local nick = nickOf(t)
        if nick then return nick:upper() end
    end
    return t.label:gsub("[^ -~]","?"):gsub("^.+:",""):upper()
end
local function icon(t)
    if t.stale then return "?","8" end
    if t.kind=="hostile" then return "H","e" end
    if t.kind=="peaceful" then return "M","5" end
    if t.kind=="neutral" then return "N","1" end
    if t.kind=="aero" then return "A","9" end
    if t.kind=="player" then return "P","2" end
    return "M","4"
end
local function contacts()
    local list={}
    for _,t in ipairs(targets) do
        if visible(t) then list[#list+1]=t end
    end
    table.sort(list,function(a,b)
        if a.stale~=b.stale then return not a.stale end
        local da,db=dist(a),dist(b)
        if da==db then return a.id<b.id end
        return da<db
    end)
    return list
end
local function capacity() return math.max(1,h-12) end
local function panel(list,t)
    if mw==w then return end
    local x,len=mw+1,w-mw
    local function line(y,s,fg,bg,act)
        put(x,y,(s..string.rep(" ",len)):sub(1,len),fg,bg or "b",act)
    end
    local count=capacity()
    local pages=math.max(1,math.ceil(#list/count))
    page=clamp(page,1,pages)
    line(2," "..filters[filter].." / "..#list.."  >","5","7","filter")
    for i=1,count do
        local u=list[(page-1)*count+i]
        if u then
            local ch,color=icon(u)
            local sel=t and u.id==t.id
            local act={id=u.id}
            local distance=fmt("%.0f",dist(u))
            local name=label(u):sub(1,len-4-#distance)
            local bg=sel and "a" or "b"
            line(2+i,"  "..name,sel and "0" or "3",bg,act)
            put(x,2+i,ch,"f",color,act)
            put(w-#distance,2+i,distance,sel and "5" or "0",bg,act)
        end
    end
    if #list==0 then line(4," NO CONTACTS","8") end
    line(h-9,fmt(" <   %02d / %02d",page,pages),"3","7","prev")
    put(w-2,h-9," > ","5","7","next")
    if t then
        local ch,color=icon(t)
        line(h-8," "..label(t),"f",color,"center")
        line(h-7,fmt(" X  %.0f",t.x),"0")
        line(h-6,fmt(" Y  %.0f",t.y),"0")
        line(h-5,fmt(" Z  %.0f",t.z),"0")
        line(h-4,fmt(" V  %.1f b/s",t.speed),"9")
        line(h-3,fmt(" D  %.0f b",dist(t)),"5")
    else
        line(h-8," KEY / CONTACTS","9","7")
        for i,entry in ipairs({{"P","2","Player"},{"A","9","Aircraft"},{"H","e","Hostile"},{"M","5","Mob"},{"?","8","Last seen"}}) do
            line(h-8+i,"  "..entry[3],"3")
            put(x,h-8+i,entry[1],"f",entry[2])
        end
    end
end


local function draw()
    w,h,mw,mh=sizes()
    hit,previous={},{}
    for y=1,h do previous[y]={string.rep(" ",w),string.rep("0",w),string.rep("f",w)} end
    local function flush()
        for y,r in ipairs(previous) do
            local old=lastFrame[y]
            if not old or old[1]~=r[1] or old[2]~=r[2] or old[3]~=r[3] then
                display.setCursorPos(1,y)
                display.blit(r[1],r[2],r[3])
            end
        end
        lastFrame=previous
        dirty=false
    end
    if h<12 or w<28 then
        fill(1,"Use a larger screen","4","f")
        return flush()
    end
    scope()
    local list,t=contacts(),flight and flight.target or cache[selected]
    local function spot(x,y,s,fg,bg,act)
        if y>=2 and y<h-1 and x>=1 and x+#s-1<=mw then put(x,y,s,fg,bg,act) end
    end
    local mid=floor((mw+1)/2)
    local cy=floor((mh+1)/2)+1
    if hudOn then
        spot(mid,2,"N","0","f")
        spot(mid,h-2,"S","3","f")
        spot(1,cy,"W","3","f")
        spot(mw,cy,"E","3","f")
        if not follow then spot(mid,cy,"+","3","f") end
    end
    if origin then
        local x,y=project(origin.x,origin.z)
        spot(x,y,"+","f","5","home")
    end
    if flight and flight.px then
        local x,y=project(flight.px,flight.pz)
        spot(x,y,"^","f","0")
    end
    local groups={}
    for _,u in ipairs(list) do
        local x,y=project(u.x,u.z)
        if x>=1 and x<=mw and y>1 and y<h-1 then
            local idx=y*w+x
            if not groups[idx] then groups[idx]={ids={},x=x,y=y} end
            local ids=groups[idx].ids
            ids[#ids+1]=u.id
        end
    end
    local tx,ty
    if t then
        tx,ty=project(t.x,t.z)
        if tx>=1 and tx<=mw and ty>=2 and ty<h-1 then
            spot(tx-1,ty,"[","4","f")
            spot(tx+1,ty,"]","4","f")
            if not groups[ty*w+tx] then spot(tx,ty,"?","f","4") end
        else
            local dx,dz=tx-mid,ty-cy
            local ratio=math.min((mid-1)/math.max(abs(dx),1),(cy-2)/math.max(abs(dz),1))
            local x,y=floor(mid+dx*ratio+0.5),floor(cy+dz*ratio+0.5)
            local arrow=abs(dx)>abs(dz)*1.5 and (dx>0 and ">" or "<") or (dz>0 and "v" or "^")
            spot(x,y,arrow,"f","4","center")
        end
    end
    for _,g in pairs(groups) do
        local sel=tx==g.x and ty==g.y
        local ch,col=icon(sel and t or cache[g.ids[1]])
        if #g.ids>1 and not sel then ch,col=tostring(math.min(9,#g.ids)),"0" end
        spot(g.x,g.y,ch,"f",sel and "4" or col,g)
    end
    -- подписи ников игроков прямо на карте
    for _,u in ipairs(list) do
        if u.kind=="player" and visible(u) then
            local nick=nickOf(u)
            if nick then
                local x,y=project(u.x,u.z)
                if x>=2 and y>=3 and y<h-2 then
                    spot(x+1,y-1,"@"..nick:sub(1,9),"0","f")
                end
            end
        end
    end
    -- Keep the map controls clickable when a contact moves underneath them.
    if hudOn then
        spot(2,2,"[-]","5","7","out")
        spot(mw-3,2,"[+]","5","7","in")
        spot(5,2,"PAD","5","7","pad")
    end
    spot(mw-7,2,"UI","5","7","hud")
    -- панель управления поверх карты (включается кнопкой PAD)
    if padOn and mw>=10 then
        spot(2,4,"[-]","0","7","pzout")
        spot(6,4,"[+]","0","7","pzin")
        spot(2,6," < ","0","7","pleft")
        spot(6,6," ^ ","0","7","pup")
        spot(2,8," > ","0","7","pright")
        spot(6,8," v ","0","7","pdown")
        spot(2,10,"HOM","9","7","phome")
        spot(6,10,"FIT","5","7","pfit")
        spot(2,12,"TRL",trailOn and "5" or "3","7","ptrl")
        spot(6,12,"FLT","9","7","pfilt")
    end
    if hudOn then
        spot(2,h-2,"HOME","9","7","home")
        spot(mw-4,h-2,autoFit and "AUTO" or " FIT","5","7","fit")
    end
    if hudOn then panel(list,t) end
    if hudOn then
        fill(1,"","0","7")
        put(1,1," CREATE ","f","5")
        put(9,1," RADAR ","0","7")
        put(16,1,"R "..(radarRange and fmt("%.0f",radarRange) or "---"),"9","7")
        if w>=42 then put(25,1,role.." #"..tostring(stationId or "--"),"3","7") end
        put(w-7,1,demo and "  DEMO  " or online and "  LIVE  " or "  LOST  ","f",demo and "4" or online and "5" or "e")
        do
            if message~="" then fill(h-1," "..message,"4","b")
            elseif not online then fill(h-1," "..(radarName or "Connecting..."),"1","b")
            elseif t then
                fill(h-1,fmt(" %s %s X%.0f Y%.0f Z%.0f  %.1fb/s",t.stale and "CACHE" or "SEL",
                    label(t):sub(1,10),t.x,t.y,t.z,t.speed),"0","7")
            else
                fill(h-1,fmt(" X%.0f Z%.0f  %s  GROUND",center_x,center_z,filters[filter]),"3","7")
            end
            do
                fill(h,"","3","f")
                put(1,h," FILTER ","9","b","filter")
                put(10,h," TRAIL ",trailOn and "5" or "8","b","trail")
                put(18,h," CENTER ","9","b","center")
                put(27,h,demo and " DEMO " or " GROUND ","4","b")
                if w>=44 then put(w-6,h," QUIT ","3","b","quit") end
            end
        end
    end
    flush()
end

local function zoom(factor,x,y)
    local old=scale
    autoFit=false
    scale=clamp(old*factor,0.5,16384)
    if x and x<=mw and y>=2 and y<h-1 then
        follow=false
        center_x=center_x+(old-scale)*(x-(mw+1)/2)
        center_z=center_z+(old-scale)*(y-(mh+3)/2)*1.5
    end
end
local function action(act)
    if act=="quit" then return true
    elseif act=="pad" then padOn=not padOn
    elseif act=="hud" then hudOn=not hudOn
    elseif act=="pzout" then zoom(2)
    elseif act=="pzin" then zoom(0.5)
    elseif act=="pleft" then follow=false; center_x=center_x-scale*4
    elseif act=="pright" then follow=false; center_x=center_x+scale*4
    elseif act=="pup" then follow=false; center_z=center_z-scale*4
    elseif act=="pdown" then follow=false; center_z=center_z+scale*4
    elseif act=="phome" then locate()
    elseif act=="pfit" then autoFit=true; locate(); fit()
    elseif act=="ptrl" then trailOn=not trailOn
    elseif act=="pfilt" then filter=filter%#filters+1; page=1; selected=nil
    elseif act=="home" then locate()
    elseif act=="in" then zoom(0.5)
    elseif act=="out" then zoom(2)
    elseif act=="fit" then autoFit=true; locate(); fit()
    elseif act=="trail" then trailOn=not trailOn
    elseif act=="center" then
        local t=flight and flight.target or cache[selected]
        if t then center_x,center_z,follow=t.x,t.z,false else locate() end
    elseif flight then return
    elseif act=="filter" then
        filter=filter%#filters+1; page=1; selected=nil; armed=false; message=""
    elseif act=="prev" then page=math.max(1,page-1)
    elseif act=="next" then page=page+1
    else
        message=""
        local ids=act and (act.ids or {act.id}) or {}
        local id=ids[1]
        for i,key in ipairs(ids) do if selected==key then id=ids[i%#ids+1] end end
        selected=id
    end
end

local function inputLoop()
    local timer=os.startTimer(0.15)
    local dragX,dragY
    draw()
    while true do
        local name,b,x,y=os.pullEvent()
        if name=="timer" and b==timer then
            timer=os.startTimer(0.15)
            if dirty then draw() end
        elseif (not external and name=="term_resize") or (name=="monitor_resize" and b==monitorName) then
            w,h,mw,mh=sizes()
            lastFrame={}
            if autoFit then fit() end
            draw()
        elseif (not external and name=="mouse_click") or (name=="monitor_touch" and b==monitorName) then
            if b==1 or name=="monitor_touch" then
                local act=hit[y*w+x]
                if act or (x<=mw and y>=2 and y<h-1) then
                    if action(act) then return end
                    draw()
                end
            elseif b==2 and x<=mw then dragX,dragY=x,y end
        elseif name=="mouse_up" and b==2 then dragX,dragY=nil,nil
        elseif name=="mouse_drag" and b==2 and dragX then
            follow=false
            center_x,center_z=center_x-(x-dragX)*scale,center_z-(y-dragY)*scale*1.5
            dragX,dragY=x,y
            draw()
        elseif name=="mouse_scroll" and not external then
            if x>mw then page=math.max(1,page+b) else zoom(b<0 and 0.5 or 2,x,y) end
            draw()
        elseif name=="key" then
            local d=scale*4
            if b==keys.q then return
            elseif b==keys.up or b==keys.w then follow=false; center_z=center_z-d
            elseif b==keys.down or b==keys.s then follow=false; center_z=center_z+d
            elseif b==keys.left or b==keys.a then follow=false; center_x=center_x-d
            elseif b==keys.right or b==keys.d then follow=false; center_x=center_x+d
            elseif b==keys.minus or b==keys.leftBracket then zoom(2)
            elseif b==keys.equals or b==keys.rightBracket then zoom(0.5)
            elseif b==keys.c then action("center")
            elseif b==keys.home or b==keys.h then locate()
            elseif b==keys.t and not x then action("trail")
            elseif b==keys.m and not x then action("filter")
            elseif b==keys.b then autoFit=false; fit()
            elseif b==keys.f and not x then autoFit=not autoFit; if autoFit then locate(); fit() end
            elseif b==keys.x then center_x,center_z,scale,autoFit,follow=0,0,32,false,false
            elseif not flight then
                if b==keys.tab or b==keys.n then
                    local list,idx=contacts(),0
                    for i,t in ipairs(list) do if t.id==selected then idx=i end end
                    if #list>0 then
                        idx=idx%#list+1; selected=list[idx].id
                        page=math.ceil(idx/capacity())
                    end
                    armed,message=false,""
                elseif b==keys.g then
                    armed=false
                    term.setCursorPos(1,select(2,term.getSize()))
                    term.clearLine()
                    term.write("X Z> ")
                    local line=read() or ""
                    local a,c=line:match("([+-]?%d+)[,%s]+([+-]?%d+)")
                    if finite(tonumber(a)) and finite(tonumber(c)) then
                        center_x,center_z,follow=tonumber(a),tonumber(c),false
                    end
                    lastFrame={}
                end
            end
            draw()
        end
    end
end

local function check()
    devices()
    local r,n=findRadar()
    if not r then
        print("NO RADAR: "..n)
        print("Right-click wired modem ON Radar Bearing")
        return
    end
    local valid,data=pcall(r.getTracks)
    if not valid or type(data)~="table" then print("Radar getTracks failed"); return end
    print("RADAR OK: "..n)
    if modem then
        print("READY: run radar_station to transmit")
        print("Then on PC 2: rocket check "..os.getComputerID())
    end
end

modem,side=wireless()
if (...)=="check" then check(); return end
if not demo and not modem then devices(); return end
local ok,err=pcall(function()
    setup()
    w,h,mw,mh=sizes()
    if external then print("Radar on "..monitorName.." / Q to exit") end
    parallel.waitForAny(scanLoop,inputLoop)
end)
pcall(restore)
if not ok then printError(tostring(err)) end


-- LIFECYCLE v0.2 - Game Engine side
-- Per-vehicle persistent VIN (stored on the vehicle object), per-VIN profile
-- storage, odometer accumulation from vehicle-side distance telemetry.
-- Auto-loaded by scripts/lifecycle/modScript.lua.

local M = {}

local DATA_DIR = 'settings/lifecycle'
local DATA_PATH = DATA_DIR .. '/profiles.json'
local SAVE_INTERVAL = 15
local POLL_INTERVAL = 0.5
local TELEMETRY_TIMEOUT = 3.0
local MIN_KM_DELTA = 1e-6
local MAX_SPEED_MPS = 150
local IDENTITY_FIELD = 'lifecycleVin'
local SCHEMA_VERSION = 2
local VIN_LENGTH = 17
local VIN_ALPHABET = 'ABCDEFGHJKLMNPRSTUVWXYZ0123456789'

local profiles = {}
local dirty = false
local rngSeeded = false

local objectVins = {}
local activeVehicleId = nil
local activeVin = nil
local activeToken = 0
local pollTimer = 0
local saveTimer = 0

local telemetry = {
  token = 0,
  nonce = nil,
  seq = 0,
  baselineM = nil,
  lastRx = nil,
  speed = 0,
  samples = 0,
  rejected = 0,
}

local engineLog = log

local function lifecycleLog(level, message)
  if engineLog then engineLog(level, 'LIFECYCLE', tostring(message)) end
end

local function safeCall(fn, default)
  local ok, res = pcall(fn)
  if ok and res ~= nil then return res end
  return default
end

local function countProfiles()
  local count = 0
  for _ in pairs(profiles) do count = count + 1 end
  return count
end

local function clampSpeed(speed)
  speed = tonumber(speed) or 0
  if speed ~= speed then return 0 end
  speed = math.abs(speed)
  if speed > MAX_SPEED_MPS then speed = MAX_SPEED_MPS end
  return speed
end

-- === Identity ===============================================================

local function isValidVin(vin)
  return type(vin) == 'string' and #vin == VIN_LENGTH and vin:match('^[A-Z0-9]+$') ~= nil
end

local function seedRandomOnce()
  if rngSeeded then return end
  rngSeeded = true
  local addressPart = tonumber((tostring({}):gsub('[^%x]', ''):sub(-6)), 16) or 0
  local entropy = os.time() + math.floor((os.clock() or 0) * 1000000) + addressPart
  math.randomseed(entropy)
end

local function makeVin()
  seedRandomOnce()
  for _ = 1, 1000 do
    local parts = {}
    for i = 1, VIN_LENGTH do
      local index = math.random(1, #VIN_ALPHABET)
      parts[i] = VIN_ALPHABET:sub(index, index)
    end
    local vin = table.concat(parts)
    if not profiles[vin] then return vin end
  end
  for serial = 1, 100000 do
    local vin = string.format('LFC%07d%07d', os.time() % 10000000, serial)
    if not profiles[vin] then return vin end
  end
  return nil
end

local function getVehicle(id)
  id = tonumber(id)
  if not id or id < 0 then return nil end
  local ok, vehicle = pcall(function() return be:getObjectByID(id) end)
  if ok and vehicle then return vehicle end
  return nil
end

local function getVehicleInfo(vehicle)
  local model = safeCall(function() return vehicle:getJBeamFilename() end, 'unknown') or 'unknown'
  local config = safeCall(function() return vehicle:getField('partConfig', '') end, '') or ''
  if type(config) ~= 'string' then config = '' end
  return model, config
end

local function readVehicleVin(vehicle)
  if not vehicle then return nil end
  local ok, vin = pcall(function() return vehicle:getDynDataFieldbyName(IDENTITY_FIELD, 0) end)
  if ok and isValidVin(vin) then return vin end
  return nil
end

local function writeVehicleVin(vehicle, vin)
  if not vehicle or not isValidVin(vin) then return false end
  local ok, res = pcall(function()
    vehicle:setField('canSaveDynamicFields', 0, '1')
    vehicle:setDynDataFieldbyName(IDENTITY_FIELD, 0, vin)
    return vehicle:getDynDataFieldbyName(IDENTITY_FIELD, 0)
  end)
  if ok and res == vin then return true end
  lifecycleLog('W', 'Could not store VIN on vehicle object: ' .. tostring(res))
  return false
end

-- === Profiles ===============================================================

local function normalizeProfile(vin, profile)
  if type(profile) ~= 'table' then profile = {} end
  profile.vin = vin
  profile.model = type(profile.model) == 'string' and profile.model or 'unknown'
  profile.config = type(profile.config) == 'string' and profile.config or ''
  profile.odometerKm = tonumber(profile.odometerKm) or 0
  profile.distanceSinceServiceKm = tonumber(profile.distanceSinceServiceKm)
  if profile.distanceSinceServiceKm == nil then
    profile.distanceSinceServiceKm = profile.odometerKm
  end
  profile.engineHealth = tonumber(profile.engineHealth) or 100
  profile.tireHealth = tonumber(profile.tireHealth) or 100
  profile.createdAt = tonumber(profile.createdAt) or os.time()
  profile.lastSeenAt = tonumber(profile.lastSeenAt) or profile.createdAt
  if type(profile.serviceHistory) ~= 'table' then profile.serviceHistory = {} end
  if type(profile.failureHistory) ~= 'table' then profile.failureHistory = {} end
  profile.identityStatus = profile.identityStatus or 'legacy_session'
  return profile
end

local function newProfile(vin, model, config)
  local now = os.time()
  return {
    vin = vin,
    model = model or 'unknown',
    config = config or '',
    odometerKm = 0,
    distanceSinceServiceKm = 0,
    engineHealth = 100,
    tireHealth = 100,
    createdAt = now,
    lastSeenAt = now,
    serviceHistory = {},
    failureHistory = {},
    identityStatus = 'vehicle_object',
  }
end

local function loadProfiles()
  profiles = {}
  local exists = safeCall(function() return FS:fileExists(DATA_PATH) end, false)
  if not exists then
    lifecycleLog('I', 'No profile database found; starting a new one')
    return
  end
  local ok, data = pcall(jsonReadFile, DATA_PATH)
  if not ok or type(data) ~= 'table' or type(data.profiles) ~= 'table' then
    lifecycleLog('E', 'Could not read ' .. DATA_PATH .. ' (' .. tostring(data) .. ')')
    local backupPath = DATA_PATH .. '.unreadable'
    safeCall(function()
      if FS:fileExists(backupPath) then return true end
      return FS:copyFile(DATA_PATH, backupPath)
    end, false)
    lifecycleLog('W', 'Keeping unreadable database as ' .. tostring(backupPath) .. '; starting empty')
    return
  end
  local count = 0
  for vin, profile in pairs(data.profiles) do
    if type(vin) == 'string' and #vin > 0 and type(profile) == 'table' then
      profiles[vin] = normalizeProfile(vin, profile)
      count = count + 1
    end
  end
  local version = tonumber(data.version) or 1
  if version < SCHEMA_VERSION then
    lifecycleLog('I', string.format('Loaded %d stored profiles (database v%d, will be written as v%d)', count, version, SCHEMA_VERSION))
  else
    lifecycleLog('I', 'Loaded ' .. tostring(count) .. ' stored profiles')
  end
end

local function ensureDataDir()
  local exists = safeCall(function() return FS:directoryExists(DATA_DIR) end, false)
  if exists then return true end
  local ok, res = pcall(function() return FS:directoryCreate(DATA_DIR, true) end)
  if not ok or res == false then
    lifecycleLog('E', 'Could not create directory ' .. DATA_DIR .. ': ' .. tostring(res))
    return false
  end
  return true
end

local function saveProfiles(reason)
  if not ensureDataDir() then return false end
  local payload = { version = SCHEMA_VERSION, profiles = profiles }
  local ok, res = pcall(jsonWriteFile, DATA_PATH, payload, true)
  if ok and res then
    dirty = false
    lifecycleLog('I', string.format('Saved %d profiles to %s%s', countProfiles(), DATA_PATH, reason and (' [' .. reason .. ']') or ''))
    return true
  end
  lifecycleLog('E', 'Could not save profiles: ' .. tostring(res))
  return false
end

-- === Active vehicle binding =================================================

local function resetTelemetry(token)
  telemetry.token = token
  telemetry.nonce = nil
  telemetry.seq = 0
  telemetry.baselineM = nil
  telemetry.lastRx = nil
  telemetry.speed = 0
end

local function ensureProfileForVehicle(vehicle)
  local vin = readVehicleVin(vehicle)
  if vin and profiles[vin] then
    return vin, 'vehicle_object'
  end
  local model, config = getVehicleInfo(vehicle)
  if vin then
    profiles[vin] = newProfile(vin, model, config)
    dirty = true
    lifecycleLog('I', 'Restored profile for VIN ' .. vin .. ' (' .. model .. ') from vehicle tag')
    return vin, 'vehicle_object'
  end
  vin = makeVin()
  if not vin then
    lifecycleLog('E', 'Could not generate a unique VIN')
    return nil, nil
  end
  profiles[vin] = newProfile(vin, model, config)
  local tagged = writeVehicleVin(vehicle, vin)
  dirty = true
  lifecycleLog('I', 'New vehicle ' .. model .. ' got VIN ' .. vin .. (tagged and '' or ' (tag could not be stored)'))
  return vin, tagged and 'vehicle_object' or 'session_only'
end

local function unbindActive(reason)
  if activeVin and profiles[activeVin] then
    local profile = profiles[activeVin]
    local now = os.time()
    if profile.lastSeenAt ~= now then
      profile.lastSeenAt = now
      dirty = true
    end
  end
  if activeVehicleId ~= nil or activeVin ~= nil then
    lifecycleLog('I', 'Unbound active vehicle (' .. tostring(reason or 'unknown') .. ')')
  end
  activeVehicleId = nil
  activeVin = nil
  activeToken = activeToken + 1
  pollTimer = 0
  resetTelemetry(activeToken)
end

local function bindActive(id)
  local vehicle = getVehicle(id)
  if not vehicle then return false end
  local vin, status = ensureProfileForVehicle(vehicle)
  if not vin or not profiles[vin] then return false end
  local profile = profiles[vin]
  local model, config = getVehicleInfo(vehicle)
  if profile.model ~= model then
    profile.model = model
    dirty = true
  end
  if profile.config ~= config then
    profile.config = config
    dirty = true
  end
  if status == 'vehicle_object' and profile.identityStatus ~= status then
    profile.identityStatus = status
    dirty = true
  end
  local now = os.time()
  if profile.lastSeenAt ~= now then
    profile.lastSeenAt = now
    dirty = true
  end
  activeVehicleId = id
  activeVin = vin
  activeToken = activeToken + 1
  objectVins[id] = vin
  pollTimer = POLL_INTERVAL
  resetTelemetry(activeToken)
  lifecycleLog('I', 'Active vehicle ' .. tostring(id) .. ' -> VIN ' .. vin .. ' [' .. tostring(status) .. ']')
  return true
end

local function setActiveVehicle(id)
  id = tonumber(id)
  local vehicle = (id and id >= 0) and getVehicle(id) or nil
  if not vehicle then
    if activeVehicleId ~= nil or activeVin ~= nil then unbindActive('vehicle unavailable') end
    return
  end
  if id == activeVehicleId and activeVin and profiles[activeVin] then
    local tag = readVehicleVin(vehicle)
    if tag == activeVin then
      objectVins[id] = activeVin
      return
    end
    if tag == nil and writeVehicleVin(vehicle, activeVin) then
      return
    end
  end
  if activeVehicleId ~= nil or activeVin ~= nil then unbindActive('switch') end
  if not bindActive(id) then
    activeVehicleId = nil
    activeVin = nil
  end
end

local function validateActiveBinding()
  if not activeVehicleId then return false end
  local vehicle = getVehicle(activeVehicleId)
  if not vehicle then
    unbindActive('object gone')
    return false
  end
  local tag = readVehicleVin(vehicle)
  if tag == activeVin then return activeVin ~= nil end
  if tag == nil and activeVin and writeVehicleVin(vehicle, activeVin) then return true end
  lifecycleLog('W', 'Vehicle tag changed or missing; rebinding vehicle ' .. tostring(activeVehicleId))
  setActiveVehicle(activeVehicleId)
  return activeVin ~= nil and activeVehicleId ~= nil
end

-- === Telemetry ==============================================================

function M.onVehicleTelemetry(id, vin, token, nonce, seq, speedMps, distanceM)
  id = tonumber(id)
  token = tonumber(token)
  seq = tonumber(seq) or 0
  if not activeVin or not activeVehicleId or id ~= activeVehicleId or vin ~= activeVin or token ~= activeToken then
    telemetry.rejected = telemetry.rejected + 1
    return false
  end
  local profile = profiles[activeVin]
  if not profile then return false end
  speedMps = tonumber(speedMps) or 0
  distanceM = tonumber(distanceM) or 0
  if speedMps ~= speedMps or distanceM ~= distanceM then return false end
  if distanceM < 0 or distanceM > 1e9 then return false end
  nonce = tostring(nonce or '')
  if nonce == '' then return false end

  if nonce == telemetry.nonce then
    if seq <= telemetry.seq then
      telemetry.rejected = telemetry.rejected + 1
      return false
    end
  end

  local now = os.clock()
  telemetry.samples = telemetry.samples + 1
  telemetry.speed = clampSpeed(speedMps)

  if nonce ~= telemetry.nonce then
    telemetry.nonce = nonce
    telemetry.seq = seq
    telemetry.baselineM = distanceM
    telemetry.lastRx = now
    return true
  end

  local elapsed = telemetry.lastRx and (now - telemetry.lastRx) or POLL_INTERVAL
  telemetry.seq = seq
  telemetry.lastRx = now

  local deltaM = distanceM - (telemetry.baselineM or distanceM)
  telemetry.baselineM = distanceM
  if deltaM <= 0 then return true end
  local maxDeltaM = MAX_SPEED_MPS * math.max(elapsed, POLL_INTERVAL) + 5
  if deltaM > maxDeltaM then
    telemetry.rejected = telemetry.rejected + 1
    return true
  end
  local km = deltaM / 1000
  if km < MIN_KM_DELTA then return true end
  profile.odometerKm = (profile.odometerKm or 0) + km
  profile.distanceSinceServiceKm = (profile.distanceSinceServiceKm or 0) + km
  dirty = true
  return true
end

-- === Lifecycle hooks ========================================================

function M.onUpdate(dtReal, dtSim, dtRaw)
  local dtR = tonumber(dtReal) or 0
  local dtS = tonumber(dtSim) or 0
  if dtR < 0 or dtR > 1 then dtR = 0 end
  if dtS < 0 or dtS > 1 then dtS = 0 end

  local playerId = -1
  local ok = pcall(function() playerId = be:getPlayerVehicleID(0) end)
  if not ok then playerId = -1 end
  playerId = tonumber(playerId) or -1

  if playerId >= 0 then
    if playerId ~= activeVehicleId or not activeVin or not profiles[activeVin] then
      setActiveVehicle(playerId)
    end
  elseif activeVehicleId ~= nil or activeVin ~= nil then
    setActiveVehicle(-1)
  end

  if activeVin and activeVehicleId then
    pollTimer = pollTimer + dtS
    if pollTimer >= POLL_INTERVAL then
      pollTimer = pollTimer - POLL_INTERVAL
      if pollTimer > POLL_INTERVAL then pollTimer = 0 end
      if validateActiveBinding() then
        local vehicle = getVehicle(activeVehicleId)
        if vehicle then
          local command = string.format(
            "extensions.load('lifecycle_telemetry'); lifecycle_telemetry.requestTelemetry(%d,%q,%d)",
            activeVehicleId, activeVin, activeToken
          )
          local okq, err = pcall(function() vehicle:queueLuaCommand(command) end)
          if not okq then
            lifecycleLog('W', 'queueLuaCommand failed: ' .. tostring(err))
          end
        end
      end
    end
  else
    pollTimer = 0
  end

  saveTimer = saveTimer + dtR
  if saveTimer >= SAVE_INTERVAL then
    saveTimer = saveTimer - SAVE_INTERVAL
    if saveTimer > SAVE_INTERVAL then saveTimer = 0 end
    if dirty then saveProfiles('interval') end
  end
end

function M.onVehicleSwitched(oldId, newId, player)
  if player ~= nil and tonumber(player) ~= 0 then return end
  setActiveVehicle(tonumber(newId))
end

function M.onVehicleSpawned(vid, vehicle)
  vid = tonumber(vid)
  vehicle = vehicle or getVehicle(vid)
  if not vid or not vehicle then return end
  local vin = readVehicleVin(vehicle)
  if not vin then return end
  objectVins[vid] = vin
  if not profiles[vin] then
    local model, config = getVehicleInfo(vehicle)
    profiles[vin] = newProfile(vin, model, config)
    dirty = true
    lifecycleLog('I', 'Restored profile for VIN ' .. vin .. ' (' .. model .. ') from vehicle tag')
  end
end

function M.onVehicleDestroyed(vid)
  vid = tonumber(vid)
  if not vid then return end
  objectVins[vid] = nil
  if vid == activeVehicleId then
    unbindActive('vehicle destroyed')
    if dirty then saveProfiles('vehicle destroyed') end
  end
end

function M.onVehicleResetted(vid)
  vid = tonumber(vid)
  if not vid or vid ~= activeVehicleId or not activeVin then return end
  local vehicle = getVehicle(vid)
  if vehicle and readVehicleVin(vehicle) ~= activeVin then
    writeVehicleVin(vehicle, activeVin)
  end
end

function M.onClientStartMission(levelPath)
  objectVins = {}
  if activeVehicleId ~= nil or activeVin ~= nil then unbindActive('mission start') end
  resetTelemetry(activeToken)
  pollTimer = 0
  local ok, pid = pcall(function() return be:getPlayerVehicleID(0) end)
  if ok and pid and pid >= 0 then setActiveVehicle(pid) end
end

function M.onClientEndMission(levelPath)
  if activeVin then unbindActive('mission end') end
  objectVins = {}
  if dirty then saveProfiles('mission end') end
end

function M.onExtensionLoaded()
  loadProfiles()
  objectVins = {}
  activeVehicleId = nil
  activeVin = nil
  dirty = false
  saveTimer = 0
  pollTimer = 0
  resetTelemetry(activeToken)
  lifecycleLog('I', 'LIFECYCLE v0.2 core loaded')
  local ok, id = pcall(function() return be:getPlayerVehicleID(0) end)
  id = ok and tonumber(id) or -1
  if id and id >= 0 then setActiveVehicle(id) end
end

function M.onExtensionUnloaded()
  if activeVin and profiles[activeVin] then
    local profile = profiles[activeVin]
    local now = os.time()
    if profile.lastSeenAt ~= now then
      profile.lastSeenAt = now
      dirty = true
    end
  end
  activeVehicleId = nil
  activeVin = nil
  resetTelemetry(activeToken)
  if dirty then saveProfiles('extension unloaded') end
end

-- === Public API =============================================================

function M.getStatus()
  local profile = activeVin and profiles[activeVin] or nil
  local now = os.clock()
  local fresh = telemetry.lastRx ~= nil and (now - telemetry.lastRx) <= TELEMETRY_TIMEOUT
  return {
    active = profile ~= nil,
    vehicleId = activeVehicleId,
    vin = activeVin,
    model = profile and profile.model or nil,
    odometerKm = profile and profile.odometerKm or 0,
    distanceSinceServiceKm = profile and profile.distanceSinceServiceKm or 0,
    identityStatus = profile and profile.identityStatus or nil,
    profilesCount = countProfiles(),
    dirty = dirty,
    telemetryFresh = fresh,
    speedMps = fresh and telemetry.speed or 0,
    telemetrySamples = telemetry.samples,
    telemetryRejected = telemetry.rejected,
    telemetryNonce = telemetry.nonce,
  }
end

function M.getProfile(vin)
  return profiles[vin]
end

function M.listProfiles()
  local list = {}
  for vin, profile in pairs(profiles) do
    list[#list + 1] = {
      vin = vin,
      model = profile.model,
      config = profile.config,
      odometerKm = profile.odometerKm,
      createdAt = profile.createdAt,
      lastSeenAt = profile.lastSeenAt,
      identityStatus = profile.identityStatus,
    }
  end
  table.sort(list, function(a, b) return (a.createdAt or 0) < (b.createdAt or 0) end)
  return list
end

function M.bindActiveToVin(vin)
  local id = activeVehicleId
  if not id or not activeVin then return false, 'no active vehicle' end
  if type(vin) ~= 'string' or not profiles[vin] then return false, 'unknown VIN' end
  local vehicle = getVehicle(id)
  if not vehicle then return false, 'active vehicle object not found' end
  if not writeVehicleVin(vehicle, vin) then return false, 'could not write VIN tag' end
  unbindActive('rebind')
  if not bindActive(id) then return false, 'could not bind vehicle' end
  lifecycleLog('I', 'Active vehicle rebound to existing VIN ' .. vin)
  return true
end

function M.forceSave(reason)
  return saveProfiles(reason or 'manual')
end

return M

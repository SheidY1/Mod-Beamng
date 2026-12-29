-- LIFECYCLE v0.3 - Game Engine side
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
local SCHEMA_VERSION = 3
local VIN_LENGTH = 17
local MAX_HISTORY_ENTRIES = 50
local SERVICE_INTERVAL_KM = 10000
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
local uiTimer = 0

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

local vehicleSensors = {
  rpm = 0,
  oilTempC = -1,
  coolantTempC = -1,
  fuel = -1,
  lowPressure = false,
  throttle = 0,
  brake = 0,
  steering = 0,
  radiatorLeak = false,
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
  profile.engineHealth = math.max(0, math.min(100, tonumber(profile.engineHealth) or 100))
  profile.tireHealth = math.max(0, math.min(100, tonumber(profile.tireHealth) or 100))
  profile.oilHealth = math.max(0, math.min(100, tonumber(profile.oilHealth) or 100))
  if type(profile.activeFaults) ~= 'table' then profile.activeFaults = {} end
  if type(profile.wearMilestones) ~= 'table' then profile.wearMilestones = {} end
  profile.distanceSinceServiceKm = math.max(0, profile.distanceSinceServiceKm)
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
    oilHealth = 100,
    activeFaults = {},
    wearMilestones = {},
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


-- === Maintenance and condition model =======================================

local function appendHistory(list, entry)
  if type(list) ~= 'table' then return end
  list[#list + 1] = entry
  while #list > MAX_HISTORY_ENTRIES do table.remove(list, 1) end
end

local function safeSensorNumber(value, fallback)
  value = tonumber(value)
  if not value or value ~= value or value == math.huge or value == -math.huge then
    return fallback
  end
  return value
end

local function updateFault(profile, key, active, detail)
  if type(profile.activeFaults) ~= 'table' then profile.activeFaults = {} end
  local wasActive = profile.activeFaults[key] == true
  active = active == true
  if active == wasActive then return end
  profile.activeFaults[key] = active or nil
  appendHistory(profile.failureHistory, {
    type = key,
    action = active and 'detected' or 'cleared',
    detail = detail or '',
    at = os.time(),
    odometerKm = profile.odometerKm or 0
  })
  dirty = true
end

local function checkWearMilestones(profile, component, health)
  if type(profile.wearMilestones) ~= 'table' then profile.wearMilestones = {} end
  for _, threshold in ipairs({75, 50, 25, 10}) do
    local key = component .. '_' .. tostring(threshold)
    if health <= threshold and not profile.wearMilestones[key] then
      profile.wearMilestones[key] = true
      appendHistory(profile.failureHistory, {
        type = component .. '_wear',
        action = 'milestone',
        detail = component .. ' condition reached ' .. tostring(threshold) .. '%',
        at = os.time(),
        odometerKm = profile.odometerKm or 0
      })
      dirty = true
    end
  end
end

local function applyWear(profile, km, rpm, oilTemp, coolantTemp, throttle, steering, speedMps)
  if km <= 0 then return end
  rpm = math.max(0, safeSensorNumber(rpm, 0))
  throttle = math.max(0, math.min(1, safeSensorNumber(throttle, 0)))
  steering = math.abs(safeSensorNumber(steering, 0))
  speedMps = math.max(0, safeSensorNumber(speedMps, 0))

  local engineFactor = 1 + math.max(0, rpm - 4500) / 2500 * 0.45
  if oilTemp and oilTemp >= 0 then
    engineFactor = engineFactor + math.max(0, oilTemp - 110) / 35 * 0.8
  end
  if coolantTemp and coolantTemp >= 0 then
    engineFactor = engineFactor + math.max(0, coolantTemp - 105) / 18 * 1.4
  end
  engineFactor = math.max(0.7, math.min(5, engineFactor + throttle * 0.15))

  local tireFactor = 1 + math.min(0.9, steering * 0.25) + math.min(0.35, speedMps / 90 * 0.35)
  local oilFactor = 1 + math.max(0, rpm - 3500) / 3500 * 0.5
  if oilTemp and oilTemp >= 0 then
    oilFactor = oilFactor + math.max(0, oilTemp - 105) / 30 * 0.9
  end

  local previousEngine = profile.engineHealth or 100
  local previousTires = profile.tireHealth or 100
  local previousOil = profile.oilHealth or 100

  profile.engineHealth = math.max(0, previousEngine - km * 0.00025 * engineFactor)
  profile.tireHealth = math.max(0, previousTires - km * 0.0028 * tireFactor)
  profile.oilHealth = math.max(0, previousOil - km * 0.01 * oilFactor)

  if math.abs(previousEngine - profile.engineHealth) > 0.0000001
    or math.abs(previousTires - profile.tireHealth) > 0.0000001
    or math.abs(previousOil - profile.oilHealth) > 0.0000001 then
    dirty = true
  end

  checkWearMilestones(profile, 'engine', profile.engineHealth)
  checkWearMilestones(profile, 'tires', profile.tireHealth)
  checkWearMilestones(profile, 'oil', profile.oilHealth)
end

-- === Active vehicle binding =================================================

local function resetTelemetry(token)
  telemetry.token = token
  telemetry.nonce = nil
  telemetry.seq = 0
  telemetry.baselineM = nil
  telemetry.lastRx = nil
  telemetry.speed = 0
  vehicleSensors = {
    rpm = 0, oilTempC = -1, coolantTempC = -1, fuel = -1,
    lowPressure = false, throttle = 0, brake = 0, steering = 0, radiatorLeak = false,
  }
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

function M.onVehicleTelemetry(id, vin, token, nonce, seq, speedMps, distanceM,
    rpm, oilTempC, coolantTempC, fuel, lowPressure, throttle, brake, steering, radiatorLeak)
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

  rpm = safeSensorNumber(rpm, 0)
  oilTempC = safeSensorNumber(oilTempC, -1)
  coolantTempC = safeSensorNumber(coolantTempC, -1)
  fuel = safeSensorNumber(fuel, -1)
  throttle = math.max(0, math.min(1, safeSensorNumber(throttle, 0)))
  brake = math.max(0, math.min(1, safeSensorNumber(brake, 0)))
  steering = safeSensorNumber(steering, 0)
  lowPressure = tonumber(lowPressure) and tonumber(lowPressure) > 0.5 or lowPressure == true
  radiatorLeak = tonumber(radiatorLeak) and tonumber(radiatorLeak) > 0.5 or radiatorLeak == true

  vehicleSensors.rpm = math.max(0, math.min(20000, rpm))
  vehicleSensors.oilTempC = oilTempC
  vehicleSensors.coolantTempC = coolantTempC
  vehicleSensors.fuel = (fuel >= 0 and fuel <= 1) and fuel or -1
  vehicleSensors.lowPressure = lowPressure
  vehicleSensors.throttle = throttle
  vehicleSensors.brake = brake
  vehicleSensors.steering = steering
  vehicleSensors.radiatorLeak = radiatorLeak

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

  updateFault(profile, 'low_tire_pressure', lowPressure, 'BeamNG electrics lowpressure signal')
  updateFault(profile, 'radiator_leak', radiatorLeak, 'BeamNG damageTracker radiatorLeak flag')
  updateFault(profile, 'engine_overheat', coolantTempC >= 0 and coolantTempC >= 110,
    coolantTempC >= 0 and ('Coolant temperature ' .. string.format('%.1f C', coolantTempC)) or '')
  updateFault(profile, 'oil_overheat', oilTempC >= 0 and oilTempC >= 130,
    oilTempC >= 0 and ('Oil temperature ' .. string.format('%.1f C', oilTempC)) or '')
  updateFault(profile, 'oil_service_due', profile.oilHealth <= 10,
    'Estimated oil life is at or below 10 percent')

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
  applyWear(profile, km, rpm, oilTempC, coolantTempC, throttle, steering, speedMps)
  updateFault(profile, 'engine_wear_critical', profile.engineHealth <= 15,
    'Estimated engine condition is critically low')
  updateFault(profile, 'tire_wear_critical', profile.tireHealth <= 10,
    'Estimated tire condition is critically low')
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

  uiTimer = uiTimer + dtR
  if uiTimer >= 1 then
    uiTimer = uiTimer - 1
    if uiTimer > 1 then uiTimer = 0 end
    if guihooks and guihooks.trigger then M.pushStatus() end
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
  uiTimer = 0
  resetTelemetry(activeToken)
  lifecycleLog('I', 'LIFECYCLE v0.3 core loaded')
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
    activeToken = activeToken,
    vin = activeVin,
    model = profile and profile.model or nil,
    odometerKm = profile and profile.odometerKm or 0,
    distanceSinceServiceKm = profile and profile.distanceSinceServiceKm or 0,
    engineHealth = profile and profile.engineHealth or 100,
    tireHealth = profile and profile.tireHealth or 100,
    oilHealth = profile and profile.oilHealth or 100,
    serviceDueKm = profile and math.max(0, SERVICE_INTERVAL_KM - (profile.distanceSinceServiceKm or 0)) or SERVICE_INTERVAL_KM,
    serviceOverdue = profile and (profile.distanceSinceServiceKm or 0) >= SERVICE_INTERVAL_KM or false,
    warningCount = profile and (function()
      local n = 0
      for _, active in pairs(profile.activeFaults or {}) do if active then n = n + 1 end end
      return n
    end)() or 0,
    oilTempC = vehicleSensors.oilTempC,
    coolantTempC = vehicleSensors.coolantTempC,
    rpm = vehicleSensors.rpm,
    fuel = vehicleSensors.fuel,
    lowPressure = vehicleSensors.lowPressure,
    radiatorLeak = vehicleSensors.radiatorLeak,
    activeFaults = profile and profile.activeFaults or {},
    activeFaultList = profile and (function()
      local list = {}
      for code, active in pairs(profile.activeFaults or {}) do
        if active then list[#list + 1] = code end
      end
      table.sort(list)
      return list
    end)() or {},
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

function M.pushStatus()
  if not (guihooks and guihooks.trigger) then return false end
  local ok = pcall(function()
    guihooks.trigger('LIFECYCLE_Status', M.getStatus())
    guihooks.trigger('LIFECYCLE_Manager', M.getManagerData())
  end)
  return ok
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
      engineHealth = profile.engineHealth,
      tireHealth = profile.tireHealth,
      oilHealth = profile.oilHealth,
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


function M.performService(kind)
  if not activeVin or not activeVehicleId then return false, 'no active vehicle' end
  local profile = profiles[activeVin]
  if not profile then return false, 'active vehicle profile not found' end
  kind = tostring(kind or 'full'):lower()
  local actions = {
    oil = function() profile.oilHealth = 100 end,
    tires = function() profile.tireHealth = 100 end,
    engine = function() profile.engineHealth = 100 end,
    full = function()
      profile.engineHealth = 100
      profile.tireHealth = 100
      profile.oilHealth = 100
    end,
  }
  local action = actions[kind]
  if not action then return false, 'unknown service type' end
  action()

  if type(profile.wearMilestones) ~= 'table' then profile.wearMilestones = {} end
  if kind == 'oil' then
    profile.wearMilestones.oil_75 = nil
    profile.wearMilestones.oil_50 = nil
    profile.wearMilestones.oil_25 = nil
    profile.wearMilestones.oil_10 = nil
    profile.activeFaults.oil_service_due = nil
    profile.distanceSinceServiceKm = 0
  elseif kind == 'tires' then
    profile.wearMilestones.tires_75 = nil
    profile.wearMilestones.tires_50 = nil
    profile.wearMilestones.tires_25 = nil
    profile.wearMilestones.tires_10 = nil
    profile.activeFaults.tire_wear_critical = nil
  elseif kind == 'engine' then
    profile.wearMilestones.engine_75 = nil
    profile.wearMilestones.engine_50 = nil
    profile.wearMilestones.engine_25 = nil
    profile.wearMilestones.engine_10 = nil
    profile.activeFaults.engine_wear_critical = nil
  elseif kind == 'full' then
    profile.wearMilestones = {}
    profile.activeFaults.oil_service_due = nil
    profile.activeFaults.engine_wear_critical = nil
    profile.activeFaults.tire_wear_critical = nil
    profile.distanceSinceServiceKm = 0
  end
  -- Physical BeamNG faults (for example tyre pressure or radiator leaks) are
  -- intentionally not cleared by a virtual service record.
  appendHistory(profile.serviceHistory, {
    type = kind,
    at = os.time(),
    odometerKm = profile.odometerKm or 0,
    note = 'LIFECYCLE maintenance record'
  })
  dirty = true
  local saved = saveProfiles('service: ' .. kind)
  lifecycleLog('I', 'Service recorded for VIN ' .. activeVin .. ': ' .. kind)
  M.pushStatus()
  return saved ~= false, saved == false and 'service recorded but save failed' or 'service recorded'
end

function M.getServiceHistory(vin)
  local profile = profiles[vin or activeVin]
  if not profile then return {} end
  return profile.serviceHistory or {}
end

function M.getFailureHistory(vin)
  local profile = profiles[vin or activeVin]
  if not profile then return {} end
  return profile.failureHistory or {}
end

function M.getManagerData()
  local profile = activeVin and profiles[activeVin] or nil
  local activeFaults = {}
  if profile and type(profile.activeFaults) == 'table' then
    for code, active in pairs(profile.activeFaults) do
      if active then activeFaults[#activeFaults + 1] = code end
    end
    table.sort(activeFaults)
  end
  return {
    activeVin = activeVin,
    activeVehicleId = activeVehicleId,
    status = M.getStatus(),
    activeFaults = activeFaults,
    vehicles = M.listProfiles(),
    serviceHistory = M.getServiceHistory(activeVin),
    failureHistory = M.getFailureHistory(activeVin),
  }
end

function M.forceSave(reason)
  return saveProfiles(reason or 'manual')
end

return M

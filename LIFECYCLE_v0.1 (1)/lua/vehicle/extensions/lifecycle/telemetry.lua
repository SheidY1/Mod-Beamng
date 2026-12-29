-- LIFECYCLE v0.2 - Vehicle side telemetry bridge
-- Loaded by lifecycle_core via queueLuaCommand. Accumulates distance at the
-- vehicle update rate with a speed deadband, and reports cumulative values so
-- stale, lost or duplicated messages cannot add distance to another vehicle.

local M = {}

local DEADBAND_MPS = 0.05
local MAX_SPEED_MPS = 150
local MAX_DT = 1.0

local distanceM = 0
local lastSpeedMps = 0
local sequence = 0
local nonce = ''

local function makeNonce()
  local objectId = 0
  pcall(function() objectId = tonumber(obj:getId()) or 0 end)
  local clock = math.floor(((os.clock and os.clock()) or 0) * 1000000) % 1000000000
  local timePart = (os.time and os.time()) or 0
  local randomPart = 0
  pcall(function() randomPart = math.random(0, 0x7fffffff) end)
  return string.format('%x_%x_%x_%x', math.floor(objectId), clock, math.floor(timePart) % 0x7fffffff, randomPart)
end

nonce = makeNonce()

function M.updateGFX(dt)
  dt = tonumber(dt) or 0
  if dt <= 0 then return end
  if dt > MAX_DT then dt = MAX_DT end
  local raw = 0
  if electrics and electrics.values then
    raw = tonumber(electrics.values.wheelspeed) or 0
  end
  if raw ~= raw then raw = 0 end
  local speed = math.abs(raw)
  if speed < DEADBAND_MPS then speed = 0 end
  if speed > MAX_SPEED_MPS then speed = MAX_SPEED_MPS end
  lastSpeedMps = speed
  if speed > 0 then
    distanceM = distanceM + speed * dt
  end
end

function M.requestTelemetry(vehicleId, vin, token)
  sequence = sequence + 1
  vehicleId = tonumber(vehicleId) or -1
  token = tonumber(token) or 0
  vin = tostring(vin or ''):gsub('[^%w]', '')
  local command = string.format(
    "lifecycle_core.onVehicleTelemetry(%d,'%s',%d,'%s',%d,%.4f,%.4f)",
    math.floor(vehicleId), vin, math.floor(token), nonce, sequence, lastSpeedMps, distanceM
  )
  if obj and obj.queueGameEngineLua then
    obj:queueGameEngineLua(command)
  end
end

function M.getState()
  return {
    nonce = nonce,
    sequence = sequence,
    speedMps = lastSpeedMps,
    distanceM = distanceM,
    deadbandMps = DEADBAND_MPS,
  }
end

return M

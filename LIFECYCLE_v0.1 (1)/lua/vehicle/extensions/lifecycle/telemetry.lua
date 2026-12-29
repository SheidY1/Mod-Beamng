-- LIFECYCLE v0.3 - Vehicle side telemetry bridge
-- Reads available live vehicle signals and reports cumulative distance plus
-- condition inputs to the Game Engine extension. All optional APIs are guarded.

local M = {}

local DEADBAND_MPS = 0.05
local MAX_SPEED_MPS = 150
local MAX_DT = 1.0

local distanceM = 0
local lastSpeedMps = 0
local sequence = 0
local nonce = ''

local live = {
  rpm = 0,
  oilTempC = -1,
  coolantTempC = -1,
  fuel = -1,
  lowPressure = 0,
  throttle = 0,
  brake = 0,
  steering = 0,
  radiatorLeak = 0,
}

local function finiteNumber(value, fallback)
  value = tonumber(value)
  if not value or value ~= value or value == math.huge or value == -math.huge then
    return fallback
  end
  return value
end

local function makeNonce()
  local objectId = 0
  pcall(function() objectId = tonumber(obj:getId()) or 0 end)
  local clock = math.floor(((os.clock and os.clock()) or 0) * 1000000) % 1000000000
  local timePart = (os.time and os.time()) or 0
  local randomPart = 0
  pcall(function() randomPart = math.random(0, 0x7fffffff) end)
  return string.format('%x_%x_%x_%x', math.floor(objectId), clock,
    math.floor(timePart) % 0x7fffffff, randomPart)
end

local function readLiveSignals()
  local values = {}
  if electrics and type(electrics.values) == 'table' then
    values = electrics.values
  end

  live.rpm = math.max(0, finiteNumber(values.rpmTacho or values.rpm, 0))
  live.fuel = finiteNumber(values.fuel, -1)
  live.lowPressure = (values.lowpressure == true or finiteNumber(values.lowpressure, 0) > 0.5) and 1 or 0
  live.throttle = math.max(0, math.min(1, finiteNumber(values.throttle_input, 0)))
  live.brake = math.max(0, math.min(1, finiteNumber(values.brake_input, 0)))
  live.steering = finiteNumber(values.steering, finiteNumber(values.steering_input, 0))
  live.oilTempC = finiteNumber(values.oilTemperature or values.oilTemp, -1)
  live.coolantTempC = finiteNumber(values.coolantTemperature or values.waterTemperature, -1)

  -- The standard combustion-engine thermal object is not present on every
  -- vehicle (for example EVs and some custom powertrains), so use it optionally.
  pcall(function()
    if powertrain and type(powertrain.getDevice) == 'function' then
      local engine = powertrain.getDevice('mainEngine')
      local thermals = engine and engine.thermals
      if type(thermals) == 'table' then
        live.oilTempC = finiteNumber(thermals.oilTemperature, live.oilTempC)
        live.coolantTempC = finiteNumber(thermals.coolantTemperature, live.coolantTempC)
      end
    end
  end)

  live.radiatorLeak = 0
  pcall(function()
    if damageTracker and type(damageTracker.getDamage) == 'function' then
      live.radiatorLeak = damageTracker.getDamage('engine', 'radiatorLeak') and 1 or 0
    end
  end)
end

nonce = makeNonce()

function M.updateGFX(dt)
  dt = finiteNumber(dt, 0)
  if dt <= 0 then return end
  if dt > MAX_DT then dt = MAX_DT end

  local raw = 0
  if electrics and electrics.values then
    raw = finiteNumber(electrics.values.wheelspeed, 0)
  end
  local speed = math.abs(raw)
  if speed < DEADBAND_MPS then speed = 0 end
  if speed > MAX_SPEED_MPS then speed = MAX_SPEED_MPS end
  lastSpeedMps = speed
  if speed > 0 then distanceM = distanceM + speed * dt end

  readLiveSignals()
end

function M.requestTelemetry(vehicleId, vin, token)
  sequence = sequence + 1
  vehicleId = math.floor(finiteNumber(vehicleId, -1))
  token = math.floor(finiteNumber(token, 0))
  vin = tostring(vin or ''):gsub('[^%w]', '')

  local command = string.format(
    "lifecycle_core.onVehicleTelemetry(%d,%q,%d,%q,%d,%.4f,%.4f,%.2f,%.2f,%.2f,%.4f,%d,%.4f,%.4f,%.4f,%d)",
    vehicleId, vin, token, nonce, sequence, lastSpeedMps, distanceM,
    live.rpm, live.oilTempC, live.coolantTempC, live.fuel, live.lowPressure,
    live.throttle, live.brake, live.steering, live.radiatorLeak
  )
  if obj and obj.queueGameEngineLua then
    obj:queueGameEngineLua(command)
  end
end

function M.getState()
  return {
    nonce = nonce, sequence = sequence, speedMps = lastSpeedMps,
    distanceM = distanceM, deadbandMps = DEADBAND_MPS,
    rpm = live.rpm, oilTempC = live.oilTempC,
    coolantTempC = live.coolantTempC, fuel = live.fuel,
    lowPressure = live.lowPressure == 1, radiatorLeak = live.radiatorLeak == 1
  }
end

return M

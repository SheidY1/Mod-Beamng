-- LIFECYCLE Game Engine extension regression tests (Lua 5.1+/5.4 compatible)

local savedDatabase = nil
local eventLog = {}
local vehicle = { dyn = {} }

_G.log = function() end
_G.FS = {
  fileExists = function(self, path) return false end,
  directoryExists = function(self, path) return true end,
  directoryCreate = function(self, path, recursive) return true end,
  copyFile = function(self, src, dst) return true end,
}
_G.jsonReadFile = function(path) return savedDatabase end
_G.jsonWriteFile = function(path, payload, pretty)
  savedDatabase = payload
  return true
end
_G.guihooks = {
  trigger = function(name, payload)
    eventLog[#eventLog + 1] = { name = name, payload = payload }
  end
}
_G.be = {
  getObjectByID = function(self, id)
    if id == 1 then return vehicle end
    return nil
  end,
  getPlayerVehicleID = function(self, player) return 1 end,
}

function vehicle:getDynDataFieldbyName(name, index)
  return self.dyn[name]
end
function vehicle:setField(name, index, value) return true end
function vehicle:setDynDataFieldbyName(name, index, value)
  self.dyn[name] = value
end
function vehicle:getJBeamFilename() return 'etk800' end
function vehicle:getField(name, default) return 'default_config' end
function vehicle:queueLuaCommand(command) self.lastCommand = command end

local core = dofile('LIFECYCLE_v0.1 (1)/lua/ge/extensions/lifecycle/core.lua')
core.onExtensionLoaded()

local status = core.getStatus()
assert(status.active == true, 'active vehicle should bind on extension load')
assert(type(status.vin) == 'string' and #status.vin == 17, 'new vehicle must receive 17-character VIN')
assert(status.activeToken > 0, 'active telemetry token must be exposed')
assert(status.engineHealth == 100 and status.tireHealth == 100 and status.oilHealth == 100,
  'new vehicle condition must start at 100 percent')

local vin, token = status.vin, status.activeToken
assert(core.onVehicleTelemetry(1, vin, token, 'test_nonce', 1, 5, 0,
  3500, 100, 95, 0.8, 0, 0.5, 0.1, 0.2, 0), 'first telemetry packet should establish baseline')
assert(core.onVehicleTelemetry(1, vin, token, 'test_nonce', 2, 5, 50,
  3500, 100, 95, 0.8, 0, 0.5, 0.1, 0.2, 0), 'second telemetry packet should be accepted')

status = core.getStatus()
assert(math.abs(status.odometerKm - 0.05) < 0.000001, 'odometer should add 50 metres')
assert(status.engineHealth < 100 and status.tireHealth < 100 and status.oilHealth < 100,
  'wear model should reduce component life after driving')

assert(core.onVehicleTelemetry(1, vin, token, 'test_nonce', 3, 5, 100,
  3500, 100, 95, 0.8, 1, 0.5, 0.1, 0.2, 0), 'low pressure packet should be accepted')
assert(core.getStatus().warningCount >= 1, 'low tire pressure should create an active warning')

assert(core.onVehicleTelemetry(1, vin, token, 'test_nonce', 4, 5, 150,
  3500, 100, 95, 0.8, 0, 0.5, 0.1, 0.2, 0), 'warning clear packet should be accepted')
assert(core.getStatus().warningCount == 0, 'low pressure warning should clear when signal clears')

local serviced, message = core.performService('oil')
assert(serviced == true, 'oil service should save successfully: ' .. tostring(message))
status = core.getStatus()
assert(status.oilHealth == 100, 'oil service should restore the oil-life estimate')
assert(status.distanceSinceServiceKm == 0, 'oil service should reset service distance')

local manager = core.getManagerData()
assert(#manager.vehicles == 1, 'manager should expose one stored vehicle')
assert(#manager.serviceHistory == 1, 'manager should expose new service record')
assert(#manager.failureHistory >= 2, 'fault detection and clearing should be recorded')
assert(savedDatabase and savedDatabase.version == 3, 'database should be persisted with schema v3')
assert(#eventLog > 0, 'UI status events should be emitted')

print('LIFECYCLE core tests: PASS')

-- LIFECYCLE Vehicle Lua telemetry bridge regression tests

local queued = nil
_G.obj = {
  getId = function(self) return 7 end,
  queueGameEngineLua = function(self, command) queued = command end,
}
_G.electrics = {
  values = {
    wheelspeed = 10,
    rpmTacho = 3000,
    fuel = 0.65,
    lowpressure = 1,
    throttle_input = 0.4,
    brake_input = 0.1,
    steering_input = -0.5,
  }
}
_G.powertrain = {
  getDevice = function(name)
    return { thermals = { oilTemperature = 108, coolantTemperature = 97 } }
  end
}
_G.damageTracker = {
  getDamage = function(category, flag) return flag == 'radiatorLeak' end
}

local telemetry = dofile('LIFECYCLE_v0.1 (1)/lua/vehicle/extensions/lifecycle/telemetry.lua')
telemetry.updateGFX(0.5)
telemetry.updateGFX(2.0) -- capped at one second to avoid a stall causing a distance spike

local state = telemetry.getState()
assert(math.abs(state.distanceM - 15) < 0.000001, 'distance accumulation and dt cap should work')
assert(state.rpm == 3000, 'RPM should be read from electrics')
assert(state.oilTempC == 108 and state.coolantTempC == 97, 'engine thermals should be read when available')
assert(state.fuel == 0.65, 'fuel ratio should be forwarded')
assert(state.lowPressure == true, 'low pressure should be forwarded')
assert(state.radiatorLeak == true, 'radiator leak flag should be forwarded')

telemetry.requestTelemetry(1, 'LIFECYCLEVIN12345', 9)
assert(type(queued) == 'string' and queued:find('lifecycle_core.onVehicleTelemetry', 1, true),
  'telemetry request should queue Game Engine callback')
assert(queued:find('3000.00,108.00,97.00,0.6500,1', 1, true),
  'queued command should contain thermal, fuel and tire-pressure values')

print('LIFECYCLE vehicle telemetry tests: PASS')

angular.module('beamng.apps')
.directive('lifecycleManager', [function () {
  return {
    restrict: 'E',
    replace: true,
    template:
      '<div class="lifecycle-manager" style="display:block;width:100%;height:100%;min-height:260px;box-sizing:border-box;background:#101416;color:#eef0ed;opacity:1;visibility:visible;padding:14px;overflow:auto;">' +
        '<div class="lm-head"><div><b>LIFECYCLE</b><small>VEHICLE MANAGER / LIVE DATA</small></div><span ng-class="{live:data.status.telemetryFresh}">{{data.status.telemetryFresh ? "CONNECTED" : "WAITING FOR TELEMETRY"}}</span></div>' +
        '<div class="lm-empty" ng-if="!data.status.active">NO ACTIVE VEHICLE. SPAWN OR ENTER A VEHICLE.</div>' +
        '<div ng-if="data.status.active">' +
          '<div class="lm-current"><small>ACTIVE VEHICLE · OBJECT {{data.activeVehicleId}}</small><b>{{data.status.model || "UNKNOWN VEHICLE"}}</b><span>VIN: {{data.status.vin}}</span><span>IDENTITY: {{data.status.identityStatus || "UNKNOWN"}}</span><strong>{{data.status.odometerKm | number:1}} KM</strong></div>' +
          '<div class="lm-metrics"><div><small>ENGINE</small><b>{{data.status.engineHealth | number:0}}%</b></div><div><small>TYRES</small><b>{{data.status.tireHealth | number:0}}%</b></div><div><small>OIL LIFE</small><b>{{data.status.oilHealth | number:0}}%</b></div><div><small>ACTIVE FAULTS</small><b>{{data.activeFaults.length}}</b></div></div>' +
          '<div class="lm-section"><div class="lm-title">ACTIVE DIAGNOSTICS</div><div class="lm-fault" ng-repeat="fault in data.activeFaults track by fault">{{fault}}</div><div class="lm-empty" ng-if="!data.activeFaults.length">NO ACTIVE DIAGNOSTIC WARNINGS</div></div>' +
        '</div>' +
        '<div class="lm-section"><div class="lm-title">GARAGE · {{data.vehicles.length}} VEHICLE RECORDS</div><div class="lm-vehicle-list"><div class="lm-vehicle" ng-repeat="vehicle in data.vehicles track by vehicle.vin" ng-class="{active:vehicle.vin === data.activeVin}"><b>{{vehicle.model}}</b><small>{{vehicle.vin}} · {{vehicle.odometerKm | number:1}} KM</small><span>ENGINE {{vehicle.engineHealth | number:0}}% · TYRES {{vehicle.tireHealth | number:0}}% · OIL {{vehicle.oilHealth | number:0}}%</span></div><div class="lm-empty" ng-if="!data.vehicles.length">NO SAVED VEHICLES</div></div></div>' +
        '<div class="lm-columns"><div class="lm-section"><div class="lm-title">SERVICE HISTORY</div><div class="lm-history" ng-repeat="item in data.serviceHistory track by $index"><b>{{item.type | uppercase}}</b><small>{{formatDate(item.at)}} · {{item.odometerKm | number:1}} KM</small></div><div class="lm-empty" ng-if="!data.serviceHistory.length">NO SERVICE RECORDS</div></div><div class="lm-section"><div class="lm-title">FAULT HISTORY</div><div class="lm-history" ng-repeat="item in data.failureHistory track by $index"><b>{{item.type}} · {{item.action}}</b><small>{{item.detail}}</small><small>{{formatDate(item.at)}}</small></div><div class="lm-empty" ng-if="!data.failureHistory.length">NO FAULT HISTORY</div></div></div>' +
        '<div class="lm-foot">PER-VEHICLE VIN RECORDS · LIVE CORE FEED</div>' +
      '</div>',
    link: function (scope) {
      function runEngineLua(command) {
        if (typeof bngApi !== 'undefined' && bngApi && typeof bngApi.engineLua === 'function') {
          bngApi.engineLua(command);
        } else {
          console.error('[LIFECYCLE Manager] BeamNG bngApi bridge is unavailable.');
        }
      }
      scope.data = { activeVin:null, activeVehicleId:null, status:{active:false,telemetryFresh:false}, activeFaults:[], vehicles:[], serviceHistory:[], failureHistory:[] };
      scope.formatDate = function (stamp) {
        var n = Number(stamp);
        return n > 0 ? new Date(n * 1000).toLocaleString() : '—';
      };
      scope.$on('LIFECYCLE_Manager', function (event, data) {
        if (!data || typeof data !== 'object') return;
        scope.$evalAsync(function () {
          scope.data = {
            activeVin: data.activeVin || null,
            activeVehicleId: data.activeVehicleId,
            status: data.status || {active:false,telemetryFresh:false},
            activeFaults: angular.isArray(data.activeFaults) ? data.activeFaults : [],
            vehicles: angular.isArray(data.vehicles) ? data.vehicles : [],
            serviceHistory: angular.isArray(data.serviceHistory) ? data.serviceHistory.slice().reverse() : [],
            failureHistory: angular.isArray(data.failureHistory) ? data.failureHistory.slice().reverse() : []
          };
        });
      });
      runEngineLua('lifecycle_core.pushStatus()');
    }
  };
}]);

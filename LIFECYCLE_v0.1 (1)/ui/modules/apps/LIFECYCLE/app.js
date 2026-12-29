angular.module('beamng.apps')
.directive('lifecycleHud', [function () {
  return {
    restrict: 'E',
    replace: true,
    template:
      '<div class="lifecycle-hud">' +
        '<div class="lc-head">' +
          '<div class="lc-brand"><span class="lc-mark">L</span><div><b>LIFECYCLE</b><small>VEHICLE INTELLIGENCE</small></div></div>' +
          '<span class="lc-live" ng-class="{\'is-live\': status.active && status.telemetryFresh}"><i></i>{{status.active ? (status.telemetryFresh ? \'LIVE\' : \'STANDBY\') : \'NO VEHICLE\'}}</span>' +
        '</div>' +
        '<div class="lc-main">' +
          '<div class="lc-model">{{status.model || \'Waiting for vehicle\'}}</div>' +
          '<div class="lc-odo"><strong>{{status.active ? (status.odometerKm | number:1) : "—"}}</strong><span>KM</span></div>' +
          '<div class="lc-odo-label">SAVED ODOMETER · {{status.identityStatus || "NO VEHICLE ID"}} <span ng-if="status.vin">· VIN {{status.vin}}</span></div>' +
        '</div>' +
        '<div class="lc-health">' +
          '<div class="lc-health-card"><div class="lc-health-top"><span>ENGINE</span><b>{{status.engineHealth | number:0}}%</b></div><div class="lc-bar"><i ng-style="{width: status.engineHealth + \'%\'}" ng-class="{critical: status.engineHealth < 25, warning: status.engineHealth < 55}"></i></div></div>' +
          '<div class="lc-health-card"><div class="lc-health-top"><span>TYRES</span><b>{{status.tireHealth | number:0}}%</b></div><div class="lc-bar"><i ng-style="{width: status.tireHealth + \'%\'}" ng-class="{critical: status.tireHealth < 20, warning: status.tireHealth < 45}"></i></div></div>' +
          '<div class="lc-health-card"><div class="lc-health-top"><span>OIL LIFE</span><b>{{status.oilHealth | number:0}}%</b></div><div class="lc-bar"><i ng-style="{width: status.oilHealth + \'%\'}" ng-class="{critical: status.oilHealth < 15, warning: status.oilHealth < 35}"></i></div></div>' +
        '</div>' +
        '<div class="lc-data">' +
          '<div><small>SPEED</small><b>{{status.speedKmh | number:0}} KM/H</b></div>' +
          '<div><small>ENGINE RPM</small><b>{{status.rpm | number:0}}</b></div>' +
          '<div><small>OIL TEMP</small><b>{{status.oilTempC >= 0 ? (status.oilTempC | number:0) + \'°C\' : \'—\'}}</b></div>' +
          '<div><small>COOLANT</small><b>{{status.coolantTempC >= 0 ? (status.coolantTempC | number:0) + \'°C\' : \'—\'}}</b></div>' +
          '<div><small>FUEL</small><b>{{status.fuel >= 0 ? (status.fuel * 100 | number:0) + \'%\' : \'—\'}}</b></div>' +
        '</div>' +
        '<div class="lc-alert" ng-if="status.warningCount > 0"><i></i>{{status.warningCount}} ACTIVE WARNING(S)</div>' +
        '<div class="lc-fault-list" ng-if="status.activeFaults.length"><div ng-repeat="fault in status.activeFaults track by fault">{{fault}}</div></div>' +
        '<div class="lc-no-fault" ng-if="status.active && status.telemetryFresh && !status.activeFaults.length">NO ACTIVE WARNINGS</div>' +
        '<div class="lc-service"><span ng-if="!status.serviceOverdue">SERVICE IN {{status.serviceDueKm | number:0}} KM</span><span class="overdue" ng-if="status.serviceOverdue">SERVICE OVERDUE</span><span>{{status.distanceSinceServiceKm | number:0}} KM SINCE SERVICE</span></div>' +
        '<div class="lc-actions">' +
          '<button ng-click="performService(\'oil\')" ng-disabled="!status.active">OIL SERVICE</button>' +
          '<button ng-click="performService(\'tires\')" ng-disabled="!status.active">TYRE SERVICE</button>' +
          '<button class="primary" ng-click="performService(\'full\')" ng-disabled="!status.active">FULL SERVICE</button>' +
        '</div>' +
        '<div class="lc-foot"><span><i></i> {{status.telemetryFresh ? "LIVE VEHICLE LINK" : "WAITING FOR LIVE TELEMETRY"}} · ESTIMATED WEAR</span><span>{{status.profilesCount || 0}} VEHICLE RECORDS</span></div>' +
      '</div>',
    link: function (scope) {
      function runEngineLua(command) {
        if (typeof bngApi !== 'undefined' && bngApi && typeof bngApi.engineLua === 'function') {
          bngApi.engineLua(command);
        } else {
          console.error('[LIFECYCLE] BeamNG bngApi bridge is unavailable.');
        }
      }

      scope.status = {
        active: false, odometerKm: 0, distanceSinceServiceKm: 0,
        engineHealth: 100, tireHealth: 100, oilHealth: 100,
        serviceDueKm: 10000, serviceOverdue: false, warningCount: 0,
        rpm: 0, oilTempC: -1, coolantTempC: -1, fuel: -1,
        profilesCount: 0, telemetryFresh: false, activeFaults: [], identityStatus: ''
      };

      scope.$on('LIFECYCLE_Status', function (event, data) {
        if (!data || typeof data !== 'object') return;
        scope.$evalAsync(function () {
          scope.status = {
            active: !!data.active,
            model: data.model || '',
            vin: data.vin || '',
            identityStatus: data.identityStatus || '',
            activeFaults: angular.isArray(data.activeFaultList) ? data.activeFaultList : [],
            odometerKm: Math.max(0, Number(data.odometerKm) || 0),
            distanceSinceServiceKm: Math.max(0, Number(data.distanceSinceServiceKm) || 0),
            engineHealth: Math.max(0, Math.min(100, Number(data.engineHealth) || 0)),
            tireHealth: Math.max(0, Math.min(100, Number(data.tireHealth) || 0)),
            oilHealth: Math.max(0, Math.min(100, Number(data.oilHealth) || 0)),
            serviceDueKm: Math.max(0, Number(data.serviceDueKm) || 0),
            serviceOverdue: !!data.serviceOverdue,
            warningCount: Number(data.warningCount) || 0,
            lowPressure: !!data.lowPressure,
            radiatorLeak: !!data.radiatorLeak,
            rpm: Number(data.rpm) || 0,
            oilTempC: Number(data.oilTempC),
            coolantTempC: Number(data.coolantTempC),
            fuel: Number(data.fuel),
            telemetryFresh: !!data.telemetryFresh,
            speedKmh: (Number(data.speedMps) || 0) * 3.6,
            profilesCount: Number(data.profilesCount) || 0
          };
        });
      });

      scope.performService = function (kind) {
        if (!scope.status.active) return;
        var allowed = { oil: true, tires: true, full: true };
        if (!allowed[kind]) return;
        runEngineLua('lifecycle_core.performService("' + kind + '")');
      };

      runEngineLua('lifecycle_core.pushStatus()');
    }
  };
}]);

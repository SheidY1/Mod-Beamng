angular.module('beamng.apps')
.directive('lifecycleHud', ['bngApi', '$interval', function (bngApi, $interval) {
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
          '<div class="lc-odo"><strong>{{status.odometerKm | number:1}}</strong><span>KM</span></div>' +
          '<div class="lc-odo-label">TOTAL ODOMETER</div>' +
        '</div>' +
        '<div class="lc-bottom">' +
          '<div class="lc-cell"><small>VEHICLE SPEED</small><b>{{status.speedKmh | number:0}} <em>KM/H</em></b></div>' +
          '<div class="lc-cell lc-vin"><small>VEHICLE IDENTIFICATION</small><b>{{status.vin || \'—\'}}</b></div>' +
        '</div>' +
        '<div class="lc-foot"><span><i></i> IDENTITY {{status.identityStatus || \'PENDING\'}}</span><span>{{status.profilesCount || 0}} VEHICLE RECORDS</span></div>' +
      '</div>',
    link: function (scope) {
      scope.status = { active: false, odometerKm: 0, speedKmh: 0, profilesCount: 0 };
      var alive = true;

      function update() {
        if (!alive || !bngApi || !bngApi.engineLua) return;
        bngApi.engineLua('return jsonEncode(lifecycle_core.getStatus())', function (result) {
          if (!alive || result === undefined || result === null) return;
          try {
            var data = angular.isString(result) ? JSON.parse(result) : result;
            if (data && data.result !== undefined) data = data.result;
            if (!data || typeof data !== 'object') return;
            scope.$evalAsync(function () {
              scope.status = {
                active: !!data.active,
                model: data.model || '',
                vin: data.vin || '',
                identityStatus: data.identityStatus || '',
                odometerKm: Number(data.odometerKm) || 0,
                speedKmh: (Number(data.speedMps) || 0) * 3.6,
                telemetryFresh: !!data.telemetryFresh,
                profilesCount: Number(data.profilesCount) || 0
              };
            });
          } catch (e) {}
        });
      }

      update();
      var timer = $interval(update, 1000);
      scope.$on('$destroy', function () {
        alive = false;
        if (timer) $interval.cancel(timer);
      });
    }
  };
}]);

angular.module('beamng.apps')
.directive('lifecycleManager', ['bngApi', function (bngApi) {
  return {
    restrict: 'E',
    replace: true,
    template:
      '<div class="lifecycle-manager">' +
        '<div class="lm-head"><div><b>LIFECYCLE</b><small>GARAGE / VEHICLE MANAGER</small></div><span>{{data.vehicles.length || 0}} RECORDS</span></div>' +
        '<div class="lm-current" ng-if="data.activeVin"><small>ACTIVE VEHICLE</small><b>{{data.activeVin}}</b><span>OBJECT ID {{data.activeVehicleId}}</span></div>' +
        '<div class="lm-empty" ng-if="!data.activeVin">No active vehicle. Enter a vehicle to load its record.</div>' +
        '<div class="lm-section"><div class="lm-title">GARAGE</div><div class="lm-vehicle-list">' +
          '<div class="lm-vehicle" ng-repeat="vehicle in data.vehicles track by vehicle.vin" ng-class="{active: vehicle.vin === data.activeVin}">' +
            '<div class="lm-vehicle-main"><b>{{vehicle.model}}</b><small>{{vehicle.vin}}</small></div>' +
            '<div class="lm-vehicle-stats"><span>{{vehicle.odometerKm | number:0}} KM</span><span>E {{vehicle.engineHealth | number:0}}%</span><span>T {{vehicle.tireHealth | number:0}}%</span></div>' +
          '</div>' +
          '<div class="lm-empty" ng-if="!data.vehicles.length">No saved vehicles yet.</div>' +
        '</div></div>' +
        '<div class="lm-columns">' +
          '<div class="lm-section"><div class="lm-title">SERVICE HISTORY</div><div class="lm-history" ng-repeat="item in data.serviceHistory.slice().reverse().slice(0,5) track by $index"><b>{{item.type | uppercase}}</b><small>{{formatDate(item.at)}} · {{item.odometerKm | number:0}} KM</small></div><div class="lm-empty" ng-if="!data.serviceHistory.length">No service entries.</div></div>' +
          '<div class="lm-section"><div class="lm-title">FAULT HISTORY</div><div class="lm-history" ng-repeat="item in data.failureHistory.slice().reverse().slice(0,5) track by $index"><b>{{item.type | uppercase}} · {{item.action | uppercase}}</b><small>{{item.detail}}</small><small>{{formatDate(item.at)}}</small></div><div class="lm-empty" ng-if="!data.failureHistory.length">No faults recorded.</div></div>' +
        '</div>' +
        '<div class="lm-foot">VEHICLE RECORDS ARE STORED BY VIN · LAST 50 EVENTS PER HISTORY</div>' +
      '</div>',
    link: function (scope) {
      scope.data = { activeVin: null, activeVehicleId: null, vehicles: [], serviceHistory: [], failureHistory: [] };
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
            vehicles: angular.isArray(data.vehicles) ? data.vehicles : [],
            serviceHistory: angular.isArray(data.serviceHistory) ? data.serviceHistory : [],
            failureHistory: angular.isArray(data.failureHistory) ? data.failureHistory : []
          };
        });
      });
      bngApi.engineLua('lifecycle_core.pushStatus()');
    }
  };
}]);

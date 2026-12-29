LIFECYCLE HUD — Vehicle Status
================================

Путь приложения:
ui/modules/apps/LIFECYCLE/

Файлы:
- app.json — регистрация HUD App в BeamNG.
- app.js   — AngularJS directive и чтение состояния Core.
- app.css  — оформление интерфейса.

Зависимость:
HUD ожидает, что Game Engine Lua extension lifecycle_core уже загружен
и предоставляет lifecycle_core.getStatus().

Отображаемые данные:
- модель активного автомобиля;
- общий пробег (км);
- скорость (км/ч), вычисляемая из speedMps;
- VIN;
- статус телеметрии;
- количество записей автомобилей.

Установка:
Папка ui должна находиться на верхнем уровне содержимого мода.
Для распакованного мода:
mods/unpacked/LIFECYCLE_v0.1 (1)/ui/modules/apps/LIFECYCLE/

После установки открой Freeroam → Esc → UI Apps → Add App
и выбери "LIFECYCLE — Vehicle Status".

Примечание:
Пока не отображаются здоровье двигателя и шин: Core v0.2 не предоставляет
эти показатели в getStatus(). Они будут подключены после реализации
реальной системы диагностики, чтобы HUD не показывал фиктивные данные.

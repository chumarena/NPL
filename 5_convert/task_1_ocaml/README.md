# 5.1 GeoJSON → KML

Тема: Конвертация данных  
Язык: OCaml  
Ветка: `5_task_1_ocaml`

## Постановка задачи

Конвертер географических данных из формата GeoJSON (RFC 7946) в KML 2.2 — формат Google Earth. JSON разбирается собственным парсером: значение JSON описано вариантным типом, ошибки разбора выводятся с номером строки и столбца. Поддерживаются `FeatureCollection`, `Feature` и геометрии `Point`, `LineString`, `Polygon` (с внутренними кольцами), `MultiPoint`, `MultiLineString`, `MultiPolygon`, `GeometryCollection`.

Преобразование: `Feature` → `Placemark`; свойство `name` → `<name>`, `description` → `<description>`, остальные свойства → `<ExtendedData>`; `Polygon` → `outerBoundaryIs` / `innerBoundaryIs`; `Multi*` и `GeometryCollection` → `MultiGeometry`. Порядок координат «долгота, широта[, высота]» сохраняется, специальные символы XML экранируются. Проверяется, что кольца полигонов замкнуты, координаты лежат в допустимых диапазонах, в `LineString` не меньше двух точек; ошибка указывает путь к элементу, например `features[3].geometry.coordinates[0]`.

Входные данные: файл GeoJSON, необязательный флаг `-o` с именем выходного файла.

Выходные данные: KML-документ в консоли или в файле. Результат открывается в Google Earth.

## Файлы

- `geojson2kml.ml` — программа (только стандартная библиотека)
- `spb.geojson` — достопримечательности Петербурга с разными типами геометрий
- `multi_line.geojson` — отдельный пример MultiLineString
- `bad_ring.geojson` — незамкнутое кольцо полигона
- `bad_json.geojson` — синтаксическая ошибка JSON

## Запуск программы

```
ocamlopt -o geojson2kml geojson2kml.ml
./geojson2kml spb.geojson -o spb.kml
./geojson2kml multi_line.geojson -o multi_line.kml
./geojson2kml bad_ring.geojson
./geojson2kml bad_json.geojson
```

## Особенности проверки

Для переносной установки Windows в PowerShell выполните

```
$env:Path = 'C:\NPL-portable\opam\5.3.0\bin;' + $env:Path
ocamlopt -o geojson2kml.exe geojson2kml.ml
.\geojson2kml.exe spb.geojson -o spb.kml
```

Числа с ведущими нулями, незавершённой дробью или экспонентой отклоняются с указанием места ошибки.

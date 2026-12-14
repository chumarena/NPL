# 5.3 vCard → JSON

Тема: Конвертация данных  
Язык: Ruby  
Ветка: `5_task_3_ruby`

## Постановка задачи

Конвертер файлов контактов `.vcf` (vCard 2.1, 3.0 и 4.0) в JSON. Разбор учитывает: несколько контактов в одном файле; развёртывание перенесённых строк (строка, начинающаяся с пробела или табуляции, продолжает предыдущую); группы и параметры свойств (`item1.TEL;TYPE=work,voice:…`, а также старую запись `TEL;WORK;CELL:…`); экранирование `\,`, `\;`, `\n`; структурированные свойства `N` → `{family, given, additional, prefix, suffix}` и `ADR` → `{po_box, extended, street, locality, region, postal_code, country}`; кодировку `QUOTED-PRINTABLE` с мягкими переносами и параметр `CHARSET` (экспорт старых телефонов). Многозначные свойства (`TEL`, `EMAIL`, `ADR`, `URL`) собираются в массивы с типами.

Входные данные: файл `.vcf`, флаги `-o <файл>` и `--jcard`.

Выходные данные: по умолчанию — удобочитаемый JSON (массив контактов с полями `full_name`, `name`, `phones`, `emails`, `addresses`, `org`, `title`, `birthday`, `note`, `urls`); с флагом `--jcard` — формат jCard (RFC 7095). Неизвестные свойства сохраняются в поле `extra` с предупреждением в stderr; контакт без обязательного `FN` и строки вне карточек тоже дают предупреждение с номером.

## Файлы

- `vcard2json.rb` — программа
- `android_v21.vcf` — экспорт в стиле старого Android: vCard 2.1, quoted-printable, кириллица
- `macos_v30.vcf` — экспорт в стиле macOS Contacts: vCard 3.0, группы item1., перенос строк
- `modern_v40.vcf` — vCard 4.0
- `broken.vcf` — файл с ошибками

## Запуск программы

```
ruby vcard2json.rb android_v21.vcf
ruby vcard2json.rb macos_v30.vcf -o contacts.json
ruby vcard2json.rb modern_v40.vcf --jcard
ruby vcard2json.rb broken.vcf
```

## Особенности проверки

В режиме --jcard параметр VALUE задаёт тип в третьем поле записи. В modern_v40.vcf телефон имеет тип uri, дата рождения записывается как 1992-08-30, два псевдонима сохраняются отдельно.

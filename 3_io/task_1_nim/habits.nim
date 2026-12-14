# 3.1 Консольный трекер привычек (Nim).
#
# Команды:
#   add <привычка>          добавить привычку
#   remove <привычка>       удалить привычку
#   done <привычка> [дата]  отметить выполнение (по умолчанию сегодня), дата ГГГГ-ММ-ДД
#   list                    список привычек и отметка за сегодня
#   stats [привычка]        сетка за 30 дней, серии, процент выполнения
#   export <файл.csv>       выгрузка истории в CSV
# Без аргументов программа работает в интерактивном режиме.
#
# Данные хранятся в текстовом файле habits.txt, строка на привычку:
#   имя|2026-11-20,2026-11-21,2026-11-23
# Запись идёт во временный файл, который затем переименовывается в habits.txt,
# поэтому сбой во время записи не портит старые данные.
#
# Запуск:
#   nim c -d:release habits.nim
#   ./habits add Reading

import std/[os, strutils, times, algorithm, sets]

const
  DataFile = "habits.txt"
  DateFormat = "yyyy-MM-dd"
  GridDays = 30

type
  Habit = object
    name: string
    days: HashSet[string]       # даты выполнения в формате ГГГГ-ММ-ДД

  TrackerError = object of CatchableError

# ---------------------------------------------------------------------------
# Работа с файлом
# ---------------------------------------------------------------------------

proc toSeq[T](s: HashSet[T]): seq[T] =
  for x in s: result.add(x)

proc fail(msg: string) =
  raise newException(TrackerError, msg)

proc isValidDate(s: string): bool =
  try:
    discard parse(s, DateFormat)
    result = s.len == 10
  except TimeParseError:
    result = false

proc looksLikeDate(s: string): bool =
  ## Похоже ли слово на дату ГГГГ-ММ-ДД (проверка формы, не корректности).
  s.len == 10 and s[4] == '-' and s[7] == '-' and
    s[0..3].allCharsInSet(Digits) and s[5..6].allCharsInSet(Digits) and s[8..9].allCharsInSet(Digits)

proc load(): seq[Habit] =
  ## Читает habits.txt. Повреждённая строка - ошибка с номером строки.
  if not fileExists(DataFile):
    return @[]
  var lineNo = 0
  for line in lines(DataFile):
    inc lineNo
    let s = line.strip()
    if s.len == 0:
      continue
    let parts = s.split('|')
    if parts.len != 2 or parts[0].strip().len == 0:
      fail("habits.txt, line " & $lineNo & ": expected 'name|date,date,...', got: " & s)
    var h = Habit(name: parts[0].strip(), days: initHashSet[string]())
    for d in parts[1].split(','):
      let day = d.strip()
      if day.len == 0:
        continue
      if not isValidDate(day):
        fail("habits.txt, line " & $lineNo & ": bad date '" & day & "'")
      h.days.incl(day)
    result.add(h)

proc save(habits: seq[Habit]) =
  ## Атомарная запись: сначала во временный файл, потом переименование.
  let tmp = DataFile & ".tmp"
  var f = open(tmp, fmWrite)
  for h in habits:
    var days = toSeq(h.days)
    days.sort()
    f.writeLine(h.name & "|" & days.join(","))
  f.close()
  moveFile(tmp, DataFile)

proc findHabit(habits: seq[Habit], name: string): int =
  for i, h in habits:
    if cmpIgnoreCase(h.name, name) == 0:
      return i
  return -1

proc requireHabit(habits: seq[Habit], name: string): int =
  result = findHabit(habits, name)
  if result < 0:
    fail("unknown habit '" & name & "'. Use 'list' to see your habits")

# ---------------------------------------------------------------------------
# Статистика
# ---------------------------------------------------------------------------

proc today(): DateTime = now()

proc dayStr(d: DateTime): string = d.format(DateFormat)

proc currentStreak(h: Habit): int =
  ## Серия подряд, заканчивающаяся сегодня (или вчера, если сегодня ещё не отмечено).
  var d = today()
  if dayStr(d) notin h.days:
    d = d - 1.days
  while dayStr(d) in h.days:
    inc result
    d = d - 1.days

proc maxStreak(h: Habit): int =
  var days = toSeq(h.days)
  days.sort()
  var run = 0
  var prev: DateTime
  for i, s in days:
    let d = parse(s, DateFormat, utc())   # UTC: разница дат не зависит от перехода на летнее время
    if i > 0 and (d - prev).inDays == 1:
      inc run
    else:
      run = 1
    result = max(result, run)
    prev = d

proc grid(h: Habit): (string, int) =
  ## Строка из 30 символов: ■ - выполнено, □ - пропуск (слева - самый старый день).
  var s = ""
  var doneCount = 0
  for back in countdown(GridDays - 1, 0):
    if dayStr(today() - back.days) in h.days:
      s.add("■")
      inc doneCount
    else:
      s.add("□")
  (s, doneCount)

proc printStats(h: Habit) =
  let (g, doneCount) = grid(h)
  echo h.name
  echo "  ", g
  echo "  current streak: ", currentStreak(h), " day(s), best streak: ", maxStreak(h),
       " day(s), last ", GridDays, " days: ", doneCount, "/", GridDays,
       " (", doneCount * 100 div GridDays, "%)"

# ---------------------------------------------------------------------------
# Команды
# ---------------------------------------------------------------------------

proc cmdAdd(habits: var seq[Habit], name: string) =
  if name.len == 0: fail("habit name is empty")
  if '|' in name or ',' in name: fail("habit name must not contain '|' or ','")
  if findHabit(habits, name) >= 0: fail("habit '" & name & "' already exists")
  habits.add(Habit(name: name, days: initHashSet[string]()))
  save(habits)
  echo "Added habit '", name, "'"

proc cmdRemove(habits: var seq[Habit], name: string) =
  let i = requireHabit(habits, name)
  habits.delete(i)
  save(habits)
  echo "Removed habit '", name, "'"

proc cmdDone(habits: var seq[Habit], name: string, date: string) =
  let i = requireHabit(habits, name)
  if not isValidDate(date): fail("bad date '" & date & "', expected YYYY-MM-DD")
  if parse(date, DateFormat) > today(): fail("date " & date & " is in the future")
  if date in habits[i].days:
    echo "'", habits[i].name, "' is already marked for ", date
    return
  habits[i].days.incl(date)
  save(habits)
  echo "Marked '", habits[i].name, "' as done for ", date,
       " (current streak: ", currentStreak(habits[i]), ")"

proc cmdList(habits: seq[Habit]) =
  if habits.len == 0:
    echo "No habits yet. Add one: add <name>"
    return
  let t = dayStr(today())
  echo "Habits (today ", t, "):"
  for h in habits:
    echo "  [", (if t in h.days: "x" else: " "), "] ", h.name

proc cmdStats(habits: seq[Habit], name: string) =
  if habits.len == 0:
    echo "No habits yet."
    return
  echo "Last ", GridDays, " days: ", dayStr(today() - (GridDays - 1).days), " ... ", dayStr(today())
  echo ""
  if name.len > 0:
    printStats(habits[requireHabit(habits, name)])
  else:
    for h in habits:
      printStats(h)
      echo ""

proc cmdExport(habits: seq[Habit], path: string) =
  var f = open(path, fmWrite)
  f.writeLine("habit,date")
  var rows = 0
  for h in habits:
    var days = toSeq(h.days)
    days.sort()
    for d in days:
      f.writeLine("\"" & h.name.replace("\"", "\"\"") & "\"," & d)
      inc rows
  f.close()
  echo "Exported ", rows, " record(s) to ", path

proc help() =
  echo """Commands:
  add <habit>            add a habit
  remove <habit>         remove a habit
  done <habit> [date]    mark as done (today by default), date as YYYY-MM-DD
  list                   show habits and today's marks
  stats [habit]          30-day grid, streaks and completion rate
  export <file.csv>      export the history to CSV
  help                   this help
  quit                   exit (interactive mode)"""

proc execute(args: seq[string]): bool =
  ## Выполняет одну команду. Возвращает false для quit.
  if args.len == 0: return true
  var habits = load()
  let cmd = args[0].toLowerAscii()
  let rest = args[1 .. ^1]
  case cmd
  of "add": cmdAdd(habits, rest.join(" "))
  of "remove": cmdRemove(habits, rest.join(" "))
  of "done":
    # Если последний аргумент похож на дату - это дата, остальное - имя.
    if rest.len >= 2 and looksLikeDate(rest[^1]):
      cmdDone(habits, rest[0 .. ^2].join(" "), rest[^1])
    else:
      cmdDone(habits, rest.join(" "), dayStr(today()))
  of "list": cmdList(habits)
  of "stats": cmdStats(habits, rest.join(" "))
  of "export":
    if rest.len != 1: fail("usage: export <file.csv>")
    cmdExport(habits, rest[0])
  of "help": help()
  of "quit", "exit": return false
  else: fail("unknown command '" & cmd & "'. Type 'help'")
  return true

proc interactive() =
  echo "Habit tracker. Type 'help' for commands, 'quit' to exit."
  while true:
    stdout.write("> ")
    stdout.flushFile()
    var line: string
    if not stdin.readLine(line):
      break
    try:
      if not execute(line.splitWhitespace()):
        break
    except TrackerError as e:
      echo "Error: ", e.msg
    except IOError, OSError:
      echo "Error: ", getCurrentExceptionMsg()

when isMainModule:
  let args = commandLineParams()
  if args.len == 0:
    interactive()
  else:
    try:
      discard execute(args)
    except TrackerError as e:
      echo "Error: ", e.msg
      quit(1)
    except IOError, OSError:
      echo "Error: ", getCurrentExceptionMsg()
      quit(1)

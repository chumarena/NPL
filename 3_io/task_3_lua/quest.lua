-- 3.3 Текстовый квест с сохранением прогресса (Lua).
--
-- Сюжет описан в файле story.lua таблицами Lua - они служат форматом данных.
-- Движок загружает этот файл в изолированном (пустом) окружении: у кода
-- сюжета нет доступа к io, os и другим функциям, он может только вернуть таблицу.
--
-- Перед стартом движок проверяет сюжет: все переходы ведут на существующие
-- сцены, есть хотя бы одна концовка, нет недостижимых сцен.
--
-- Игрок вводит номер варианта. Служебные команды:
--   inv  - инвентарь, save / load - сохранение и загрузка, help, quit.
-- Прогресс хранится в save.txt (текстовый формат key=value).
--
-- Запуск:
--   lua quest.lua [story.lua] [save.txt]

local STORY_FILE = arg[1] or "story.lua"
local SAVE_FILE = arg[2] or "save.txt"

-- ---------------------------------------------------------------------------
-- Загрузка и проверка сюжета
-- ---------------------------------------------------------------------------

local function load_story(path)
  -- "t" - только текстовый код (не байт-код), {} - пустое окружение.
  local chunk, err = loadfile(path, "t", {})
  if not chunk then
    return nil, "cannot load story: " .. err
  end
  local ok, story = pcall(chunk)
  if not ok then
    return nil, "error while running story file: " .. tostring(story)
  end
  if type(story) ~= "table" or type(story.scenes) ~= "table" then
    return nil, "story file must return a table with field 'scenes'"
  end
  return story
end

local function validate_story(story)
  local errors = {}
  local scenes = story.scenes
  if not scenes[story.start] then
    errors[#errors + 1] = "start scene '" .. tostring(story.start) .. "' does not exist"
  end

  local endings = 0
  for id, scene in pairs(scenes) do
    if type(scene.text) ~= "string" then
      errors[#errors + 1] = "scene '" .. id .. "' has no text"
    end
    if scene.ending then
      endings = endings + 1
    elseif type(scene.choices) ~= "table" or #scene.choices == 0 then
      errors[#errors + 1] = "scene '" .. id .. "' is not an ending but has no choices"
    else
      for i, choice in ipairs(scene.choices) do
        if not scenes[choice.go] then
          errors[#errors + 1] = string.format("scene '%s', choice %d leads to missing scene '%s'",
            id, i, tostring(choice.go))
        end
      end
    end
  end
  if endings == 0 then
    errors[#errors + 1] = "the story has no endings"
  end

  -- Достижимость: обход графа сцен в ширину от стартовой сцены.
  if scenes[story.start] then
    local seen, queue = { [story.start] = true }, { story.start }
    local head = 1
    while head <= #queue do
      local scene = scenes[queue[head]]
      head = head + 1
      for _, choice in ipairs(scene.choices or {}) do
        if scenes[choice.go] and not seen[choice.go] then
          seen[choice.go] = true
          queue[#queue + 1] = choice.go
        end
      end
    end
    for id in pairs(scenes) do
      if not seen[id] then
        errors[#errors + 1] = "scene '" .. id .. "' is unreachable from the start"
      end
    end
  end

  local count = 0
  for _ in pairs(scenes) do count = count + 1 end
  return errors, count, endings
end

-- ---------------------------------------------------------------------------
-- Состояние игры и файл сохранения
-- ---------------------------------------------------------------------------

local function new_state(story)
  return { scene = story.start, items = {}, visited = {} }
end

local function list_keys(set)
  local keys = {}
  for k in pairs(set) do keys[#keys + 1] = k end
  table.sort(keys)
  return keys
end

local function save_game(state)
  local f, err = io.open(SAVE_FILE, "w")
  if not f then
    print("Cannot save: " .. err)
    return
  end
  f:write("scene=", state.scene, "\n")
  f:write("items=", table.concat(list_keys(state.items), ","), "\n")
  f:write("visited=", table.concat(list_keys(state.visited), ","), "\n")
  f:close()
  print("Game saved to " .. SAVE_FILE)
end

local function split_list(s)
  local result = {}
  for word in string.gmatch(s, "[^,]+") do
    result[word] = true
  end
  return result
end

-- Возвращает состояние или nil и описание ошибки.
local function load_game(story)
  local f = io.open(SAVE_FILE, "r")
  if not f then
    return nil, "no saved game (" .. SAVE_FILE .. " not found)"
  end
  local fields = {}
  local line_no = 0
  for raw_line in f:lines() do
    line_no = line_no + 1
    local line = raw_line:gsub("\r$", "")
    if line ~= "" then
      local key, value = line:match("^(%w+)=(.*)$")
      if not key then
        f:close()
        return nil, string.format("save file is corrupted (line %d: '%s')", line_no, line)
      end
      fields[key] = value
    end
  end
  f:close()
  if not fields.scene or not story.scenes[fields.scene] then
    return nil, "save file is corrupted (unknown or missing scene)"
  end
  return {
    scene = fields.scene,
    items = split_list(fields.items or ""),
    visited = split_list(fields.visited or ""),
  }
end

-- ---------------------------------------------------------------------------
-- Игровой цикл
-- ---------------------------------------------------------------------------

local function read_line(prompt)
  io.write(prompt)
  io.flush()
  local line = io.read("l")
  if line == nil then return nil end
  return (line:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Вариант доступен, если у игрока есть нужный предмет (need)
-- и нет предмета, который этот вариант скрывает (hide_if).
local function available_choices(scene, state)
  local result = {}
  for _, choice in ipairs(scene.choices or {}) do
    local need_ok = not choice.need or state.items[choice.need]
    local hide = choice.hide_if and state.items[choice.hide_if]
    if need_ok and not hide then
      result[#result + 1] = choice
    end
  end
  return result
end

local function enter_scene(story, state)
  local scene = story.scenes[state.scene]
  print()
  print(scene.text)
  -- Предметы выдаются только при первом посещении сцены.
  if not state.visited[state.scene] and scene.give then
    for _, item in ipairs(scene.give) do
      state.items[item] = true
      print("  [+] You got: " .. item)
    end
  end
  state.visited[state.scene] = true
end

local function show_help()
  print("Type the number of a choice. Commands: inv, save, load, help, quit")
end

local function play(story, state)
  enter_scene(story, state)
  while true do
    local scene = story.scenes[state.scene]
    if scene.ending then
      local visited = #list_keys(state.visited)
      print()
      print("*** THE END: " .. (scene.title or state.scene) .. " ***")
      print(string.format("Scenes visited: %d, items collected: %d", visited, #list_keys(state.items)))
      os.remove(SAVE_FILE)  -- игра окончена, сохранение больше не нужно
      return
    end

    local choices = available_choices(scene, state)
    print()
    for i, choice in ipairs(choices) do
      print(string.format("  %d. %s", i, choice.text))
    end
    local input = read_line("> ")
    if input == nil or input == "quit" then
      print("Bye! (use 'save' before quitting to keep your progress)")
      return
    elseif input == "inv" then
      local items = list_keys(state.items)
      print("Inventory: " .. (#items > 0 and table.concat(items, ", ") or "empty"))
    elseif input == "save" then
      save_game(state)
    elseif input == "load" then
      local loaded, err = load_game(story)
      if loaded then
        for k, v in pairs(loaded) do state[k] = v end
        print("Game loaded.")
        print(story.scenes[state.scene].text)
      else
        print(err)
      end
    elseif input == "help" then
      show_help()
    else
      local n = tonumber(input)
      if n and choices[n] then
        state.scene = choices[n].go
        enter_scene(story, state)
      else
        print("Please enter a number from 1 to " .. #choices .. " or a command (help).")
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- main
-- ---------------------------------------------------------------------------

local story, err = load_story(STORY_FILE)
if not story then
  print("Error: " .. err)
  os.exit(1)
end

local errors, scene_count, endings = validate_story(story)
if #errors > 0 then
  print("The story has errors:")
  for _, e in ipairs(errors) do print("  - " .. e) end
  os.exit(1)
end

print("=== " .. (story.title or "Text quest") .. " ===")
print(string.format("(story check passed: %d scenes, %d endings)", scene_count, endings))
show_help()

local state = new_state(story)
local saved, load_err = load_game(story)
if saved then
  local answer = read_line("A saved game was found. Continue it? (y/n) ")
  if answer and answer:lower():sub(1, 1) == "y" then
    state = saved
    print("Continuing the saved game.")
    -- Сцену показываем снова, но предметы повторно не выдаются: она уже в visited.
  end
else
  -- Файл есть, но повреждён - сообщаем и начинаем заново.
  local f = io.open(SAVE_FILE, "r")
  if f then
    f:close()
    print("Warning: " .. load_err .. ". Starting a new game.")
  end
end

play(story, state)

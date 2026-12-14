// 5.2 Конвертер JSON -> TOML (F#).
//
// JSON читается через System.Text.Json (JsonDocument) из стандартной
// библиотеки .NET, затем переводится в собственное представление на
// размеченных объединениях (discriminated unions). Дальше всё делается
// сопоставлением с образцом.
//
// Правила преобразования (TOML 1.0):
//   простые значения          -> ключ = значение (выводятся до вложенных таблиц)
//   вложенные объекты         -> таблицы [a.b.c]
//   массивы объектов          -> массивы таблиц [[a.items]]
//   массивы простых значений  -> встроенные массивы [1, 2, 3]
//   строки вида 2026-11-23T10:00:00Z -> значения даты и времени TOML (флаг --dates)
// В TOML нет null: --null=skip (по умолчанию, ключ пропускается) или --null=error.
//
// Запуск:
//   dotnet fsi json2toml.fsx input.json [-o output.toml] [--dates] [--null=skip|error]

open System
open System.IO
open System.Text
open System.Text.Json
open System.Text.RegularExpressions

// ---------------------------------------------------------------------------
// Представление JSON
// ---------------------------------------------------------------------------

type JValue =
    | JNull
    | JBool of bool
    | JNumber of string            // исходная запись числа: целое остаётся целым
    | JString of string
    | JArray of JValue list
    | JObject of (string * JValue) list   // порядок ключей сохраняется

let rec ofElement (e: JsonElement) : JValue =
    match e.ValueKind with
    | JsonValueKind.Null -> JNull
    | JsonValueKind.True -> JBool true
    | JsonValueKind.False -> JBool false
    | JsonValueKind.Number -> JNumber(e.GetRawText())
    | JsonValueKind.String -> JString(e.GetString())
    | JsonValueKind.Array -> JArray [ for x in e.EnumerateArray() -> ofElement x ]
    | JsonValueKind.Object -> JObject [ for p in e.EnumerateObject() -> p.Name, ofElement p.Value ]
    | k -> failwithf "unsupported JSON value kind %A" k

// ---------------------------------------------------------------------------
// Настройки и ошибки
// ---------------------------------------------------------------------------

type NullMode =
    | Skip
    | Fail

type Options = { Dates: bool; Nulls: NullMode }

exception ConvertError of path: string * message: string

let warnings = ResizeArray<string>()

let childPath (path: string) (key: string) = if path = "" then key else path + "." + key

// ---------------------------------------------------------------------------
// Запись значений TOML
// ---------------------------------------------------------------------------

let bareKey = Regex(@"^[A-Za-z0-9_-]+$")

/// Ключ без кавычек, если можно; иначе - в кавычках с экранированием.
let rec tomlKey (k: string) =
    if bareKey.IsMatch k then k else "\"" + escapeBasic k + "\""

/// Экранирование для обычной строки TOML "...".
and escapeBasic (s: string) =
    let sb = StringBuilder()
    for c in s do
        match c with
        | '"' -> sb.Append("\\\"") |> ignore
        | '\\' -> sb.Append("\\\\") |> ignore
        | '\n' -> sb.Append("\\n") |> ignore
        | '\r' -> sb.Append("\\r") |> ignore
        | '\t' -> sb.Append("\\t") |> ignore
        | '\b' -> sb.Append("\\b") |> ignore
        | '\f' -> sb.Append("\\f") |> ignore
        | c when Char.IsControl c -> sb.AppendFormat("\\u{0:X4}", int c) |> ignore
        | c -> sb.Append(c) |> ignore
    sb.ToString()

let dateTime =
    Regex(@"^\d{4}-\d{2}-\d{2}([Tt ]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})?)?\z")

let tomlString (opts: Options) (s: string) =
    if opts.Dates && dateTime.IsMatch s &&
       (DateTimeOffset.TryParse(s, Globalization.CultureInfo.InvariantCulture, Globalization.DateTimeStyles.None) |> fst) then
        s                                   // дата/время TOML пишется без кавычек
    elif s.Contains "\n" then
        // Многострочная строка: перевод строки сразу после """ игнорируется TOML.
        let body = s.Split('\n') |> Array.map escapeBasic |> String.concat "\n"
        "\"\"\"\n" + body + "\"\"\""
    else
        "\"" + escapeBasic s + "\""

let tomlNumber (path: string) (raw: string) =
    // Целое должно помещаться в 64 бита, иначе записываем как число с плавающей точкой.
    if Regex.IsMatch(raw, @"^-?\d+$") then
        match Int64.TryParse raw with
        | true, _ -> raw
        | _ ->
            warnings.Add(sprintf "%s: integer %s does not fit into 64 bits, written as float" path raw)
            raw + ".0"
    else
        raw

let isTable v = match v with JObject _ -> true | _ -> false

let isTableArray v =
    match v with
    | JArray items -> not items.IsEmpty && List.forall isTable items
    | _ -> false

/// Значение во встроенной (inline) форме: для простых значений и массивов.
let rec inlineValue (opts: Options) (path: string) (v: JValue) : string option =
    match v with
    | JNull ->
        match opts.Nulls with
        | Fail -> raise (ConvertError(path, "null has no TOML equivalent (use --null=skip to drop it)"))
        | Skip ->
            warnings.Add(sprintf "%s: null skipped" path)
            None
    | JBool b -> Some(if b then "true" else "false")
    | JNumber raw -> Some(tomlNumber path raw)
    | JString s -> Some(tomlString opts s)
    | JArray items ->
        let parts =
            items
            |> List.mapi (fun i x -> inlineValue opts (sprintf "%s[%d]" path i) x)
            |> List.choose id
        Some("[" + String.Join(", ", parts) + "]")
    | JObject kv ->
        // Встроенная таблица { a = 1, b = "x" } - для объектов внутри обычных массивов.
        let parts =
            kv
            |> List.choose (fun (k, x) ->
                inlineValue opts (childPath path k) x |> Option.map (fun s -> tomlKey k + " = " + s))
        Some("{ " + String.Join(", ", parts) + " }")

/// Вывод таблицы: сначала простые пары ключ = значение, затем вложенные
/// таблицы и массивы таблиц (рекурсия по дереву).
let rec writeTable (opts: Options) (out: StringBuilder) (header: string list) (path: string) (kv: (string * JValue) list) =
    let simple, nested = kv |> List.partition (fun (_, v) -> not (isTable v) && not (isTableArray v))
    for (k, v) in simple do
        match inlineValue opts (childPath path k) v with
        | Some s -> out.AppendLine(tomlKey k + " = " + s) |> ignore
        | None -> ()
    for (k, v) in nested do
        let h = header @ [ tomlKey k ]
        let name = String.Join(".", h)
        match v with
        | JObject inner ->
            out.AppendLine().AppendLine("[" + name + "]") |> ignore
            writeTable opts out h (childPath path k) inner
        | JArray items ->
            items
            |> List.iteri (fun i item ->
                match item with
                | JObject inner ->
                    out.AppendLine().AppendLine("[[" + name + "]]") |> ignore
                    writeTable opts out h (sprintf "%s[%d]" (childPath path k) i) inner
                | _ -> ())
        | _ -> ()

let convert (opts: Options) (root: JValue) =
    match root with
    | JObject kv ->
        let sb = StringBuilder()
        writeTable opts sb [] "" kv
        sb.ToString().TrimStart('\r', '\n')
    | _ -> raise (ConvertError("(root)", "the root of the document must be an object - TOML has no top-level arrays or values"))

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

let usage () =
    eprintfn "Usage: dotnet fsi json2toml.fsx <input.json> [-o output.toml] [--dates] [--null=skip|error]"
    exit 2

let main (args: string list) =
    let rec parse args (input, output, opts) =
        match args with
        | [] -> (input, output, opts)
        | "-o" :: o :: rest -> parse rest (input, Some o, opts)
        | "--dates" :: rest -> parse rest (input, output, { opts with Dates = true })
        | "--null=skip" :: rest -> parse rest (input, output, { opts with Nulls = Skip })
        | "--null=error" :: rest -> parse rest (input, output, { opts with Nulls = Fail })
        | x :: rest when not (x.StartsWith "-") && Option.isNone input -> parse rest (Some x, output, opts)
        | _ -> usage ()
    let input, output, opts = parse args (None, None, { Dates = false; Nulls = Skip })
    let input = match input with Some i -> i | None -> usage ()

    try
        use doc = JsonDocument.Parse(File.ReadAllText input)
        let toml = convert opts (ofElement doc.RootElement)
        for w in warnings do eprintfn "warning: %s" w
        match output with
        | Some o ->
            File.WriteAllText(o, toml, UTF8Encoding(false))
            printfn "Written %s (%d lines)" o (toml.Split('\n').Length - 1)
        | None -> printf "%s" toml
        0
    with
    | :? FileNotFoundException -> eprintfn "Error: file not found: %s" input; 1
    | :? JsonException as e -> eprintfn "JSON error: %s" e.Message; 1
    | ConvertError(path, msg) -> eprintfn "Error at %s: %s" path msg; 1

// В fsi первый аргумент - имя скрипта.
exit (main (fsi.CommandLineArgs |> Array.toList |> List.tail))

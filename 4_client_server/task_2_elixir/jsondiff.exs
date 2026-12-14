# 4.2 Сервер сравнения JSON-документов (Elixir).
#
# Клиент отправляет на сервер два JSON-документа, сервер возвращает список
# различий. Каждое различие описывается путём в формате JSON Pointer
# (например /users/2/email) и типом: added, removed, changed, type_changed.
#
# Протокол (поверх TCP):
#   запрос:  строка "DIFF <длина1> <длина2> [ignore_order] [ignore=ключ1,ключ2]\n",
#            затем ровно длина1 байт первого документа и длина2 байт второго;
#   ответ:   строка "OK <длина>\n" или "ERR <длина>\n", затем JSON указанной длины.
# После ответа соединение остаётся открытым для следующего запроса.
#
# Каждого клиента обслуживает отдельный процесс под супервизором
# (Task.Supervisor): если обработчик упадёт, остальные клиенты не пострадают.
# JSON разбирается встроенным модулем JSON (Elixir 1.18+).
#
# Запуск:
#   elixir jsondiff.exs server 9100
#   elixir jsondiff.exs diff a.json b.json [--ignore-order] [--ignore key1,key2] [--host 127.0.0.1] [--port 9100]

defmodule JsonDiff do
  @moduledoc "Рекурсивное сравнение двух JSON-значений."

  @doc """
  Возвращает список различий. Опции:
    :ignore_order - сравнивать массивы как мультимножества (порядок не важен);
    :ignore       - множество ключей, которые пропускаются на любом уровне.
  """
  def diff(a, b, opts) do
    a = strip(a, opts.ignore)
    b = strip(b, opts.ignore)
    compare(a, b, "", opts) |> Enum.reverse()
  end

  # Удаляет игнорируемые ключи на всех уровнях вложенности.
  defp strip(v, ignore) when is_map(v),
    do: for({k, x} <- v, not MapSet.member?(ignore, k), into: %{}, do: {k, strip(x, ignore)})

  defp strip(v, ignore) when is_list(v), do: Enum.map(v, &strip(&1, ignore))
  defp strip(v, _), do: v

  # Равные значения (1 и 1.0 тоже считаются равными) - различий нет.
  defp compare(a, b, _path, _opts) when a == b, do: []

  defp compare(a, b, path, opts) when is_map(a) and is_map(b) do
    keys = (Map.keys(a) ++ Map.keys(b)) |> Enum.uniq() |> Enum.sort()

    Enum.reduce(keys, [], fn key, acc ->
      p = path <> "/" <> escape(key)

      case {Map.fetch(a, key), Map.fetch(b, key)} do
        {{:ok, x}, :error} -> [%{"op" => "removed", "path" => p, "old" => x} | acc]
        {:error, {:ok, y}} -> [%{"op" => "added", "path" => p, "new" => y} | acc]
        {{:ok, x}, {:ok, y}} -> compare(x, y, p, opts) ++ acc
      end
    end)
  end

  defp compare(a, b, path, %{ignore_order: true} = opts) when is_list(a) and is_list(b) do
    # Мультимножества: ищем для каждого элемента a равный элемент в b.
    {unmatched_b, removed} =
      a
      |> Enum.with_index()
      |> Enum.reduce({Enum.with_index(b), []}, fn {x, i}, {rest, acc} ->
        case Enum.find_index(rest, fn {y, _} -> compare(x, y, "", opts) == [] end) do
          nil -> {rest, [%{"op" => "removed", "path" => "#{path}/#{i}", "old" => x} | acc]}
          idx -> {List.delete_at(rest, idx), acc}
        end
      end)

    added = for {y, j} <- unmatched_b, do: %{"op" => "added", "path" => "#{path}/#{j}", "new" => y}
    Enum.reverse(added) ++ removed
  end

  defp compare(a, b, path, opts) when is_list(a) and is_list(b) do
    # Поэлементно по индексам; лишние элементы - added/removed.
    common = min(length(a), length(b))

    pairs =
      Enum.zip(Enum.take(a, common), Enum.take(b, common))
      |> Enum.with_index()
      |> Enum.reduce([], fn {{x, y}, i}, acc -> compare(x, y, "#{path}/#{i}", opts) ++ acc end)

    extra_a =
      for {x, i} <- Enum.with_index(a), i >= common, do: %{"op" => "removed", "path" => "#{path}/#{i}", "old" => x}

    extra_b =
      for {y, i} <- Enum.with_index(b), i >= common, do: %{"op" => "added", "path" => "#{path}/#{i}", "new" => y}

    Enum.reverse(extra_b) ++ Enum.reverse(extra_a) ++ pairs
  end

  defp compare(a, b, path, _opts) do
    if type_of(a) == type_of(b) do
      [%{"op" => "changed", "path" => path_or_root(path), "old" => a, "new" => b}]
    else
      [
        %{"op" => "type_changed", "path" => path_or_root(path), "old" => a, "new" => b,
          "old_type" => type_of(a), "new_type" => type_of(b)}
      ]
    end
  end

  defp path_or_root(""), do: ""
  defp path_or_root(p), do: p

  def type_of(v) when is_map(v), do: "object"
  def type_of(v) when is_list(v), do: "array"
  def type_of(v) when is_binary(v), do: "string"
  def type_of(v) when is_number(v), do: "number"
  def type_of(v) when is_boolean(v), do: "boolean"
  def type_of(nil), do: "null"

  # JSON Pointer (RFC 6901): "~" -> "~0", "/" -> "~1".
  defp escape(key), do: key |> String.replace("~", "~0") |> String.replace("/", "~1")
end

defmodule JsonDiff.Server do
  @moduledoc "TCP-сервер: процесс-акцептор и по процессу на клиента."

  def start(port) do
    {:ok, _} = Task.Supervisor.start_link(name: JsonDiff.TaskSup)
    {:ok, listen} =
      :gen_tcp.listen(port, [:binary, packet: :line, active: false, reuseaddr: true])

    IO.puts("JSON diff server listening on port #{port}")
    accept_loop(listen)
  end

  defp accept_loop(listen) do
    {:ok, socket} = :gen_tcp.accept(listen)
    {:ok, {ip, port}} = :inet.peername(socket)
    {:ok, pid} = Task.Supervisor.start_child(JsonDiff.TaskSup, fn -> serve(socket) end)
    # Сокет передаётся процессу-обработчику.
    :ok = :gen_tcp.controlling_process(socket, pid)
    IO.puts("Client #{:inet.ntoa(ip)}:#{port} connected (handler #{inspect(pid)})")
    accept_loop(listen)
  end

  defp serve(socket) do
    :inet.setopts(socket, packet: :line)

    case :gen_tcp.recv(socket, 0) do
      {:ok, header} ->
        handle_request(socket, String.trim(header))
        serve(socket)

      {:error, _closed} ->
        :gen_tcp.close(socket)
    end
  end

  defp handle_request(socket, header) do
    case String.split(header) do
      ["DIFF", l1, l2 | flags] ->
        with {len1, ""} <- Integer.parse(l1),
             {len2, ""} <- Integer.parse(l2),
             true <- len1 > 0 and len2 > 0 do
          # Тела документов читаем в "сыром" режиме ровно нужной длины.
          :inet.setopts(socket, packet: :raw)
          {:ok, doc1} = :gen_tcp.recv(socket, len1)
          {:ok, doc2} = :gen_tcp.recv(socket, len2)
          respond(socket, process(doc1, doc2, parse_flags(flags)))
        else
          _ -> respond(socket, {:error, %{"error" => "bad lengths in header: #{header}"}})
        end

      _ ->
        respond(socket, {:error, %{"error" => "expected: DIFF <len1> <len2> [flags]"}})
    end
  end

  defp parse_flags(flags) do
    Enum.reduce(flags, %{ignore_order: false, ignore: MapSet.new()}, fn
      "ignore_order", acc -> %{acc | ignore_order: true}
      "ignore=" <> keys, acc -> %{acc | ignore: MapSet.new(String.split(keys, ",", trim: true))}
      _, acc -> acc
    end)
  end

  defp process(doc1, doc2, opts) do
    with {:ok, a} <- decode(doc1, "first"),
         {:ok, b} <- decode(doc2, "second") do
      diffs = JsonDiff.diff(a, b, opts)
      {:ok, %{"equal" => diffs == [], "count" => length(diffs), "differences" => diffs}}
    end
  end

  # Ошибка разбора JSON -> сообщение со строкой и столбцом.
  defp decode(text, which) do
    case JSON.decode(text) do
      {:ok, value} ->
        {:ok, value}

      {:error, reason} ->
        {offset, what} =
          case reason do
            {:unexpected_end, off} -> {off, "unexpected end of input"}
            {:invalid_byte, off, byte} -> {off, "invalid character #{inspect(<<byte>>)}"}
            {:unexpected_sequence, off, seq} -> {off, "unexpected sequence #{inspect(seq)}"}
            other -> {0, inspect(other)}
          end

        {line, col} = line_col(text, offset)
        {:error, %{"error" => "#{which} document: #{what} at line #{line}, column #{col}"}}
    end
  end

  defp line_col(text, offset) do
    before = binary_part(text, 0, min(offset, byte_size(text)))
    lines = String.split(before, "\n")
    {length(lines), String.length(List.last(lines)) + 1}
  end

  defp respond(socket, {status, body}) do
    json = JSON.encode!(body)
    tag = if status == :ok, do: "OK", else: "ERR"
    :gen_tcp.send(socket, "#{tag} #{byte_size(json)}\n" <> json)
  end
end

defmodule JsonDiff.Client do
  @moduledoc "Консольный клиент: отправляет два файла и печатает различия."

  def run(file1, file2, opts) do
    doc1 = read!(file1)
    doc2 = read!(file2)

    flags =
      (if opts.ignore_order, do: ["ignore_order"], else: []) ++
        (if opts.ignore != [], do: ["ignore=" <> Enum.join(opts.ignore, ",")], else: [])

    case :gen_tcp.connect(String.to_charlist(opts.host), opts.port, [:binary, packet: :line, active: false]) do
      {:ok, socket} ->
        header = Enum.join(["DIFF", byte_size(doc1), byte_size(doc2) | flags], " ")
        :ok = :gen_tcp.send(socket, header <> "\n" <> doc1 <> doc2)
        {:ok, resp_header} = :gen_tcp.recv(socket, 0)
        [status, len] = String.split(String.trim(resp_header))
        :inet.setopts(socket, packet: :raw)
        {:ok, body} = :gen_tcp.recv(socket, String.to_integer(len))
        :gen_tcp.close(socket)
        print(status, JSON.decode!(body), file1, file2)

      {:error, reason} ->
        IO.puts("Cannot connect to #{opts.host}:#{opts.port}: #{inspect(reason)}")
        System.halt(2)
    end
  end

  defp read!(path) do
    case File.read(path) do
      {:ok, data} -> data
      {:error, reason} -> IO.puts("Cannot read #{path}: #{:file.format_error(reason)}"); System.halt(2)
    end
  end

  defp print("ERR", %{"error" => msg}, _, _) do
    IO.puts("Server error: #{msg}")
    System.halt(2)
  end

  defp print("OK", %{"equal" => true}, f1, f2) do
    IO.puts("#{f1} and #{f2} are equal")
  end

  defp print("OK", %{"differences" => diffs, "count" => n}, f1, f2) do
    IO.puts("--- #{f1}\n+++ #{f2}\n")

    for d <- diffs do
      path = if d["path"] == "", do: "(root)", else: d["path"]

      case d["op"] do
        "added" -> IO.puts("+ #{path}: #{show(d["new"])}")
        "removed" -> IO.puts("- #{path}: #{show(d["old"])}")
        "changed" -> IO.puts("~ #{path}: #{show(d["old"])} -> #{show(d["new"])}")
        "type_changed" ->
          IO.puts("! #{path}: #{d["old_type"]} -> #{d["new_type"]} (#{show(d["old"])} -> #{show(d["new"])})")
      end
    end

    IO.puts("\n#{n} difference(s)")
    System.halt(1)
  end

  defp show(v) do
    s = JSON.encode!(v)
    if String.length(s) > 60, do: String.slice(s, 0, 57) <> "...", else: s
  end
end

# ---------------------------------------------------------------------------
# Разбор аргументов командной строки
# ---------------------------------------------------------------------------

defmodule JsonDiff.CLI do
  def main(["server" | rest]) do
    port = case rest do
      [p | _] -> String.to_integer(p)
      [] -> 9100
    end
    JsonDiff.Server.start(port)
  end

  def main(["diff", f1, f2 | rest]) do
    opts = parse(rest, %{ignore_order: false, ignore: [], host: "127.0.0.1", port: 9100})
    JsonDiff.Client.run(f1, f2, opts)
  end

  def main(_) do
    IO.puts("""
    Usage:
      elixir jsondiff.exs server [port]
      elixir jsondiff.exs diff <a.json> <b.json> [--ignore-order] [--ignore key1,key2] [--host H] [--port P]
    """)
    System.halt(2)
  end

  defp parse([], opts), do: opts
  defp parse(["--ignore-order" | t], opts), do: parse(t, %{opts | ignore_order: true})
  defp parse(["--ignore", keys | t], opts), do: parse(t, %{opts | ignore: opts.ignore ++ String.split(keys, ",", trim: true)})
  defp parse(["--host", h | t], opts), do: parse(t, %{opts | host: h})
  defp parse(["--port", p | t], opts), do: parse(t, %{opts | port: String.to_integer(p)})
  defp parse([other | _], _), do: (IO.puts("Unknown option #{other}"); System.halt(2))
end

JsonDiff.CLI.main(System.argv())

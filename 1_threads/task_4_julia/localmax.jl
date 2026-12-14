# 1.4 Параллельный поиск локальных максимумов матрицы (Julia).
#
# Элемент A[i, j] - строгий локальный максимум, если он больше всех соседей
# в 8-окрестности (на границе учитываются только существующие соседи).
# У матрицы 1x1 у единственного элемента соседей нет, он считается максимумом.
#
# Строки матрицы делятся на полосы по числу задач. Каждая задача
# (Threads.@spawn) читает свою полосу и соседние строки (только чтение)
# и складывает найденные максимумы в собственный локальный вектор.
# После fetch всех задач векторы объединяются - общей изменяемой
# структуры нет, блокировки не нужны.
#
# Запуск (число потоков задаётся ключом -t):
#   julia -t 8 localmax.jl gen <M> <N> <холмов> <seed> [шум] [out.csv]
#   julia -t 8 localmax.jl file <matrix.csv> [out.csv]

using Random
using Printf

# ---------------------------------------------------------------------------
# Входные данные
# ---------------------------------------------------------------------------

"Сумма гауссовых холмов со случайными центрами, высотами и ширинами плюс шум."
function generate(m::Int, n::Int, hills::Int, seed::Int, noise::Float64)
    rng = MersenneTwister(seed)
    A = zeros(Float64, m, n)
    for _ in 1:hills
        ci, cj = rand(rng) * m, rand(rng) * n
        height = 1.0 + 9.0 * rand(rng)
        sigma = (0.02 + 0.08 * rand(rng)) * min(m, n)
        for j in 1:n, i in 1:m
            A[i, j] += height * exp(-((i - ci)^2 + (j - cj)^2) / (2 * sigma^2))
        end
    end
    if noise > 0
        A .+= noise .* randn(rng, m, n)
    end
    return A
end

"Чтение матрицы из CSV: числа через запятую, все строки одинаковой длины."
function read_csv(path::String)
    rows = Vector{Vector{Float64}}()
    for (no, line) in enumerate(eachline(path))
        s = strip(line)
        isempty(s) && continue
        values = Float64[]
        for cell in split(s, ',')
            v = tryparse(Float64, strip(cell))
            v === nothing && error("line $no: '$(strip(cell))' is not a number")
            push!(values, v)
        end
        if !isempty(rows) && length(values) != length(rows[1])
            error("line $no has $(length(values)) values, expected $(length(rows[1]))")
        end
        push!(rows, values)
    end
    isempty(rows) && error("file $path is empty")
    return permutedims(reduce(hcat, rows))   # строки файла -> строки матрицы
end

# ---------------------------------------------------------------------------
# Поиск максимумов
# ---------------------------------------------------------------------------

"Строгий локальный максимум: больше всех существующих соседей."
@inline function is_local_max(A::Matrix{Float64}, i::Int, j::Int)
    m, n = size(A)
    v = A[i, j]
    for di in -1:1, dj in -1:1
        (di == 0 && dj == 0) && continue
        ii, jj = i + di, j + dj
        if 1 <= ii <= m && 1 <= jj <= n && A[ii, jj] >= v
            return false
        end
    end
    return true
end

"Поиск максимумов в строках rows (одна полоса)."
function find_in_rows(A::Matrix{Float64}, rows::UnitRange{Int})
    found = Tuple{Int,Int,Float64}[]          # локальный вектор задачи
    n = size(A, 2)
    for i in rows, j in 1:n
        if is_local_max(A, i, j)
            push!(found, (i, j, A[i, j]))
        end
    end
    return found
end

"Последовательная версия - эталон для проверки."
find_sequential(A) = find_in_rows(A, 1:size(A, 1))

"Параллельная версия: строки делятся на `tasks` полос."
function find_parallel(A::Matrix{Float64}, tasks::Int)
    m = size(A, 1)
    tasks = min(tasks, m)
    bounds = [div((k - 1) * m, tasks) + 1 : div(k * m, tasks) for k in 1:tasks]
    handles = [Threads.@spawn find_in_rows(A, r) for r in bounds]
    return reduce(vcat, fetch.(handles))      # объединение после завершения всех задач
end

# ---------------------------------------------------------------------------
# Вывод
# ---------------------------------------------------------------------------

function print_map(A, maxima)
    marks = Set((i, j) for (i, j, _) in maxima)
    lo, hi = extrema(A)
    shades = " .:-=+#%@"
    println("Map ('*' - local maximum):")
    for i in 1:size(A, 1)
        line = IOBuffer()
        for j in 1:size(A, 2)
            if (i, j) in marks
                print(line, '*')
            else
                level = hi > lo ? (A[i, j] - lo) / (hi - lo) : 0.0
                print(line, shades[1 + floor(Int, level * (length(shades) - 1))])
            end
        end
        println(String(take!(line)))
    end
    println()
end

function write_csv(path, maxima)
    open(path, "w") do io
        println(io, "row,col,value")
        for (i, j, v) in maxima
            @printf(io, "%d,%d,%.6f\n", i, j, v)
        end
    end
end

function main(args)
    if !isempty(args) && first(args) == "--benchmark"
        input = args[2:end]
        println("threads  time, ms    speedup  check")
        baseline = 0.0
        for nt in (1, 2, 4, 8)
            cmd = `$(Base.julia_cmd()) --startup-file=no -t $nt $(@__FILE__) --measure $input`
            seconds = parse(Float64, strip(read(cmd, String)))
            nt == 1 && (baseline = seconds)
            @printf("%-8d %-11.5f %-8.2f OK\n", nt, seconds * 1000, baseline / max(seconds, eps()))
        end
        return
    end
    measure = !isempty(args) && first(args) == "--measure"
    measure && (args = args[2:end])
    if length(args) >= 5 && args[1] == "gen"
        m, n, hills, seed = parse.(Int, args[2:5])
        noise = length(args) >= 6 ? parse(Float64, args[6]) : 0.0
        out = length(args) >= 7 ? args[7] : "maxima.csv"
        A = generate(m, n, hills, seed, noise)
    elseif length(args) >= 2 && args[1] == "file"
        A = read_csv(args[2])
        out = length(args) >= 3 ? args[3] : "maxima.csv"
    else
        println("Usage:")
        println("  julia -t 8 localmax.jl gen <M> <N> <hills> <seed> [noise] [out.csv]")
        println("  julia -t 8 localmax.jl file <matrix.csv> [out.csv]")
        exit(1)
    end

    m, n = size(A)
    reference = find_sequential(A)
    if measure
        nt = Threads.nthreads()
        sort(find_parallel(A, nt)) == sort(reference) || error("Parallel mismatch")
        best = Inf
        for _ in 1:3
            best = min(best, @elapsed find_parallel(A, nt))
        end
        println(best)
        return
    end
    println("Matrix: $(m)x$(n), Julia threads: $(Threads.nthreads())")
    find_parallel(A, 2)                        # прогрев: компиляция JIT не попадает в замер

    @printf("\n%-8s %-12s %-9s %s\n", "tasks", "time, ms", "speedup", "check")
    base = 0.0
    task_counts = (1, 2, 4, 8)
    for tasks in task_counts
        result = find_parallel(A, tasks)
        best = Inf
        for _ in 1:3                           # лучший из трёх запусков
            t = @elapsed find_parallel(A, tasks)
            best = min(best, t)
        end
        tasks == 1 && (base = best)
        ok = sort(result) == sort(reference)
        @printf("%-8d %-12.2f %-9.2f %s\n", tasks, best * 1000, base / best, ok ? "OK" : "MISMATCH")
        ok || error("Parallel mismatch")
    end
    Threads.nthreads() < 8 && println("(only $(Threads.nthreads()) thread(s) available: start julia with -t 8)")

    maxima = sort(find_parallel(A, Threads.nthreads()), by = x -> -x[3])
    println("\nLocal maxima found: $(length(maxima))")
    for (k, (i, j, v)) in enumerate(maxima)
        @printf("%3d. A[%d, %d] = %.4f\n", k, i, j, v)
    end
    # Полный список дублируется в CSV.
    println()

    m <= 40 && n <= 40 && print_map(A, maxima)
    write_csv(out, maxima)
    println("Maxima written to $out")
end

try
    main(ARGS)
catch e
    e isa ErrorException || rethrow()
    println(stderr, "Error: ", e.msg)
    exit(1)
end

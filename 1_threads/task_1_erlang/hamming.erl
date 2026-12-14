%#!/usr/bin/env escript
%% -*- erlang -*-
%%
%% 1.1 Параллельное вычисление матрицы расстояний Хэмминга (Erlang).
%%
%% Расстояние Хэмминга между двумя строками одинаковой длины - число позиций,
%% в которых символы различаются. Матрица N x N симметрична и на диагонали
%% нули, поэтому считается только верхний треугольник (i < j).
%%
%% Распараллеливание: строки верхнего треугольника делятся на P групп
%% примерно равной трудоёмкости (в строке i ровно N-i элементов).
%% Каждую группу считает отдельный процесс Erlang и присылает результат
%% координатору сообщением. Процессы BEAM выполняются планировщиками -
%% потоками ОС (их число печатается при запуске и задаётся флагом +S).
%%
%% Запуск:
%%   escript hamming.erl file strings.txt [distances.csv] [maxP]
%%   escript hamming.erl gen N L A SEED [distances.csv] [maxP]
%%     N - число строк, L - длина строки, A - размер алфавита (2..26)
%%     maxP - наибольшее число процессов-исполнителей (по умолчанию 8);
%%            замер делается для P = 1, 2, 4, ... до maxP.

-module(hamming).
-mode(compile).
-export([main/1]).

main(["file", InFile | Rest]) ->
    Strings = read_strings(InFile),
    run(Strings, Rest);
main(["gen", N, L, A, Seed | Rest]) ->
    Strings = generate(to_int(N), to_int(L), to_int(A), to_int(Seed)),
    run(Strings, Rest);
main(_) ->
    usage().

usage() ->
    io:format("Usage:~n"
              "  escript hamming.erl file <strings.txt> [distances.csv] [maxP]~n"
              "  escript hamming.erl gen <N> <L> <alphabet 2..26> <seed> [distances.csv] [maxP]~n"),
    halt(1).

to_int(S) ->
    try list_to_integer(S)
    catch error:badarg -> fail("not an integer: ~s", [S])
    end.

fail(Fmt, Args) ->
    io:format("Error: " ++ Fmt ++ "~n", Args),
    halt(1).

%% ---------------------------------------------------------------------------
%% Входные данные
%% ---------------------------------------------------------------------------

%% Читает строки из файла. Пустые строки пропускаются, но номер строки
%% в сообщении об ошибке - настоящий номер строки в файле.
read_strings(File) ->
    Bin = case file:read_file(File) of
              {ok, B} -> B;
              {error, Reason} -> fail("cannot read ~s: ~p", [File, Reason])
          end,
    Data = case Bin of <<239,187,191,Rest/binary>> -> Rest; _ -> Bin end,
    Lines = binary:split(Data, [<<"\r\n">>, <<"\n">>], [global]),
    Numbered = lists:zip(lists:seq(1, length(Lines)), Lines),
    NonEmpty = [{No,L} || {No,L} <- Numbered, L =/= <<>>],
    Length = fun(S, No) ->
        case unicode:characters_to_list(S) of
            Chars when is_list(Chars) -> length(Chars);
            _ -> fail("invalid UTF-8 at line ~b", [No])
        end
    end,
    case NonEmpty of
        [] -> fail("file ~s contains no strings", [File]);
        [{FirstNo, First} | _] ->
            Len = Length(First, FirstNo),
            [case Length(S, No) of
                 Len -> ok;
                 Other -> fail("line ~b has length ~b, expected ~b", [No, Other, Len])
             end || {No, S} <- NonEmpty],
            [S || {_, S} <- NonEmpty]
    end.

%% Случайный набор: N строк длины L над алфавитом из A букв.
generate(N, L, A, Seed) when N >= 2, L >= 1, A >= 2, A =< 26 ->
    rand:seed(exsss, {Seed, Seed * 7 + 1, Seed * 13 + 2}),
    Alphabet = list_to_tuple(lists:seq($A, $A + A - 1)),
    [list_to_binary([element(rand:uniform(A), Alphabet) || _ <- lists:seq(1, L)])
     || _ <- lists:seq(1, N)];
generate(_, _, _, _) ->
    fail("need N >= 2, L >= 1, 2 =< A =< 26", []).

%% ---------------------------------------------------------------------------
%% Вычисления
%% ---------------------------------------------------------------------------

%% Сравниваем символы UTF-8, включая пробелы.
ham(<<A/utf8, RestA/binary>>, <<A/utf8, RestB/binary>>, Acc) -> ham(RestA, RestB, Acc);
ham(<<_/utf8, RestA/binary>>, <<_/utf8, RestB/binary>>, Acc) -> ham(RestA, RestB, Acc + 1);
ham(<<>>, <<>>, Acc) -> Acc.

%% Строка I верхнего треугольника: расстояния до строк I+1..N.
row(I, Strs, N) ->
    S = element(I, Strs),
    [ham(S, element(J, Strs), 0) || J <- lists:seq(I + 1, N)].

%% Последовательная версия - эталон для проверки.
sequential(Strs, N) ->
    [{I, row(I, Strs, N)} || I <- lists:seq(1, N)].

%% Делит строки 1..N на не более чем P групп с примерно равной суммарной
%% длиной (длина строки I равна N - I).
partition(N, P) ->
    Target = (N * (N - 1) div 2) / P,
    Groups = partition(1, N, Target, 0, [], [], P),
    [G || G <- Groups, G =/= []].

partition(I, N, _Target, _Work, Cur, Groups, _Left) when I > N ->
    lists:reverse([lists:reverse(Cur) | Groups]);
partition(I, N, Target, Work, Cur, Groups, Left) ->
    Work1 = Work + (N - I),
    case Left > 1 andalso (Work1 >= Target orelse N - I =:= Left - 1) of
        true  -> partition(I + 1, N, Target, 0, [], [lists:reverse([I | Cur]) | Groups], Left - 1);
        false -> partition(I + 1, N, Target, Work1, [I | Cur], Groups, Left)
    end.

%% Параллельная версия: один процесс на группу строк.
parallel(Strs, N, P) ->
    Parent = self(),
    Groups = partition(N, P),
    Pids = [spawn_link(fun() ->
                               Rows = [{I, row(I, Strs, N)} || I <- Group],
                               Parent ! {self(), Rows}
                       end) || Group <- Groups],
    %% Координатор принимает ответы в порядке создания процессов,
    %% поэтому строки собираются уже упорядоченными.
    lists:append([receive {Pid, Rows} -> Rows end || Pid <- Pids]).

%% ---------------------------------------------------------------------------
%% Основной сценарий
%% ---------------------------------------------------------------------------

run(Strings, Rest) ->
    {OutFile, MaxP} = case Rest of
                          [] -> {"distances.csv", 8};
                          [F] -> {F, 8};
                          [F, M | _] -> {F, to_int(M)}
                      end,
    N = length(Strings),
    Strs = list_to_tuple(Strings),
    io:format("Strings: ~b, length: ~b, schedulers online: ~b~n",
              [N, length(unicode:characters_to_list(hd(Strings))), erlang:system_info(schedulers_online)]),

    {SeqTime, Reference} = timer:tc(fun() -> sequential(Strs, N) end),
    io:format("Sequential version: ~.1f ms~n~n", [SeqTime / 1000]),

    MaxP > 0 orelse fail("P must be positive", []),
    Limit = min(N, MaxP),
    Ps = lists:usort([Limit | powers_of_two(Limit)]),
    io:format("~-6s ~-12s ~-10s ~-8s ~s~n", ["P", "time, ms", "speedup", "groups", "check"]),
    Results = [begin
                   {T, Rows} = timer:tc(fun() -> parallel(Strs, N, P) end),
                   {P, T, Rows}
               end || P <- Ps],
    {_, T1, _} = hd(Results),
    [io:format("~-6b ~-12.1f ~-10.2f ~-8b ~s~n",
               [P, T / 1000, max(T1, 1) / max(T, 1), length(partition(N, P)),
                case Rows =:= Reference of true -> "OK"; false -> "MISMATCH" end])
     || {P, T, Rows} <- Results],

    lists:all(fun({_,_,R}) -> R =:= Reference end, Results) orelse fail("parallel mismatch", []),
    {_, _, Final} = lists:last(Results),
    Matrix = full_matrix(Final, N),
    report_pairs(Final, Strs),
    case N =< 10 of
        true -> print_matrix(Matrix);
        false -> ok
    end,
    write_csv(OutFile, Matrix),
    io:format("~nMatrix written to ~s~n", [OutFile]).

powers_of_two(Max) -> powers_of_two(1, Max).
powers_of_two(P, Max) when P > Max -> [];
powers_of_two(P, Max) -> [P | powers_of_two(P * 2, Max)].

%% Полная матрица из верхнего треугольника: D(i,j) = D(j,i).
full_matrix(Rows, N) ->
    RowT = list_to_tuple([list_to_tuple(R) || {_, R} <- Rows]),
    D = fun(I, J) when I =:= J -> 0;
           (I, J) when I < J -> element(J - I, element(I, RowT));
           (I, J) -> element(I - J, element(J, RowT))
        end,
    [[D(I, J) || J <- lists:seq(1, N)] || I <- lists:seq(1, N)].

%% Самая близкая и самая далёкая пары строк.
report_pairs(_, Strs) when tuple_size(Strs) < 2 ->
    io:format("Only one string, no pairs.~n");
report_pairs(Rows, Strs) ->
    Pairs = [{Dist, I, I + K} || {I, R} <- Rows, {K, Dist} <- lists:zip(lists:seq(1, length(R)), R)],
    {MinD, MinI, MinJ} = lists:min(Pairs),
    {MaxD, MaxI, MaxJ} = lists:max([{D, -I, -J} || {D, I, J} <- Pairs]),
    io:format("~nClosest pair:  #~b and #~b, distance ~b~n", [MinI, MinJ, MinD]),
    show_pair(MinI, MinJ, Strs),
    io:format("Farthest pair: #~b and #~b, distance ~b~n", [-MaxI, -MaxJ, MaxD]),
    show_pair(-MaxI, -MaxJ, Strs).

show_pair(I, J, Strs) ->
    case length(unicode:characters_to_list(element(I, Strs))) =< 70 of
        true -> io:format("  ~ts~n  ~ts~n", [element(I, Strs), element(J, Strs)]);
        false -> ok
    end.

print_matrix(Matrix) ->
    io:format("~nDistance matrix:~n"),
    [io:format("~s~n", [[io_lib:format("~4b", [X]) || X <- Row]]) || Row <- Matrix],
    ok.

write_csv(File, Matrix) ->
    Lines = [[lists:join(",", [integer_to_list(X) || X <- Row]), "\n"] || Row <- Matrix],
    case file:write_file(File, Lines) of
        ok -> ok;
        {error, Reason} -> fail("cannot write ~s: ~p", [File, Reason])
    end.

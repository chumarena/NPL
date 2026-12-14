:- encoding(utf8).
% 2.3 Загадка Эйнштейна (Prolog, рекурсия и логический вывод).
%
% Пять домов стоят в ряд. У каждого дома пять признаков: цвет, национальность
% жильца, напиток, марка сигарет, домашнее животное. Все значения внутри
% одного признака различны. По 15 подсказкам нужно определить, кто держит рыбку.
%
% Решение - список из пяти термов house(Color, Nation, Drink, Smoke, Pet).
% Каждая подсказка - отдельное ограничение. Перебор с возвратом встроен в
% Prolog: если ограничение не выполняется, интерпретатор откатывается к
% последнему выбору и пробует следующий вариант.
%
% Запуск (SWI-Prolog):
%   swipl einstein.pl

:- initialization(main, main).

% ---------------------------------------------------------------------------
% Вспомогательные предикаты (все определены рекурсивно по списку)
% ---------------------------------------------------------------------------

% in_row(X, List): X - один из элементов списка (аналог member/2).
in_row(X, [X | _]).
in_row(X, [_ | Tail]) :- in_row(X, Tail).

% left_of(L, R, List): L стоит в списке непосредственно слева от R.
left_of(L, R, [L, R | _]).
left_of(L, R, [_ | Tail]) :- left_of(L, R, Tail).

% right_of(R, L, List): R стоит непосредственно справа от L.
right_of(R, L, List) :- left_of(L, R, List).

% next_to(A, B, List): A и B - соседи (в любом порядке).
next_to(A, B, List) :- left_of(A, B, List).
next_to(A, B, List) :- left_of(B, A, List).

% ---------------------------------------------------------------------------
% Подсказки
% ---------------------------------------------------------------------------
% Порядок ограничений подобран так, чтобы большие ветви перебора
% отсекались как можно раньше: сначала подсказки, жёстко фиксирующие позицию.

solve(Houses) :-
    Houses = [house(_, _, _, _, _), house(_, _, _, _, _), house(_, _, _, _, _),
              house(_, _, _, _, _), house(_, _, _, _, _)],
    % 9.  Норвежец живёт в первом доме.
    Houses = [house(_, norwegian, _, _, _) | _],
    % 8.  В центральном доме пьют молоко.
    Houses = [_, _, house(_, _, milk, _, _), _, _],
    % 14. Норвежец живёт рядом с синим домом.
    next_to(house(_, norwegian, _, _, _), house(blue, _, _, _, _), Houses),
    % 4.  Зелёный дом стоит непосредственно слева от белого.
    left_of(house(green, _, _, _, _), house(white, _, _, _, _), Houses),
    % 5.  Жилец зелёного дома пьёт кофе.
    in_row(house(green, _, coffee, _, _), Houses),
    % 1.  Англичанин живёт в красном доме.
    in_row(house(red, english, _, _, _), Houses),
    % 7.  В жёлтом доме курят Dunhill.
    in_row(house(yellow, _, _, dunhill, _), Houses),
    % 3.  Датчанин пьёт чай.
    in_row(house(_, dane, tea, _, _), Houses),
    % 12. Курильщик BlueMaster пьёт пиво.
    in_row(house(_, _, beer, bluemaster, _), Houses),
    % 13. Немец курит Prince.
    in_row(house(_, german, _, prince, _), Houses),
    % 2.  Швед держит собаку.
    in_row(house(_, swede, _, _, dog), Houses),
    % 6.  Курильщик Pall Mall держит птиц.
    in_row(house(_, _, _, pallmall, birds), Houses),
    % 11. Владелец лошади живёт рядом с курильщиком Dunhill.
    next_to(house(_, _, _, _, horse), house(_, _, _, dunhill, _), Houses),
    % 10. Курильщик Blends живёт рядом с владельцем кошки.
    next_to(house(_, _, _, blends, _), house(_, _, _, _, cats), Houses),
    % 15. Курильщик Blends живёт рядом с тем, кто пьёт воду.
    next_to(house(_, _, _, blends, _), house(_, _, water, _, _), Houses),
    % Кто-то держит рыбку, кто-то пьёт воду - эти значения тоже должны быть заняты.
    in_row(house(_, _, _, _, fish), Houses),
    in_row(house(_, _, water, _, _), Houses),
    % Оставшиеся незаполненными признаки получают недостающие значения.
    all_values_assigned(Houses).

% Каждое значение каждого признака встречается ровно один раз.
all_values_assigned(Houses) :-
    columns(Houses, Colors, Nations, Drinks, Smokes, Pets),
    permutation([red, green, white, yellow, blue], Colors),
    permutation([english, swede, dane, norwegian, german], Nations),
    permutation([tea, coffee, milk, beer, water], Drinks),
    permutation([pallmall, dunhill, blends, bluemaster, prince], Smokes),
    permutation([dog, birds, cats, horse, fish], Pets).

% Разбор списка домов на пять столбцов (рекурсия по списку).
columns([], [], [], [], [], []).
columns([house(C, N, D, S, P) | T], [C | Cs], [N | Ns], [D | Ds], [S | Ss], [P | Ps]) :-
    columns(T, Cs, Ns, Ds, Ss, Ps).

% ---------------------------------------------------------------------------
% Вывод
% ---------------------------------------------------------------------------

print_table(Houses) :-
    format("~w~t~8|~w~t~18|~w~t~30|~w~t~40|~w~t~52|~w~n",
           ['House', 'Color', 'Nation', 'Drink', 'Smokes', 'Pet']),
    format("~`-t~60|~n"),
    print_rows(Houses, 1).

print_rows([], _).
print_rows([house(C, N, D, S, P) | Tail], I) :-
    format("~w~t~8|~w~t~18|~w~t~30|~w~t~40|~w~t~52|~w~n", [I, C, N, D, S, P]),
    I1 is I + 1,
    print_rows(Tail, I1).

main :-
    format("Einstein's riddle: who keeps the fish?~n~n"),
    statistics(cputime, T0),
    (   solve(Houses)
    ->  true
    ;   format("No solution found~n"), halt(1)
    ),
    statistics(cputime, T1),
    print_table(Houses),
    in_row(house(_, Owner, _, _, fish), Houses),
    format("~nAnswer: the ~w keeps the fish.~n", [Owner]),
    First is (T1 - T0) * 1000,
    format("Time to find the first solution: ~2f ms~n", [First]),
    % Ищем ВСЕ решения, чтобы убедиться, что ответ единственный.
    findall(H, solve(H), All),
    sort(All, Unique),
    length(Unique, Count),
    statistics(cputime, T2),
    Total is (T2 - T0) * 1000,
    format("Number of distinct solutions (findall/3): ~w~n", [Count]),
    format("Time including the full search: ~2f ms~n", [Total]).

--  2.4 Поиск точек сочленения графа (Ada).
--
--  Точка сочленения - вершина, после удаления которой число компонент
--  связности графа увеличивается. Мост - ребро с тем же свойством.
--  Используется алгоритм Тарьяна на основе обхода в глубину, O(n + m).
--
--  Запуск:
--    gnatmake articulation.adb
--    ./articulation graph.txt

with Ada.Text_IO;      use Ada.Text_IO;
with Ada.Command_Line; use Ada.Command_Line;
with Ada.Exceptions;   use Ada.Exceptions;
with Graphs;           use Graphs;

procedure Articulation is

   --  Наивная проверка имеет смысл только на небольших графах.
   Naive_Limit : constant Vertex_Count := 200;

   --  'Image даёт ведущий пробел у положительных чисел - убираем его.
   function Img (X : Vertex_Count) return String is
      S : constant String := X'Image;
   begin
      return S (S'First + 1 .. S'Last);
   end Img;

   procedure Process (File_Name : String) is
      G : constant Graph_Access := Load (File_Name);
      Is_Cut     : Vertex_Flags (1 .. G.N);
      Is_Bridge  : Edge_Flags (1 .. G.M);
      Components : Natural;
      Cuts       : Natural := 0;
      Bridges    : Natural := 0;
   begin
      Put_Line ("Graph: " & Img (G.N) & " vertices," & G.M'Image & " edges");
      Find_Articulation (G.all, Is_Cut, Is_Bridge, Components);
      Put_Line ("Connected components:" & Components'Image);
      New_Line;

      Put ("Articulation points:");
      for V in Is_Cut'Range loop
         if Is_Cut (V) then
            Put (" " & Img (V));
            Cuts := Cuts + 1;
         end if;
      end loop;
      if Cuts = 0 then
         Put (" none");
      end if;
      New_Line;
      Put_Line ("Total:" & Cuts'Image);
      New_Line;

      Put_Line ("Bridges:");
      for E in Is_Bridge'Range loop
         if Is_Bridge (E) then
            Put_Line ("  " & Img (G.Edges (E).U) & " - " & Img (G.Edges (E).V));
            Bridges := Bridges + 1;
         end if;
      end loop;
      if Bridges = 0 then
         Put_Line ("  none");
      end if;
      Put_Line ("Total:" & Bridges'Image);
      New_Line;

      --  Наивная проверка: удаляем каждую вершину и считаем компоненты.
      if G.N <= Naive_Limit then
         declare
            Base : constant Natural := Count_Components (G.all);
            Ok   : Boolean := True;
         begin
            for V in 1 .. G.N loop
               if (Count_Components (G.all, Removed => V) > Base) /= Is_Cut (V) then
                  Put_Line ("Mismatch at vertex " & Img (V));
                  Ok := False;
               end if;
            end loop;
            Put_Line ("Naive check (remove every vertex, count components): "
                      & (if Ok then "OK" else "FAILED"));
         end;
      else
         Put_Line ("Naive check skipped: more than" & Naive_Limit'Image & " vertices");
      end if;
   end Process;

begin
   if Argument_Count /= 1 then
      Put_Line ("Usage: articulation <graph.txt>");
      Set_Exit_Status (Failure);
      return;
   end if;
   Process (Argument (1));
exception
   when E : Format_Error =>
      Put_Line ("Error: " & Exception_Message (E));
      Set_Exit_Status (Failure);
end Articulation;

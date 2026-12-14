with Ada.Text_IO;

package body Graphs is

   ---------------------------------------------------------------------------
   --  Разбор файла
   ---------------------------------------------------------------------------

   type Number_Array is array (Positive range <>) of Long_Long_Integer;

   --  Достаёт из строки все целые числа (разделители - пробелы и табуляции).
   procedure Parse_Numbers
     (Line : String; Line_No : Positive; Values : out Number_Array; Count : out Natural)
   is
      I : Natural := Line'First;
   begin
      Count := 0;
      while I <= Line'Last loop
         if Line (I) = ' ' or else Line (I) = ASCII.HT or else Line (I) = ASCII.CR then
            I := I + 1;
         else
            declare
               Start : constant Natural := I;
            begin
               while I <= Line'Last and then Line (I) /= ' '
                 and then Line (I) /= ASCII.HT and then Line (I) /= ASCII.CR
               loop
                  I := I + 1;
               end loop;
               if Count = Values'Length then
                  raise Format_Error with "line" & Line_No'Image & ": too many numbers";
               end if;
               Count := Count + 1;
               Values (Count) := Long_Long_Integer'Value (Line (Start .. I - 1));
            exception
               when Constraint_Error =>
                  raise Format_Error with "line" & Line_No'Image & ": '"
                    & Line (Start .. I - 1) & "' is not an integer";
            end;
         end if;
      end loop;
   end Parse_Numbers;

   procedure Add_Arc (G : in out Graph; From, To : Vertex_Id; Via : Edge_Id) is
   begin
      G.Used := G.Used + 1;
      G.Arcs (G.Used) := (To => To, Via => Via, Next => G.Head (From));
      G.Head (From) := G.Used;
   end Add_Arc;

   function Load (File_Name : String) return Graph_Access is
      use Ada.Text_IO;
      F       : File_Type;
      Line_No : Natural := 0;
      Nums    : Number_Array (1 .. 2);
      Count   : Natural;
      G       : Graph_Access;

      --  Следующая непустая строка файла.
      function Next_Line return String is
      begin
         loop
            if End_Of_File (F) then
               raise Format_Error with "unexpected end of file after line" & Line_No'Image;
            end if;
            declare
               L : constant String := Get_Line (F);
            begin
               Line_No := Line_No + 1;
               for C of L loop
                  if C /= ' ' and then C /= ASCII.HT and then C /= ASCII.CR then
                     return L;
                  end if;
               end loop;
            end;
         end loop;
      end Next_Line;

      --  Читает следующую непустую строку и разбирает числа в Nums.
      procedure Read_Numbers is
         L : constant String := Next_Line;   --  сначала читаем: Line_No увеличится
      begin
         Parse_Numbers (L, Line_No, Nums, Count);
      end Read_Numbers;

   begin
      Open (F, In_File, File_Name);

      Read_Numbers;
      if Count /= 2 or else Nums (1) < 1 or else Nums (2) < 0 then
         raise Format_Error with "line" & Line_No'Image & ": expected 'n m' with n >= 1, m >= 0";
      end if;

      declare
         N : constant Vertex_Count := Vertex_Count (Nums (1));
         M : constant Edge_Count := Edge_Count (Nums (2));
      begin
         G := new Graph (N => N, M => M, A => 2 * Arc_Count (M));
         for E in 1 .. M loop
            Read_Numbers;
            if Count /= 2 then
               raise Format_Error with "line" & Line_No'Image & ": expected two vertex numbers";
            end if;
            for K in 1 .. 2 loop
               if Nums (K) < 1 or else Nums (K) > Long_Long_Integer (N) then
                  raise Format_Error with "line" & Line_No'Image & ": vertex"
                    & Nums (K)'Image & " is out of range 1 .." & N'Image;
               end if;
            end loop;
            G.Edges (E) := (U => Vertex_Id (Nums (1)), V => Vertex_Id (Nums (2)));
            --  Петля (u = v) не влияет на связность - дуги для неё не создаём.
            if Nums (1) /= Nums (2) then
               Add_Arc (G.all, G.Edges (E).U, G.Edges (E).V, E);
               Add_Arc (G.all, G.Edges (E).V, G.Edges (E).U, E);
            end if;
         end loop;
      end;

      Close (F);
      return G;
   exception
      when Name_Error =>
         raise Format_Error with "cannot open file " & File_Name;
      when others =>
         if Is_Open (F) then
            Close (F);
         end if;
         raise;
   end Load;

   ---------------------------------------------------------------------------
   --  Алгоритм Тарьяна
   ---------------------------------------------------------------------------

   procedure Find_Articulation
     (G          : Graph;
      Is_Cut     : out Vertex_Flags;
      Is_Bridge  : out Edge_Flags;
      Components : out Natural)
   is
      type Time_Array is array (Vertex_Id range <>) of Natural;

      --  Tin  - время входа в вершину при обходе в глубину (0 - ещё не посещена);
      --  Low  - минимальное время входа, достижимое из поддерева вершины,
      --         если разрешено пройти по одному обратному ребру.
      Tin   : Time_Array (1 .. G.N) := (others => 0);
      Low   : Time_Array (1 .. G.N) := (others => 0);
      Timer : Natural := 0;

      procedure DFS (V : Vertex_Id; Parent_Edge : Edge_Count) is
         Children : Natural := 0;
         A        : Arc_Count := G.Head (V);
      begin
         Timer := Timer + 1;
         Tin (V) := Timer;
         Low (V) := Timer;
         while A /= 0 loop
            declare
               U : constant Vertex_Id := G.Arcs (A).To;
               E : constant Edge_Id := G.Arcs (A).Via;
            begin
               --  Не возвращаемся по тому же ребру, по которому пришли.
               --  Сравнение по номеру ребра (а не вершины) правильно учитывает кратные рёбра.
               if E /= Parent_Edge then
                  if Tin (U) = 0 then
                     --  Ребро дерева обхода.
                     Children := Children + 1;
                     DFS (U, E);
                     Low (V) := Natural'Min (Low (V), Low (U));
                     if Low (U) > Tin (V) then
                        Is_Bridge (E) := True;
                     end if;
                     if Parent_Edge /= 0 and then Low (U) >= Tin (V) then
                        Is_Cut (V) := True;
                     end if;
                  else
                     --  Обратное ребро.
                     Low (V) := Natural'Min (Low (V), Tin (U));
                  end if;
               end if;
            end;
            A := G.Arcs (A).Next;
         end loop;
         --  Корень дерева обхода - точка сочленения, если у него больше одного потомка.
         if Parent_Edge = 0 and then Children > 1 then
            Is_Cut (V) := True;
         end if;
      end DFS;

   begin
      Is_Cut := (others => False);
      Is_Bridge := (others => False);
      Components := 0;
      for V in 1 .. G.N loop
         if Tin (V) = 0 then
            Components := Components + 1;
            DFS (V, 0);
         end if;
      end loop;
   end Find_Articulation;

   ---------------------------------------------------------------------------
   --  Подсчёт компонент (для наивной проверки)
   ---------------------------------------------------------------------------

   function Count_Components
     (G : Graph; Removed : Vertex_Count := 0) return Natural
   is
      Seen  : Vertex_Flags (1 .. G.N) := (others => False);
      Stack : array (1 .. Natural (G.N) + Natural (G.A)) of Vertex_Id;
      Top   : Natural := 0;
      Count : Natural := 0;
   begin
      for S in 1 .. G.N loop
         if S /= Removed and then not Seen (S) then
            Count := Count + 1;
            Seen (S) := True;
            Top := 1;
            Stack (1) := S;
            while Top > 0 loop
               declare
                  V : constant Vertex_Id := Stack (Top);
                  A : Arc_Count := G.Head (V);
               begin
                  Top := Top - 1;
                  while A /= 0 loop
                     declare
                        U : constant Vertex_Id := G.Arcs (A).To;
                     begin
                        if U /= Removed and then not Seen (U) then
                           Seen (U) := True;
                           Top := Top + 1;
                           Stack (Top) := U;
                        end if;
                     end;
                     A := G.Arcs (A).Next;
                  end loop;
               end;
            end loop;
         end if;
      end loop;
      return Count;
   end Count_Components;

end Graphs;

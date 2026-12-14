--  2.4 Поиск точек сочленения графа (Ada).
--  Пакет Graphs: представление неориентированного графа списками смежности
--  и алгоритмы поиска точек сочленения и мостов.

package Graphs is

   --  Отдельные числовые типы: перепутать номер вершины с номером ребра
   --  или с обычным целым компилятор не даст.
   type Vertex_Count is range 0 .. 10_000_000;
   subtype Vertex_Id is Vertex_Count range 1 .. Vertex_Count'Last;

   type Edge_Count is range 0 .. 10_000_000;
   subtype Edge_Id is Edge_Count range 1 .. Edge_Count'Last;

   --  Дуга - ребро, просмотренное из одной из двух вершин.
   --  Каждое неориентированное ребро даёт две дуги.
   type Arc_Count is range 0 .. 20_000_000;
   subtype Arc_Id is Arc_Count range 1 .. Arc_Count'Last;

   type Edge is record
      U, V : Vertex_Id;
   end record;

   type Arc is record
      To   : Vertex_Id;
      Via  : Edge_Id;      --  номер ребра, которому принадлежит дуга
      Next : Arc_Count;    --  следующая дуга той же вершины (0 - конец списка)
   end record;

   type Edge_Array is array (Edge_Id range <>) of Edge;
   type Arc_Array is array (Arc_Id range <>) of Arc;
   type Head_Array is array (Vertex_Id range <>) of Arc_Count;

   --  Граф с дискриминантами: размеры массивов известны при создании.
   type Graph (N : Vertex_Count; M : Edge_Count; A : Arc_Count) is record
      Edges : Edge_Array (1 .. M);
      Head  : Head_Array (1 .. N) := (others => 0);   --  начало списка смежности
      Arcs  : Arc_Array (1 .. A);
      Used  : Arc_Count := 0;
   end record;

   type Graph_Access is access Graph;

   type Vertex_Flags is array (Vertex_Id range <>) of Boolean;
   type Edge_Flags is array (Edge_Id range <>) of Boolean;

   --  Ошибка формата входного файла (сообщение содержит номер строки).
   Format_Error : exception;

   --  Чтение графа из файла: "n m", затем m строк "u v".
   function Load (File_Name : String) return Graph_Access;

   --  Алгоритм Тарьяна: точки сочленения, мосты, число компонент связности.
   procedure Find_Articulation
     (G          : Graph;
      Is_Cut     : out Vertex_Flags;
      Is_Bridge  : out Edge_Flags;
      Components : out Natural);

   --  Число компонент связности без вершины Removed (0 - ничего не удалять).
   --  Используется наивной проверкой.
   function Count_Components
     (G : Graph; Removed : Vertex_Count := 0) return Natural;

end Graphs;

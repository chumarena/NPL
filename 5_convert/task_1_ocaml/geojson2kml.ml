(* 5.1 Конвертер GeoJSON -> KML (OCaml).

   GeoJSON (RFC 7946) - формат географических данных на основе JSON.
   KML 2.2 - XML-формат Google Earth.

   Программа содержит собственный парсер JSON: значение JSON описано
   вариантным типом, ошибки разбора выводятся с номером строки и столбца.
   Затем дерево JSON рекурсивно преобразуется в KML:
     Feature            -> Placemark (name, description, ExtendedData)
     Point / LineString -> Point / LineString
     Polygon            -> Polygon с outerBoundaryIs и innerBoundaryIs
     Multi* и GeometryCollection -> MultiGeometry

   Используется только стандартная библиотека OCaml.

   Сборка и запуск:
     ocamlopt -o geojson2kml geojson2kml.ml
     ./geojson2kml input.geojson [-o output.kml] *)

(* ------------------------------------------------------------------------- *)
(* JSON: тип и парсер                                                         *)
(* ------------------------------------------------------------------------- *)

type json =
  | Null
  | Bool of bool
  | Number of float
  | String of string
  | Array of json list
  | Object of (string * json) list   (* порядок ключей сохраняется *)

exception Parse_error of int * int * string   (* строка, столбец, сообщение *)

(* Парсер работает по строке с изменяемой позицией. *)
type parser = { text : string; mutable pos : int }

let error p msg =
  (* Перевод позиции в строку и столбец. *)
  let line = ref 1 and col = ref 1 in
  for i = 0 to min p.pos (String.length p.text) - 1 do
    if p.text.[i] = '\n' then (incr line; col := 1) else incr col
  done;
  raise (Parse_error (!line, !col, msg))

let peek p = if p.pos < String.length p.text then Some p.text.[p.pos] else None

let rec skip_ws p =
  match peek p with
  | Some (' ' | '\t' | '\n' | '\r') -> p.pos <- p.pos + 1; skip_ws p
  | _ -> ()

let expect p c =
  skip_ws p;
  match peek p with
  | Some x when x = c -> p.pos <- p.pos + 1
  | Some x -> error p (Printf.sprintf "expected '%c' but found '%c'" c x)
  | None -> error p (Printf.sprintf "expected '%c' but reached the end of input" c)

let literal p word value =
  let n = String.length word in
  if p.pos + n <= String.length p.text && String.sub p.text p.pos n = word
  then (p.pos <- p.pos + n; value)
  else error p "unexpected characters"

(* Кодирование кодовой точки Unicode в UTF-8 (для escape-последовательностей \uXXXX). *)
let add_utf8 buf code =
  let add c = Buffer.add_char buf (Char.chr c) in
  if code < 0x80 then add code
  else if code < 0x800 then (add (0xC0 lor (code lsr 6)); add (0x80 lor (code land 0x3F)))
  else if code < 0x10000 then (
    add (0xE0 lor (code lsr 12));
    add (0x80 lor ((code lsr 6) land 0x3F));
    add (0x80 lor (code land 0x3F)))
  else (
    add (0xF0 lor (code lsr 18));
    add (0x80 lor ((code lsr 12) land 0x3F));
    add (0x80 lor ((code lsr 6) land 0x3F));
    add (0x80 lor (code land 0x3F)))

let parse_hex4 p =
  if p.pos + 4 > String.length p.text then error p "incomplete \\u escape";
  let s = String.sub p.text p.pos 4 in
  match int_of_string_opt ("0x" ^ s) with
  | Some v -> p.pos <- p.pos + 4; v
  | None -> error p ("bad \\u escape: " ^ s)

let parse_string p =
  expect p '"';
  let buf = Buffer.create 16 in
  let rec loop () =
    match peek p with
    | None -> error p "unterminated string"
    | Some '"' -> p.pos <- p.pos + 1
    | Some '\\' ->
      p.pos <- p.pos + 1;
      (match peek p with
       | Some 'u' ->
         p.pos <- p.pos + 1;
         let code = parse_hex4 p in
         (* Суррогатная пара: символы за пределами базовой плоскости Unicode. *)
         if code >= 0xD800 && code <= 0xDBFF
            && p.pos + 1 < String.length p.text && p.text.[p.pos] = '\\' && p.text.[p.pos + 1] = 'u'
         then begin
           p.pos <- p.pos + 2;
           let low = parse_hex4 p in
           add_utf8 buf (0x10000 + ((code - 0xD800) lsl 10) + (low - 0xDC00))
         end else add_utf8 buf code
       | Some c ->
         p.pos <- p.pos + 1;
         Buffer.add_char buf
           (match c with
            | '"' -> '"' | '\\' -> '\\' | '/' -> '/' | 'b' -> '\b'
            | 'f' -> '\012' | 'n' -> '\n' | 'r' -> '\r' | 't' -> '\t'
            | _ -> error p (Printf.sprintf "bad escape \\%c" c))
       | None -> error p "unterminated string");
      loop ()
    | Some c -> Buffer.add_char buf c; p.pos <- p.pos + 1; loop ()
  in
  loop ();
  Buffer.contents buf

let parse_number p =
  let start = p.pos in
  let take c = if peek p = Some c then (p.pos <- p.pos + 1; true) else false in
  let digits () =
    let first = p.pos in
    while (match peek p with Some ('0' .. '9') -> true | _ -> false) do
      p.pos <- p.pos + 1
    done;
    if p.pos = first then error p "expected a digit"
  in
  ignore (take '-');
  if take '0' then (
    match peek p with Some ('0' .. '9') -> error p "leading zero" | _ -> ()
  ) else digits ();
  if take '.' then digits ();
  if take 'e' || take 'E' then (
    ignore (take '+' || take '-');
    digits ()
  );
  let s = String.sub p.text start (p.pos - start) in
  match float_of_string_opt s with
  | Some f when Float.is_finite f -> Number f
  | _ -> p.pos <- start; error p ("bad number '" ^ s ^ "'")

let rec parse_value p =
  skip_ws p;
  match peek p with
  | None -> error p "unexpected end of input"
  | Some '{' -> parse_object p
  | Some '[' -> parse_array p
  | Some '"' -> String (parse_string p)
  | Some 't' -> literal p "true" (Bool true)
  | Some 'f' -> literal p "false" (Bool false)
  | Some 'n' -> literal p "null" Null
  | Some ('-' | '0' .. '9') -> parse_number p
  | Some c -> error p (Printf.sprintf "unexpected character '%c'" c)

and parse_object p =
  expect p '{';
  skip_ws p;
  if peek p = Some '}' then (p.pos <- p.pos + 1; Object [])
  else begin
    let rec members acc =
      skip_ws p;
      let key = parse_string p in
      expect p ':';
      let v = parse_value p in
      skip_ws p;
      match peek p with
      | Some ',' -> p.pos <- p.pos + 1; members ((key, v) :: acc)
      | Some '}' -> p.pos <- p.pos + 1; Object (List.rev ((key, v) :: acc))
      | _ -> error p "expected ',' or '}' in object"
    in
    members []
  end

and parse_array p =
  expect p '[';
  skip_ws p;
  if peek p = Some ']' then (p.pos <- p.pos + 1; Array [])
  else begin
    let rec items acc =
      let v = parse_value p in
      skip_ws p;
      match peek p with
      | Some ',' -> p.pos <- p.pos + 1; items (v :: acc)
      | Some ']' -> p.pos <- p.pos + 1; Array (List.rev (v :: acc))
      | _ -> error p "expected ',' or ']' in array"
    in
    items []
  end

let parse_json text =
  let p = { text; pos = 0 } in
  let v = parse_value p in
  skip_ws p;
  if p.pos <> String.length text then error p "extra characters after the JSON value";
  v

(* Компактная запись JSON - для нестроковых свойств в ExtendedData. *)
let rec to_json_string = function
  | Null -> "null"
  | Bool b -> string_of_bool b
  | Number f -> fmt_number f
  | String s -> "\"" ^ String.escaped s ^ "\""
  | Array l -> "[" ^ String.concat "," (List.map to_json_string l) ^ "]"
  | Object kv ->
    "{" ^ String.concat "," (List.map (fun (k, v) -> "\"" ^ k ^ "\":" ^ to_json_string v) kv) ^ "}"

and fmt_number f =
  if Float.is_integer f && Float.abs f < 1e15 then Printf.sprintf "%.0f" f
  else Printf.sprintf "%.12g" f

(* ------------------------------------------------------------------------- *)
(* GeoJSON -> KML                                                             *)
(* ------------------------------------------------------------------------- *)

exception Geo_error of string * string   (* путь к элементу, сообщение *)

let fail path msg = raise (Geo_error (path, msg))

let member key = function
  | Object kv -> List.assoc_opt key kv
  | _ -> None

let xml_escape s =
  let b = Buffer.create (String.length s) in
  String.iter (function
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | '&' -> Buffer.add_string b "&amp;"
      | '"' -> Buffer.add_string b "&quot;"
      | '\'' -> Buffer.add_string b "&apos;"
      | c -> Buffer.add_char b c) s;
  Buffer.contents b

(* Одна позиция: [долгота, широта] или [долгота, широта, высота]. *)
let position path = function
  | Array (Number lon :: Number lat :: rest) ->
    if lon < -180. || lon > 180. then fail path (Printf.sprintf "longitude %g is out of range [-180, 180]" lon);
    if lat < -90. || lat > 90. then fail path (Printf.sprintf "latitude %g is out of range [-90, 90]" lat);
    (match rest with
     | [] -> Printf.sprintf "%s,%s" (fmt_number lon) (fmt_number lat)
     | [ Number alt ] -> Printf.sprintf "%s,%s,%s" (fmt_number lon) (fmt_number lat) (fmt_number alt)
     | _ -> fail path "a position must have 2 or 3 numbers")
  | _ -> fail path "a position must be an array [longitude, latitude(, altitude)]"

let positions path = function
  | Array l -> List.mapi (fun i v -> position (Printf.sprintf "%s[%d]" path i) v) l
  | _ -> fail path "expected an array of positions"

let coords_tag ind coords =
  Printf.sprintf "%s<coordinates>%s</coordinates>\n" ind (String.concat " " coords)

let line_string path ind json =
  let pts = positions path json in
  if List.length pts < 2 then fail path "a LineString needs at least 2 positions";
  Printf.sprintf "%s<LineString>\n%s%s</LineString>\n" ind (coords_tag (ind ^ "  ") pts) ind

(* Кольцо полигона: не меньше 4 позиций, первая совпадает с последней. *)
let ring path json =
  let pts = positions path json in
  if List.length pts < 4 then fail path "a polygon ring needs at least 4 positions";
  if List.hd pts <> List.nth pts (List.length pts - 1) then
    fail path "a polygon ring is not closed (the first and last positions differ)";
  pts

let polygon path ind json =
  match json with
  | Array (outer :: holes) ->
    let b = Buffer.create 256 in
    Buffer.add_string b (ind ^ "<Polygon>\n");
    let boundary tag pts =
      Printf.sprintf "%s  <%s>\n%s    <LinearRing>\n%s%s    </LinearRing>\n%s  </%s>\n"
        ind tag ind (coords_tag (ind ^ "      ") pts) ind ind tag
    in
    Buffer.add_string b (boundary "outerBoundaryIs" (ring (path ^ "[0]") outer));
    List.iteri (fun i h ->
        Buffer.add_string b (boundary "innerBoundaryIs" (ring (Printf.sprintf "%s[%d]" path (i + 1)) h)))
      holes;
    Buffer.add_string b (ind ^ "</Polygon>\n");
    Buffer.contents b
  | _ -> fail path "a Polygon needs an array of rings"

(* Геометрия любого типа (рекурсия для GeometryCollection). *)
let rec geometry path ind g =
  let coords () =
    match member "coordinates" g with
    | Some c -> c
    | None -> fail path "geometry has no 'coordinates'"
  in
  let cpath = path ^ ".coordinates" in
  let multi parts render =
    match parts with
    | Array l ->
      Printf.sprintf "%s<MultiGeometry>\n%s%s</MultiGeometry>\n" ind
        (String.concat "" (List.mapi (fun i x -> render (Printf.sprintf "%s[%d]" cpath i) (ind ^ "  ") x) l))
        ind
    | _ -> fail cpath "expected an array"
  in
  match member "type" g with
  | Some (String "Point") ->
    Printf.sprintf "%s<Point>\n%s%s</Point>\n" ind (coords_tag (ind ^ "  ") [ position cpath (coords ()) ]) ind
  | Some (String "LineString") -> line_string cpath ind (coords ())
  | Some (String "Polygon") -> polygon cpath ind (coords ())
  | Some (String "MultiPoint") ->
    multi (coords ()) (fun p i v ->
        Printf.sprintf "%s<Point>\n%s%s</Point>\n" i (coords_tag (i ^ "  ") [ position p v ]) i)
  | Some (String "MultiLineString") -> multi (coords ()) line_string
  | Some (String "MultiPolygon") -> multi (coords ()) polygon
  | Some (String "GeometryCollection") ->
    (match member "geometries" g with
     | Some (Array gs) ->
       Printf.sprintf "%s<MultiGeometry>\n%s%s</MultiGeometry>\n" ind
         (String.concat "" (List.mapi (fun i x -> geometry (Printf.sprintf "%s.geometries[%d]" path i) (ind ^ "  ") x) gs))
         ind
     | _ -> fail path "GeometryCollection needs a 'geometries' array")
  | Some (String t) -> fail path ("unknown geometry type '" ^ t ^ "'")
  | _ -> fail path "geometry has no 'type'"

let scalar_text = function
  | String s -> s
  | v -> to_json_string v

let placemark path ind feature =
  let props = match member "properties" feature with Some (Object kv) -> kv | _ -> [] in
  let b = Buffer.create 512 in
  Buffer.add_string b (ind ^ "<Placemark>\n");
  (match List.assoc_opt "name" props with
   | Some v -> Buffer.add_string b (Printf.sprintf "%s  <name>%s</name>\n" ind (xml_escape (scalar_text v)))
   | None -> ());
  (match List.assoc_opt "description" props with
   | Some v -> Buffer.add_string b (Printf.sprintf "%s  <description>%s</description>\n" ind (xml_escape (scalar_text v)))
   | None -> ());
  let extra = List.filter (fun (k, _) -> k <> "name" && k <> "description") props in
  if extra <> [] then begin
    Buffer.add_string b (ind ^ "  <ExtendedData>\n");
    List.iter (fun (k, v) ->
        Buffer.add_string b
          (Printf.sprintf "%s    <Data name=\"%s\"><value>%s</value></Data>\n" ind (xml_escape k)
             (xml_escape (scalar_text v))))
      extra;
    Buffer.add_string b (ind ^ "  </ExtendedData>\n")
  end;
  (match member "geometry" feature with
   | Some Null | None -> ()   (* Feature без геометрии допустим *)
   | Some g ->
     let gpath = if path = "" then "geometry" else path ^ ".geometry" in
     Buffer.add_string b (geometry gpath (ind ^ "  ") g));
  Buffer.add_string b (ind ^ "</Placemark>\n");
  Buffer.contents b

let convert root =
  let body =
    match member "type" root with
    | Some (String "FeatureCollection") ->
      (match member "features" root with
       | Some (Array fs) ->
         String.concat "" (List.mapi (fun i f -> placemark (Printf.sprintf "features[%d]" i) "    " f) fs)
       | _ -> fail "" "FeatureCollection needs a 'features' array")
    | Some (String "Feature") -> placemark "feature" "    " root
    | Some (String _) -> placemark "" "    " (Object [ ("geometry", root) ])   (* голая геометрия *)
    | _ -> fail "" "the root object has no 'type'"
  in
  let name = match member "name" root with Some (String n) -> n | _ -> "Converted from GeoJSON" in
  Printf.sprintf
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<kml xmlns=\"http://www.opengis.net/kml/2.2\">\n  <Document>\n    <name>%s</name>\n%s  </Document>\n</kml>\n"
    (xml_escape name) body

(* ------------------------------------------------------------------------- *)
(* main                                                                       *)
(* ------------------------------------------------------------------------- *)

let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let () =
  let input, output =
    match Array.to_list Sys.argv with
    | [ _; i ] -> (i, None)
    | [ _; i; "-o"; o ] -> (i, Some o)
    | _ ->
      prerr_endline "Usage: geojson2kml <input.geojson> [-o output.kml]";
      exit 2
  in
  try
    let root = parse_json (read_file input) in
    let kml = convert root in
    match output with
    | None -> print_string kml
    | Some o ->
      let oc = open_out_bin o in
      output_string oc kml;
      close_out oc;
      Printf.printf "Written %s (%d bytes)\n" o (String.length kml)
  with
  | Sys_error msg -> Printf.eprintf "Error: %s\n" msg; exit 1
  | Parse_error (line, col, msg) -> Printf.eprintf "JSON error at line %d, column %d: %s\n" line col msg; exit 1
  | Geo_error (path, msg) ->
    Printf.eprintf "GeoJSON error at %s: %s\n" (if path = "" then "(root)" else path) msg;
    exit 1

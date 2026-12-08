open Yocaml

let root_url = "https://okienko.day"
let target = Path.rel [ "_site" ]
let cache = Path.rel [ "_cache"; "yocaml" ]
let posts_dir = Path.rel [ "posts" ]
let template name = Path.rel [ "templates"; name ]
let binary = Path.from_string Sys.executable_name

(* Rebuild everything when the generator or the shared templates change. *)
let track_common =
  Pipeline.track_files
    [ binary; template "default.html"; template "post-list.html" ]

(* {1 Metadata} *)

(* Pages may omit front matter entirely: no title means no <h1>. *)
module Page_meta = struct
  type t = { title : string option }

  let entity_name = "Page"
  let neutral = Ok { title = None }

  let validate =
    let open Data.Validation in
    record (fun fields ->
        let+ title = optional fields "title" string in
        { title })
end

module Post_meta = struct
  type t = { title : string; og_description : string option }

  let entity_name = "Post"
  let neutral = Error (Required.Required_metadata { entity = entity_name })

  let validate =
    let open Data.Validation in
    record (fun fields ->
        let+ title = required fields "title" string
        and+ og_description = optional fields "og-description" string in
        { title; og_description })
end

(* Templates receive a plain association list. *)
module Ctx = struct
  type t = (string * Data.t) list

  let normalize x = x
end

(* {1 Posts} *)

type post = {
  name : string;  (** file name without extension *)
  meta : Post_meta.t;
  date : int * int * int;  (** taken from the file name, like Hakyll *)
  body : string;
  teaser : string option;  (** Markdown before [<!--more-->], rendered *)
}

let post_route p = "posts/" ^ p.name ^ ".html"
let post_url p = "/" ^ post_route p

let months =
  [| "January"; "February"; "March"; "April"; "May"; "June"; "July";
     "August"; "September"; "October"; "November"; "December" |]

(* Hakyll's "%B %e, %Y" (note the space-padded day). *)
let human_date (y, m, d) = Printf.sprintf "%s %2d, %d" months.(m - 1) d y
let rfc3339 (y, m, d) = Printf.sprintf "%04d-%02d-%02dT00:00:00Z" y m d

let date_of_name name =
  try Scanf.sscanf name "%4d-%2d-%2d-" (fun y m d -> (y, m, d))
  with _ -> failwith ("post file name must start with YYYY-MM-DD-: " ^ name)

let name_of_path path =
  match Path.basename (Path.remove_extension path) with
  | Some n -> n
  | None -> failwith "invalid post path"

let make_post path (meta, markdown) =
  let name = name_of_path path in
  let render md = String.trim (Markdown.to_html md) in
  {
    name;
    meta;
    date = date_of_name name;
    body = render markdown;
    (* Cut the source, not the HTML, so the teaser stays well-formed. *)
    teaser =
      Option.map String.trim (Markdown.teaser_html ~full:markdown markdown);
  }

let post_data p =
  let teaser = p.teaser in
  Data.record
    [
      ("title", Data.string p.meta.title);
      ("url", Data.string (post_url p));
      ("date", Data.string (human_date p.date));
      ("published", Data.string (rfc3339 p.date));
      ("teaser", Data.option Data.string teaser);
      (* Atom summary; Hakyll required a teaser, fall back to the body. *)
      ("description", Data.string (Option.value teaser ~default:p.body));
    ]

let read_post path =
  let open Eff in
  let+ result =
    Yocaml_yaml.Eff.read_file_with_metadata (module Post_meta) ~on:`Source path
  in
  make_post path result

(* All posts, most recent first (Hakyll's [recentFirst]). *)
let all_posts =
  let open Task in
  Pipeline.fetch ~only:`Files ~where:(Path.has_extension "markdown") read_post
    posts_dir
  >>| List.sort (fun a b -> compare (b.date, b.name) (a.date, a.name))

(* {1 Page context} *)

let page_ctx ?title ~route ?(opengraph = Data.null) ?(posts = []) () : Ctx.t =
  [
    ("title", Data.option Data.string title);
    ("root", Data.string root_url);
    ("active", Data.string ("/" ^ route));
    ("opengraph", opengraph);
    ("posts", Data.list (List.map post_data posts));
  ]

let apply_templates names =
  List.fold_left
    (fun acc name ->
      Task.(acc >>> Yocaml_jingoo.Pipeline.as_template (module Ctx) (template name)))
    Task.id names

let finalize ~route =
  Task.lift (fun (meta, html) -> (meta, Relativize.html ~route html))

(* {1 Rules} *)

let copy_assets =
  let open Eff.Infix in
  fun cache ->
    Action.copy_directory ~into:target (Path.rel [ "images" ]) cache
    >>= Action.batch ~only:`Files
          ~where:(Path.has_extension "css")
          (Path.rel [ "css" ])
          (Action.copy_file ~into:Path.(append target [ "css" ]))

let process_post path =
  let name = name_of_path path in
  let route = "posts/" ^ name ^ ".html" in
  Action.Static.write_file_with_metadata
    (Path.append target [ "posts"; name ^ ".html" ])
    Task.(
      track_common
      >>> Pipeline.track_file (template "post.html")
      >>> Yocaml_yaml.Pipeline.read_file_with_metadata (module Post_meta) path
      >>> lift (fun raw ->
              let p = make_post path raw in
              let opengraph =
                Data.record
                  [
                    ("url", Data.string (root_url ^ post_url p));
                    ("title", Data.string p.meta.title);
                    ("description", Data.option Data.string p.meta.og_description);
                  ]
              in
              ( page_ctx ~title:p.meta.title ~route ~opengraph ()
                @ [ ("date", Data.string (human_date p.date)) ],
                p.body ))
      >>> apply_templates [ "post.html"; "default.html" ]
      >>> finalize ~route)

let process_posts =
  Action.batch ~only:`Files ~where:(Path.has_extension "markdown") posts_dir
    process_post

let ltrim s =
  let n = String.length s in
  let rec go i = if i < n && Markdown.is_space s.[i] then go (i + 1) else i in
  let i = go 0 in
  String.sub s i (n - i)

(* index.html is itself a template (it embeds the post list). *)
let index =
  let route = "index.html" in
  Action.Static.write_file_with_metadata
    (Path.append target [ route ])
    Task.(
      track_common
      >>> (Yocaml_yaml.Pipeline.read_file_with_metadata (module Page_meta)
             (Path.rel [ "index.html" ])
          &&& all_posts)
      >>> lift (fun (((meta : Page_meta.t), content), posts) ->
              let ctx = page_ctx ?title:meta.title ~route ~posts () in
              let params = List.map (fun (k, v) -> (k, Yocaml_jingoo.from v)) ctx in
              (ctx, Yocaml_jingoo.render params (ltrim content)))
      >>> apply_templates [ "default.html" ]
      >>> finalize ~route)

let blog =
  let route = "blog.html" in
  Action.Static.write_file_with_metadata
    (Path.append target [ route ])
    Task.(
      track_common
      >>> Pipeline.track_file (template "blog.html")
      >>> all_posts
      >>> lift (fun posts -> (page_ctx ~title:"Blog" ~route ~posts (), ""))
      >>> apply_templates [ "blog.html"; "default.html" ]
      >>> finalize ~route)

let atom =
  Action.Static.write_file_with_metadata
    (Path.append target [ "atom.xml" ])
    Task.(
      Pipeline.track_file binary
      >>> all_posts
      >>> lift (fun posts ->
              let recent = List.filteri (fun i _ -> i < 10) posts in
              let updated =
                match recent with p :: _ -> rfc3339 p.date | [] -> ""
              in
              ( [
                  ("root", Data.string root_url);
                  ("updated", Data.string updated);
                  ("posts", Data.list (List.map post_data recent));
                ],
                "" ))
      >>> apply_templates [ "atom.xml" ])

let program () =
  let open Eff.Infix in
  Action.with_cache cache (fun cache ->
      copy_assets cache >>= process_posts >>= index >>= blog >>= atom)

let () =
  match Array.to_list Sys.argv with
  | _ :: "serve" :: rest ->
      let port = match rest with p :: _ -> int_of_string p | [] -> 8000 in
      Yocaml_unix.serve ~level:`Info ~target ~port program
  | _ :: ([] | [ "build" ]) -> Yocaml_unix.run ~level:`Info program
  | _ ->
      prerr_endline "usage: okienko [build | serve [port]]";
      exit 2

(* Markdown -> HTML, tuned to reproduce what Hakyll's [pandocCompiler] emitted:
   - Pandoc's "smart" punctuation (curly quotes, apostrophes, dashes, ellipsis);
   - Pandoc/skylighting-shaped code blocks ([div.sourceCode], per-line spans
     and the short token classes such as [kw], [st], [co]) so that the
     vendored [css/syntax-*.css] keep styling them. *)

open Cmarkit

let escape s =
  let b = Buffer.create (String.length s) in
  String.iter
    (function
      | '&' -> Buffer.add_string b "&amp;"
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | '"' -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c)
    s;
  Buffer.contents b

(* {1 Smart punctuation} *)

let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false
let is_alnum = function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true | c -> Char.code c >= 128

(* A quote opens when it follows whitespace, the start of a block or an
   opening bracket/dash. *)
let opens_after = function
  | c when is_space c -> true
  | '(' | '[' | '{' | '-' | '/' -> true
  | _ -> false

let smarten ~(last : char ref) s =
  let len = String.length s in
  let b = Buffer.create (len + 16) in
  let rec go i =
    if i >= len then ()
    else
      let prev = if i = 0 then !last else s.[i - 1] in
      let next = if i + 1 < len then Some s.[i + 1] else None in
      let starts_word = match next with Some c -> not (is_space c) | None -> false in
      match s.[i] with
      | '"' ->
          Buffer.add_string b
            (if opens_after prev && starts_word then "\u{201C}" else "\u{201D}");
          go (i + 1)
      | '\'' ->
          let apostrophe = is_alnum prev && (match next with Some c -> is_alnum c | None -> false) in
          Buffer.add_string b
            (if (not apostrophe) && opens_after prev && starts_word then "\u{2018}"
             else "\u{2019}");
          go (i + 1)
      | '-' when i + 2 < len && s.[i + 1] = '-' && s.[i + 2] = '-' ->
          Buffer.add_string b "\u{2014}";
          go (i + 3)
      | '-' when i + 1 < len && s.[i + 1] = '-' ->
          Buffer.add_string b "\u{2013}";
          go (i + 2)
      | '.' when i + 2 < len && s.[i + 1] = '.' && s.[i + 2] = '.' ->
          Buffer.add_string b "\u{2026}";
          go (i + 3)
      | c ->
          Buffer.add_char b c;
          go (i + 1)
  in
  go 0;
  if len > 0 then last := s.[len - 1];
  Buffer.contents b

let smart_punctuation doc =
  (* The mapper walks the tree in document order, so [last] carries the
     previous character across inline nodes ([*"foo"*], links, ...). *)
  let last = ref ' ' in
  let block _ = function
    | Block.Paragraph _ | Block.Heading _ ->
        last := ' ';
        Mapper.default
    | _ -> Mapper.default
  in
  let inline _ = function
    | Inline.Text (s, meta) -> Mapper.ret (Inline.Text (smarten ~last s, meta))
    | Inline.Code_span _ -> last := 'x'; Mapper.default
    | Inline.Break _ | Inline.Raw_html _ -> last := ' '; Mapper.default
    | _ -> Mapper.default
  in
  Mapper.map_doc (Mapper.make ~block ~inline ()) doc

(* {1 Code blocks} *)

(* Map a TextMate scope (as produced by Hilite) to skylighting's token
   classes, which is what the Carbonite stylesheets target. *)
let token_class scope =
  (* Hilite joins scope segments with '-', e.g. [ocaml-keyword-operator]. *)
  let scope = String.map (function '-' -> '.' | c -> c) scope in
  let has sub =
    let ls = String.length scope and lsub = String.length sub in
    let rec at i = i + lsub <= ls && (String.sub scope i lsub = sub || at (i + 1)) in
    at 0
  in
  if has "comment.block.documentation" then Some "do"
  else if has "comment" then Some "co"
  else if has "string" then Some "st"
  else if has "constant.character" then Some "ch"
  else if has "constant.numeric" then Some "dv"
  else if has "constant" then Some "cn"
  else if has "keyword.control" then Some "cf"
  else if has "keyword.operator" || has "punctuation.operator" then Some "op"
  else if has "keyword.other.import" || has "meta.import" then Some "im"
  else if has "keyword" || has "storage.modifier" then Some "kw"
  else if has "storage.type" || has "support.type" || has "entity.name.type"
          || has "entity.name.class" || has "entity.name.module" then Some "dt"
  else if has "entity.name.function" || has "support.function" then Some "fu"
  else if has "support" then Some "bu"
  else if has "entity.other.attribute" then Some "at"
  else if has "invalid" then Some "er"
  else None

let render_code_block ~id ~lang code =
  (* Hilite already HTML-escapes token content. *)
  let lines =
    match Hilite.src_code_to_pairs ~lang code with
    | Ok lines ->
        (* Hilite keeps each line's newline inside its last token. *)
        let chomp s =
          let n = String.length s in
          if n > 0 && s.[n - 1] = '\n' then String.sub s 0 (n - 1) else s
        in
        List.map
          (fun tokens ->
            tokens
            |> List.filter_map (fun (scope, text) ->
                   match chomp text with
                   | "" -> None
                   | text -> (
                       match token_class scope with
                       | Some c -> Some (Printf.sprintf {|<span class="%s">%s</span>|} c text)
                       | None -> Some text))
            |> String.concat "")
          lines
    | Error _ -> String.split_on_char '\n' code |> List.map escape
  in
  let line n content =
    Printf.sprintf
      {|<span id="%s-%d"><a href="#%s-%d" aria-hidden="true" tabindex="-1"></a>%s</span>|}
      id n id n content
  in
  Printf.sprintf
    {|<div class="sourceCode" id="%s"><pre class="sourceCode %s"><code class="sourceCode %s">%s</code></pre></div>|}
    id lang lang
    (String.concat "\n" (List.mapi (fun i l -> line (i + 1) l) lines))

let code_renderer () =
  let counter = ref 0 in
  let init_context _ _ = counter := 0 in
  let block ctx = function
    | Block.Code_block (cb, _) ->
        let code =
          Block.Code_block.code cb
          |> List.map Block_line.to_string
          |> String.concat "\n"
        in
        let lang =
          Option.bind (Block.Code_block.info_string cb) (fun (info, _) ->
              Block.Code_block.language_of_info_string info)
          |> Option.map fst
        in
        let html =
          match lang with
          | None -> Printf.sprintf "<pre><code>%s</code></pre>" (escape code)
          | Some lang ->
              incr counter;
              render_code_block ~id:(Printf.sprintf "cb%d" !counter) ~lang code
        in
        Cmarkit_renderer.Context.string ctx html;
        Cmarkit_renderer.Context.string ctx "\n";
        true
    | _ -> false
  in
  Cmarkit_renderer.make ~init_context ~block ()

let to_html source =
  let doc = Doc.of_string ~strict:false ~heading_auto_ids:true source in
  let renderer =
    Cmarkit_renderer.compose
      (Cmarkit_html.renderer ~safe:false ())
      (code_renderer ())
  in
  doc |> smart_punctuation |> Cmarkit_renderer.doc_to_string renderer

(* Everything before [<!--more-->] (like Hakyll's [teaserField]). *)
let teaser source =
  let marker = "<!--more-->" in
  let lm = String.length marker and lh = String.length source in
  let rec find i =
    if i + lm > lh then None
    else if String.sub source i lm = marker then Some (String.sub source 0 i)
    else find (i + 1)
  in
  find 0

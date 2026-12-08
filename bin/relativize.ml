(* Port of Hakyll's [relativizeUrls]: every [href="/..."] / [src="/..."]
   becomes relative to the page's route ("./" at the root, "../" for
   posts/...), so the site also works from a sub-directory or [file://].
   HTML comments are left untouched, like Hakyll does. *)

let site_root route =
  match String.split_on_char '/' route with
  | [] | [ _ ] -> "."
  | parts ->
      List.init (List.length parts - 1) (fun _ -> "..") |> String.concat "/"

let starts_with ~prefix s i =
  let lp = String.length prefix in
  i + lp <= String.length s && String.sub s i lp = prefix

let html ~route s =
  let root = site_root route in
  let len = String.length s in
  let b = Buffer.create (len + 64) in
  let rec go i =
    if i >= len then ()
    else if starts_with ~prefix:"<!--" s i then (
      let stop =
        let rec find j =
          if j >= len then len
          else if starts_with ~prefix:"-->" s j then j + 3
          else find (j + 1)
        in
        find (i + 4)
      in
      Buffer.add_string b (String.sub s i (stop - i));
      go stop)
    else
      match
        List.find_opt
          (fun attr -> starts_with ~prefix:attr s i)
          [ {| href="/|}; {| src="/|} ]
      with
      | Some attr when not (starts_with ~prefix:"/" s (i + String.length attr)) ->
          (* keep the attribute and its opening quote, then splice the root
             before the leading slash *)
          let keep = String.length attr - 1 in
          Buffer.add_string b (String.sub s i keep);
          Buffer.add_string b root;
          go (i + keep)
      | _ ->
          Buffer.add_char b s.[i];
          go (i + 1)
  in
  go 0;
  Buffer.contents b

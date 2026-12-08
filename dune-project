(lang dune 3.17)

(name okienko)

(generate_opam_files true)

(package
 (name okienko)
 (synopsis "Okienko - Hubert Małkowski's blog, built with YOCaml")
 (allow_empty)
 (depends
  (ocaml
   (>= 5.1.1))
  (yocaml
   (>= 3.0.1))
  yocaml_unix
  yocaml_yaml
  yocaml_markdown
  yocaml_jingoo
  cmarkit
  hilite))

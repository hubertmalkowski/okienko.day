# syntax=docker/dockerfile:1

# ---------------------------------------------------------------------------
# Stage 1: build the YOCaml generator and render the site
# ---------------------------------------------------------------------------
# OCaml 5.4 matches the local switch the lock file was generated from, so opam
# never has to rebuild the compiler.
FROM docker.io/ocaml/opam:debian-13-ocaml-5.4 AS builder

WORKDIR /home/opam/app

# 1) Dependencies: cached as long as the lock file doesn't change.
#    The image ships a *frozen* git snapshot of opam-repository, so a plain
#    `opam update` sees nothing new (yocaml 3 is missing). Pull it first.
#    The download cache mount keeps fetched tarballs between builds.
COPY --chown=opam okienko.opam okienko.opam.locked ./
RUN --mount=type=cache,target=/home/opam/.opam/download-cache,uid=1000,gid=1000 \
    git -C /home/opam/opam-repository pull --quiet --ff-only origin master \
 && opam update --quiet default \
 && opam install --yes --confirm-level=unsafe-yes --deps-only --locked ./okienko.opam \
 && opam clean --logs --switch-cleanup

# 2) Generator: only rebuilt when OCaml sources change, not when posts change.
COPY --chown=opam dune-project ./
COPY --chown=opam bin ./bin
RUN opam exec -- dune build --release ./bin/okienko.exe

# 3) Content: editing a post only re-runs this cheap step.
COPY --chown=opam index.html ./
COPY --chown=opam css ./css
COPY --chown=opam images ./images
COPY --chown=opam templates ./templates
COPY --chown=opam posts ./posts
RUN ./_build/default/bin/okienko.exe build

# ---------------------------------------------------------------------------
# Stage 2: serve the static site
# ---------------------------------------------------------------------------
FROM docker.io/library/nginx:alpine

COPY --from=builder /home/opam/app/_site /usr/share/nginx/html

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]

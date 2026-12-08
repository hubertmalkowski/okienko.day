# Stage 1: Build the site with YOCaml
FROM ocaml/opam:debian-12-ocaml-5.3 AS ocaml-builder

WORKDIR /home/opam/app

# Install dependencies first (cached unless the opam file changes).
# conf-oniguruma (syntax highlighting) pulls its system package via depexts.
COPY --chown=opam okienko.opam dune-project ./
RUN opam update && opam install --deps-only --confirm-level=unsafe-yes .

# Copy the rest of the source code
COPY --chown=opam . .

# Build the generator and run it to produce _site
RUN opam exec -- dune build --profile release \
 && opam exec -- dune exec --profile release okienko -- build

# Stage 2: Serve the site with Nginx
FROM nginx:alpine

# Copy the generated site from the OCaml builder stage
COPY --from=ocaml-builder /home/opam/app/_site /usr/share/nginx/html

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]

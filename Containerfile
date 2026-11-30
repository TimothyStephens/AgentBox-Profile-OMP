# Optional user image layer for this agentbox OMP profile.
#
# agentbox builds this with `ab image build omp` and passes the current
# agentbox-omp tag as BASE, so this file must start with `ARG BASE` followed by
# `FROM ${BASE}` and must not set USER, ENTRYPOINT, CMD or PATH — the base image
# owns them. `ab session start --no-profile` skips this layer.
#
# As in the sibling Claude profile repo, this file holds neovim with a sha256
# check, EDITOR and VISUAL, and nothing else. It extracts into /usr/local so nvim lands on the
# default PATH without an ENV PATH line.
#
# EDITOR/VISUAL are what OMP's external-editor key (`app.editor.external`,
# Ctrl+G) opens for `/annotate` and `/plan-review` notes
# (reference/omp/slash-command-internals.md §12).

ARG BASE
FROM ${BASE}

# neovim 0.12.6: 0.10.x lacks Vim's zip.vim/tar.vim path-traversal fixes (CVE-2025-53905, CVE-2025-53906).
# The URL and the sha256 stay literal in this RUN so `./build.sh check` can see that the one download is
# covered by the one checksum. The digest is the one GitHub publishes for the release asset
# (api.github.com/repos/neovim/neovim/releases/tags/v0.12.6, asset nvim-linux-x86_64.tar.gz), checked
# against a download on 2026-11-30.
RUN set -eux; \
    url='https://github.com/neovim/neovim/releases/download/v0.12.6/nvim-linux-x86_64.tar.gz'; \
    sha256='474430d53e6264f6d6dd18db42d6dc9df3a1b56ca9e88a325bbf860e1a811d87'; \
    tmp="$(mktemp -d)"; \
    curl -fsSL --retry 3 --retry-delay 2 -o "$tmp/nvim.tar.gz" "$url"; \
    printf '%s  %s\n' "$sha256" "$tmp/nvim.tar.gz" | sha256sum -c -; \
    tar -xzf "$tmp/nvim.tar.gz" -C /usr/local --strip-components=1; \
    rm -rf "$tmp"; \
    nvim --version

ENV EDITOR=nvim
ENV VISUAL=nvim
